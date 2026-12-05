import Foundation
import SwiftUI
import WebKit
import UIKit

private struct AlpineFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// Guest writers may run on several threads. Keep only one write in flight to
// WebKit and let the guest tty apply backpressure until xterm acknowledges it.
private final class TerminalOutput {
    private let lock = NSLock()
    private var bytes = Data()
    private var scheduled = false
    private let wake: () -> Void

    init(wake: @escaping () -> Void) { self.wake = wake }

    func append(_ data: Data) {
        lock.lock()
        bytes.append(data)
        let notify = !scheduled
        scheduled = true
        lock.unlock()
        if notify { wake() }
    }

    func next() -> Data {
        lock.lock()
        defer { lock.unlock() }
        let chunk = Data(bytes.prefix(65536))
        bytes.removeFirst(chunk.count)
        scheduled = !chunk.isEmpty
        return chunk
    }

    var full: Bool {
        lock.lock()
        defer { lock.unlock() }
        return bytes.count >= 256 * 1024
    }
}

private final class AlpineShell {
    static let shared = AlpineShell()
    let queue = DispatchQueue(label: "workbench.alpine", qos: .userInitiated)
    private var booted = false
    private var projectURL: URL?
    private final class Session {
        let handle: OpaquePointer
        let pid: Int32
        let onExit: () -> Void
        var input = Data()
        init(handle: OpaquePointer, pid: Int32, onExit: @escaping () -> Void) {
            self.handle = handle
            self.pid = pid
            self.onExit = onExit
        }
    }
    private var sessions: [UUID: Session] = [:]

    private func check(_ code: Int32) throws {
        if code < 0 { throw AlpineFailure("Alpine returned error \(code).") }
    }

