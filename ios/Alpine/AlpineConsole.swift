import Foundation
import SwiftUI
import WebKit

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
    private var id: UUID?
    private var handle: OpaquePointer?
    private var pid: Int32 = 0
    private var input = Data()
    private var onExit: (() -> Void)?

    private func check(_ code: Int32) throws {
        if code < 0 { throw GitFailure("Alpine returned error \(code).") }
    }

    private func boot() throws {
        guard !booted else { return }
        let fm = FileManager.default
        let root = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                              appropriateFor: nil, create: true).appendingPathComponent("Alpine")
        if !fm.fileExists(atPath: root.path) {
            guard let archive = Bundle.main.url(forResource: "alpine", withExtension: "rootfs", subdirectory: "Alpine")
            else { throw GitFailure("The Alpine filesystem is missing.") }
            let staging = root.appendingPathExtension("installing")
            if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
            var message = [CChar](repeating: 0, count: 1024)
            guard alpine_import(archive.path, staging.path, &message, message.count) else {
                throw GitFailure(String(cString: message))
            }
            try fm.moveItem(at: staging, to: root)
        }
        workbench_set_guest_hostname()
        try check(alpine_boot(root.appendingPathComponent("data").path, { pid, _ in
            let runtime = AlpineShell.shared
            runtime.queue.async {
                if runtime.pid == pid {
                    let notify = runtime.onExit
                    runtime.closeTerminal()
                    notify?()
                }
                alpine_reap()
            }
        }))
        booted = true
    }

    private func closeTerminal() {
        if let handle { alpine_terminal_close(handle) }
        handle = nil
        pid = 0
        id = nil
        onExit = nil
        input.removeAll()
    }

    func close(_ owner: UUID) {
        queue.async {
            guard self.id == owner else { return }
            self.closeTerminal()
            alpine_stop_all()
        }
    }

    func start(_ owner: UUID, directory: URL, output: TerminalOutput,
               ended: @escaping () -> Void) throws {
        closeTerminal()
        // Reboot before rebinding so background processes from the previous
        // project cannot follow the new /project mount.
        if booted && projectURL != directory {
            alpine_stop_all()
            for _ in 0..<200 where !alpine_idle() {
                alpine_reap()
                Thread.sleep(forTimeInterval: 0.01)
            }
            try check(alpine_unmount())
            booted = false
        }
        try boot()
        try check(alpine_bind("/project", directory.path, false))
        projectURL = directory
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
        let result = alpine_terminal_start(command, environment, 24, 80,
            Unmanaged.passRetained(output).toOpaque(), callbacks, &handle)
        try check(result)
        pid = result
        id = owner
        onExit = ended
    }

    func write(_ data: Data, owner: UUID) {
        guard owner == id, let handle else { return }
        let wasEmpty = input.isEmpty
        input.append(data)
        guard wasEmpty else { return }
        drainInput(handle, owner: owner)
    }

    private func drainInput(_ handle: OpaquePointer, owner: UUID) {
        guard owner == id, self.handle == handle, !input.isEmpty else { return }
        let count = input.withUnsafeBytes {
            alpine_terminal_input(handle, $0.bindMemory(to: CChar.self).baseAddress, $0.count)
        }
        if count > 0 { input.removeFirst(count) }
        if !input.isEmpty {
            queue.asyncAfter(deadline: .now() + .milliseconds(10)) {
                self.drainInput(handle, owner: owner)
            }
        }
    }

    func resize(_ owner: UUID, rows: Int32, cols: Int32) {
        if owner == id, let handle { alpine_terminal_resize(handle, rows, cols) }
    }

    func drained(_ owner: UUID) {
        if owner == id, let handle { alpine_terminal_drained(handle) }
    }
}

private final class TerminalBridge: NSObject, WKScriptMessageHandler {
    weak var session: AlpineSession?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        session?.receive(body)
    }
}

@MainActor
final class AlpineSession: ObservableObject {
    private let id = UUID()
    private let shell = AlpineShell.shared
    private var started = false
    private var ready = false
    private var rendering = false
    private weak var workspace: Workspace?
    private var project: String?
    private var rows: Int32 = 24
    private var cols: Int32 = 80
    @Published private(set) var message: String?
    private lazy var output = TerminalOutput { [weak self] in
        DispatchQueue.main.async { self?.flush() }
    }
    lazy var view: WKWebView = {
        let config = WKWebViewConfiguration()
        let bridge = TerminalBridge()
        bridge.session = self
        config.userContentController.add(bridge, name: "alpine")
        let view = WKWebView(frame: .zero, configuration: config)
        view.accessibilityIdentifier = "terminal.alpine"
        view.scrollView.showsVerticalScrollIndicator = false
        view.scrollView.showsHorizontalScrollIndicator = false
        view.scrollView.bounces = false
        if let url = Bundle.main.url(forResource: "terminal", withExtension: "html", subdirectory: "Alpine") {
            view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return view
    }()

    func start(workspace: Workspace, project: String) async {
        guard !started else { return }
        started = true
        self.workspace = workspace
        self.project = project
        do {
            let url = try await workspace.projectURL(project)
            guard workspace.project == project, !Task.isCancelled else { started = false; return }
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
        message = nil
        started = false
        await start(workspace: workspace, project: project)
    }

    fileprivate func receive(_ body: [String: Any]) {
        if body["ready"] != nil { ready = true; flush() }
        if body["drained"] != nil { rendering = false; flush() }
        if body["blur"] != nil { refreshProject() }
        if let text = body["input"] as? String, !text.isEmpty {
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

    func close() { shell.close(id) }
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