    private func boot() throws {
        guard !booted else { return }
        let fm = FileManager.default
        let root = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                              appropriateFor: nil, create: true).appendingPathComponent("Alpine")
        if !fm.fileExists(atPath: root.path) {
            guard let archive = Bundle.main.url(forResource: "alpine", withExtension: "rootfs", subdirectory: "Alpine")
            else { throw AlpineFailure("The Alpine filesystem is missing.") }
            let staging = root.appendingPathExtension("installing")
            if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
            var message = [CChar](repeating: 0, count: 1024)
            guard alpine_import(archive.path, staging.path, &message, message.count) else {
                throw AlpineFailure(String(cString: message))
            }
            try fm.moveItem(at: staging, to: root)
        }
        workbench_set_guest_hostname()
        try check(alpine_boot(root.appendingPathComponent("data").path, { pid, _ in
            let runtime = AlpineShell.shared
            runtime.queue.async {
                if let owner = runtime.sessions.first(where: { $0.value.pid == pid })?.key,
                   let session = runtime.sessions[owner] {
                    runtime.closeTerminal(owner)
                    session.onExit()
                }
                alpine_reap()
            }
        }))
        booted = true
    }

    private func closeTerminal(_ owner: UUID) {
        guard let session = sessions.removeValue(forKey: owner) else { return }
        alpine_terminal_close(session.handle)
    }

    func close(_ owner: UUID) {
        queue.async { self.closeTerminal(owner) }
    }

    func stopProject() {
        queue.async {
            for owner in Array(self.sessions.keys) { self.closeTerminal(owner) }
            if self.booted { alpine_stop_all() }
            // Force the next start to unmount and bind the correct project.
            self.projectURL = nil
        }
    }

    func start(_ owner: UUID, directory: URL, output: TerminalOutput,
               ended: @escaping () -> Void) throws {
        closeTerminal(owner)
        // Only a project change shuts down other shells. Tabs share one mount.
        if booted && projectURL != directory {
            for previous in Array(sessions.keys) { closeTerminal(previous) }
            alpine_stop_all()
            for _ in 0..<200 where !alpine_idle() {
                alpine_reap()
                Thread.sleep(forTimeInterval: 0.01)
            }
            try check(alpine_unmount())
            booted = false
        }
        try boot()
        if projectURL != directory {
            try check(alpine_bind("/project", directory.path, false))
            projectURL = directory
        }
        let callbacks = AlpineTerminalCallbacks(output: { context, pointer, count in
            guard let context, let pointer else { return }
            Unmanaged<TerminalOutput>.fromOpaque(context).takeUnretainedValue()
                .append(Data(bytes: pointer, count: count))
        }, congested: { context in
            guard let context else { return false }
            return Unmanaged<TerminalOutput>.fromOpaque(context).takeUnretainedValue().full
        }, release: { context in
            if let context { Unmanaged<TerminalOutput>.fromOpaque(context).release() }
        })
        let environment = "PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin\0HOME=/root\0TERM=xterm-256color\0SHELL=/bin/sh\0"
        // Configure DNS through the guest filesystem and preserve existing settings.
        let command = "if [ ! -e /etc/resolv.conf ]; then (umask 022; printf '%s\\n' 'nameserver 1.1.1.1' 'nameserver 8.8.8.8' > /etc/resolv.conf); fi; cd /project && exec /bin/sh -i"
        var handle: OpaquePointer?
        let result = alpine_terminal_start(command, environment, 24, 80,
            Unmanaged.passRetained(output).toOpaque(), callbacks, &handle)
        try check(result)
        guard let handle else { throw AlpineFailure("Alpine did not return a terminal.") }
        sessions[owner] = Session(handle: handle, pid: result, onExit: ended)
    }

    func write(_ data: Data, owner: UUID) {
        guard let session = sessions[owner] else { return }
        let wasEmpty = session.input.isEmpty
        session.input.append(data)
        if wasEmpty { drainInput(session, owner: owner) }
    }

    private func drainInput(_ session: Session, owner: UUID) {
        guard sessions[owner] === session, !session.input.isEmpty else { return }
        let count = session.input.withUnsafeBytes {
            alpine_terminal_input(session.handle, $0.bindMemory(to: CChar.self).baseAddress, $0.count)
        }
        if count > 0 { session.input.removeFirst(count) }
        if !session.input.isEmpty {
            queue.asyncAfter(deadline: .now() + .milliseconds(10)) { [weak session] in
                guard let session else { return }
                self.drainInput(session, owner: owner)
            }
        }
    }

    func resize(_ owner: UUID, rows: Int32, cols: Int32) {
        if let session = sessions[owner] { alpine_terminal_resize(session.handle, rows, cols) }
    }

    func drained(_ owner: UUID) {
        if let session = sessions[owner] { alpine_terminal_drained(session.handle) }
    }
}

private final class TerminalBridge: NSObject, WKScriptMessageHandler {
    weak var session: AlpineSession?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        session?.receive(body)
    }
}

// Use a native recognizer rather than WebKit's disabled text selection.
@MainActor
private final class TerminalSelectionGesture: NSObject, UIGestureRecognizerDelegate {
    weak var session: AlpineSession?

    func install(on view: WKWebView) {
        let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        recognizer.minimumPressDuration = 0.45
        recognizer.allowableMovement = 8
        recognizer.cancelsTouchesInView = true
        recognizer.delegate = self
        view.addGestureRecognizer(recognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Never intercept UIKit's own selection handles or edit menu gestures.
        var target = touch.view
        while let current = target {
            if current is TerminalSelectionView { return false }
            target = current.superview
        }
        return true
    }

    @objc private func pressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .ended, let view = recognizer.view else { return }
        session?.requestSelection(at: recognizer.location(in: view))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

// A temporary native text surface occupies the same terminal pane. UIKit
// handles selection handles, the edit menu, hardware Copy, and the clipboard.
@MainActor
private final class TerminalSelectionView: UITextView, UIEditMenuInteractionDelegate, UIGestureRecognizerDelegate {
    var finished: (() -> Void)?
    private lazy var terminalEditMenu = UIEditMenuInteraction(delegate: self)

    func prepare() {
        isEditable = false
        isSelectable = true
        isScrollEnabled = true
        backgroundColor = UIColor(red: 17/255, green: 19/255, blue: 25/255, alpha: 1)
        textColor = UIColor(red: 224/255, green: 229/255, blue: 240/255, alpha: 1)
        tintColor = .systemBlue
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        textContainer.lineBreakMode = .byClipping
        alwaysBounceVertical = false
        showsVerticalScrollIndicator = false
        accessibilityLabel = "Terminal text selection"
        addInteraction(terminalEditMenu)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    func selectWord(at offset: Int, menuPoint: CGPoint) {
        let value = text as NSString
        guard value.length > 0 else { return }
        let index = min(max(0, offset), value.length - 1)
        _ = becomeFirstResponder()
        let position = self.position(from: beginningOfDocument, offset: index)
        if let position, let word = tokenizer.rangeEnclosingPosition(position, with: .word,
                inDirection: UITextDirection.storage(.forward)) {
            selectedTextRange = word
        } else {
            selectedRange = value.rangeOfComposedCharacterSequence(at: index)
        }
        scrollRangeToVisible(selectedRange)
        terminalEditMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: menuPoint))
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        let copy = UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            self?.copy(nil)
        }
        return UIMenu(children: [copy])
    }

    override func copy(_ sender: Any?) {
        let value = text as NSString
        let range = selectedRange
        guard range.location != NSNotFound, range.length > 0,
              range.location <= value.length, range.length <= value.length - range.location else { return }
        UIPasteboard.general.string = value.substring(with: range)
        finished?()
    }

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [],
                                                   action: #selector(cancelSelection))]
    }

    @objc private func cancelSelection() { finished?() }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        // Let UIKit process the tap first. Tapping away from a selection
        // returns to the live terminal without another toolbar button.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.selectedRange.length == 0 else { return }
            self.finished?()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

@MainActor
final class AlpineSession: ObservableObject {
    private let id = UUID()
    private let shell = AlpineShell.shared
    private var started = false
    private var closed = false
    private var ready = false
    private var viewCreated = false
    private var rendering = false
    private let selectionGesture = TerminalSelectionGesture()
    private var selectionView: TerminalSelectionView?
    private weak var workspace: Workspace?
    private var project: String?
    private var rows: Int32 = 24
    private var cols: Int32 = 80
    @Published private(set) var message: String?
    private lazy var output = TerminalOutput { [weak self] in
        DispatchQueue.main.async { self?.flush() }
    }
    lazy var view: WKWebView = {
        viewCreated = true
        let config = WKWebViewConfiguration()
        let bridge = TerminalBridge()
        bridge.session = self
        config.userContentController.add(bridge, name: "alpine")
        let view = WKWebView(frame: .zero, configuration: config)
        view.accessibilityIdentifier = "terminal.alpine"
        view.scrollView.showsVerticalScrollIndicator = false
        view.scrollView.showsHorizontalScrollIndicator = false
        view.scrollView.bounces = false
        selectionGesture.session = self
        selectionGesture.install(on: view)
        if let url = Bundle.main.url(forResource: "terminal", withExtension: "html", subdirectory: "Alpine") {
            view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return view
    }()

    func start(workspace: Workspace, project: String) async {
        guard !started, !closed else { return }
        started = true
        self.workspace = workspace
        self.project = project
        do {
            let url = try await workspace.projectURL(project)
            guard !closed, workspace.project == project, !Task.isCancelled else { started = false; return }
            let buffer = output
            shell.queue.async { [weak self, shell, id] in
                guard self != nil else { return }
                do {
                    try shell.start(id, directory: url, output: buffer) { [weak self] in
                        DispatchQueue.main.async { self?.message = "Shell exited." }
                    }
                    DispatchQueue.main.async {
                        self?.sendSize()
                        self?.view.accessibilityValue = "Shell ready"
                    }
                } catch {
                    DispatchQueue.main.async { self?.message = error.localizedDescription }
                }
            }
        } catch { message = error.localizedDescription }
    }

    func restart(workspace: Workspace, project: String) async {
        guard !closed else { return }
        message = nil
        started = false
        await start(workspace: workspace, project: project)
    }

    fileprivate func requestSelection(at point: CGPoint) {
        guard ready, selectionView == nil, point.x.isFinite, point.y.isFinite else { return }
        view.evaluateJavaScript("window.selectTerminalTextAt(\(point.x), \(point.y))", completionHandler: nil)
    }

    private func showSelection(_ body: [String: Any]) {
        guard selectionView == nil, let text = body["text"] as? String, !text.isEmpty,
              let offset = body["offset"] as? Int,
              let x = body["x"] as? Double, let y = body["y"] as? Double,
              let left = body["left"] as? Double, let top = body["top"] as? Double,
              let width = body["width"] as? Double, let height = body["height"] as? Double,
              let fontSize = body["fontSize"] as? Double,
              [x, y, left, top, width, height, fontSize].allSatisfy({ $0.isFinite }),
              width > 0, height > 0 else { return }
        let frame = CGRect(x: left, y: top, width: width, height: height).intersection(view.bounds)
        guard !frame.isNull, !frame.isEmpty else { return }
        let selection = TerminalSelectionView(frame: frame, textContainer: nil)
        selection.prepare()
        let size = CGFloat(min(30, max(8, fontSize)))
        selection.font = UIFont(name: "Menlo-Regular", size: size)
            ?? UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        selection.text = text
        selection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        selection.finished = { [weak self] in self?.dismissSelection() }
        selectionView = selection
        view.addSubview(selection)
        selection.layoutIfNeeded()
        selection.selectWord(at: offset, menuPoint: CGPoint(x: x - left, y: y - top))
    }

    private func dismissSelection() {
        guard let selection = selectionView else { return }
        selectionView = nil
        selection.resignFirstResponder()
        selection.removeFromSuperview()
    }

    fileprivate func receive(_ body: [String: Any]) {
        if let selection = body["selectTerminal"] as? [String: Any] { showSelection(selection) }
        if body["ready"] != nil { ready = true; flush() }
        if body["drained"] != nil { rendering = false; flush() }
        if body["blur"] != nil { refreshProject() }
        if let text = body["input"] as? String, !text.isEmpty {
            dismissSelection()
            shell.queue.async { [shell, id] in shell.write(Data(text.utf8), owner: id) }
        }
        if let r = body["rows"] as? Int32, let c = body["cols"] as? Int32, r > 0, c > 0 {
            rows = r
            cols = c
            sendSize()
        }
    }

    private func sendSize() {
        shell.queue.async { [shell, id, rows, cols] in shell.resize(id, rows: rows, cols: cols) }
    }

    private func flush() {
        guard ready, !rendering else { return }
        let chunk = output.next()
        shell.queue.async { [shell, id] in shell.drained(id) }
        if !chunk.isEmpty {
            rendering = true
            view.evaluateJavaScript("window.receive('\(chunk.base64EncodedString())')", completionHandler: nil)
        }
    }

    func refreshProject() {
        guard let project, let workspace, workspace.project == project else { return }
        Task { await workspace.refreshAfterShell(project) }
    }

    func deactivate() {
        dismissSelection()
        if viewCreated { view.endEditing(true) }
    }

    static func stopProject() { AlpineShell.shared.stopProject() }

    func close() {
        closed = true
        deactivate()
        shell.close(id)
    }
    deinit { shell.close(id) }
}

private struct ShellScreen: UIViewRepresentable {
    let session: AlpineSession
    func makeUIView(context: Context) -> WKWebView { session.view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

struct AlpineConsole: View {
    let workspace: Workspace
    let project: String
    @ObservedObject var session: AlpineSession

    var body: some View {
        VStack(spacing: 0) {
            ShellScreen(session: session)
            if let message = session.message {
                HStack {
                    Text(message)
                    Button("Restart shell") { Task { await session.restart(workspace: workspace, project: project) } }
                }.padding(6)
            }
        }.onDisappear { session.refreshProject() }
        .task(id: project) { await session.start(workspace: workspace, project: project) }
    }
}
