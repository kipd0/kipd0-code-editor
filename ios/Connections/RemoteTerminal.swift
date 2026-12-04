import Combine
import os.signpost
import Darwin
import SwiftUI
import UIKit
import WebKit

// Keep at most one output chunk in flight while the SSH worker continues to
// send keys and PTY resizes. Renderer acknowledgements use the same wake pipe.
private final class TerminalPipe {
    private let lock = NSLock()
    private var rendering = false
    private var keyboard = Data()
    private var size: (Int32, Int32) = (80, 24)
    private var closed = false

    private let wake = Pipe()
    private let canWake: Bool
    var wakeFD: Int32 { canWake ? wake.fileHandleForReading.fileDescriptor : -1 }

    init() {
        let fd = wake.fileHandleForWriting.fileDescriptor
        canWake = fcntl(fd, F_SETFL, O_NONBLOCK) == 0
    }
    private func signalInput() {
        guard canWake else { return }
        var byte: UInt8 = 1
        // A full pipe already has a pending wakeup.
        while Darwin.write(wake.fileHandleForWriting.fileDescriptor, &byte, 1) < 0 && errno == EINTR {}
    }

    func close() {
        lock.lock()
        closed = true
        rendering = false
        keyboard.removeAll()
        signalInput()
        lock.unlock()
    }
    func feed(_ data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, keyboard.count + data.count <= 65536 else { return false }
        keyboard.append(data)
        signalInput()
        return true
    }
    func resize(_ cols: Int, _ rows: Int) {
        lock.lock()
        size = (Int32(min(512, max(2, cols))), Int32(min(256, max(1, rows))))
        signalInput()
        lock.unlock()
    }
    func read(_ buffer: UnsafeMutablePointer<UInt8>, _ capacity: Int, _ cols: inout Int32, _ rows: inout Int32) -> Int {
        lock.lock()
        defer { lock.unlock() }
        (cols, rows) = size
        size = (0, 0)
        let count = min(capacity, keyboard.count)
        keyboard.copyBytes(to: buffer, count: count)
        keyboard.removeFirst(count)
        return count
    }
    func canReadOutput() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !rendering
    }
    func acknowledged() {
        lock.lock()
        rendering = false
        signalInput()
        lock.unlock()
    }
    func deliver(_ send: @escaping @MainActor () -> Void) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        rendering = true
        lock.unlock()
        DispatchQueue.main.async { send() }
    }
}

private final class TerminalBridge: NSObject, WKScriptMessageHandler {
    weak var owner: RemoteTerminal?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let value = message.body as? [String: Any] else { return }
        owner?.receive(value)
    }
}

@MainActor
final class RemoteTerminal: NSObject, ObservableObject, Identifiable, WKNavigationDelegate {
    let id = UUID()
    let number: Int
    let web: WKWebView
    let server: Server
    private var secret: String
    private let pipe = TerminalPipe()
    private static let performanceLog = OSLog(subsystem: "Workbench", category: .pointsOfInterest)
    private var renderInterval: OSSignpostID?
    private var task: Task<Void, Never>?
    private let job = SSHJob()
    private var ready = false
    private var colors: [String: String] = [:]
    @Published private(set) var state = "Opening terminal…"
    @Published private(set) var finished = false
    var connected: Bool { !finished && state == "Remote shell" }

    init(server: Server, secret: String, number: Int) {
        self.server = server
        self.secret = secret
        self.number = number
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let bridge = TerminalBridge()
        configuration.userContentController.add(bridge, name: "terminal")
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        bridge.owner = self
        web.navigationDelegate = self
        web.isOpaque = false
        guard let url = Bundle.main.url(forResource: "terminal", withExtension: "html", subdirectory: "TerminalAssets")
        else { end("Terminal assets unavailable."); return }
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    deinit {
        // A workbench can leave the scene without first changing projects.
        pipe.close()
        job.cancel()
        task?.cancel()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allowed = Bundle.main.url(forResource: "terminal", withExtension: "html", subdirectory: "TerminalAssets")
        decisionHandler(action.targetFrame?.isMainFrame == true && action.request.url == allowed ? .allow : .cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { end("Terminal renderer stopped.") }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        end("Terminal page could not be opened.")
    }
    fileprivate func receive(_ message: [String: Any]) {
        if message["drained"] as? Bool == true {
            guard renderInterval != nil else { return }
            finishRenderInterval()
            pipe.acknowledged()
            return
        }
        guard !finished else { return }
        if let cols = message["cols"] as? Int, let rows = message["rows"] as? Int { pipe.resize(cols, rows) }
        if let input = message["input"] as? String { send(input) }
        if message["ready"] as? Bool == true, !ready {
            ready = true
            if !colors.isEmpty { WSApplyTerminalPalette(web, colors) }
            connect()
        }
    }
    func send(_ text: String) {
        guard !finished else { return }
        if !pipe.feed(Data(text.utf8)) { end("Input limit exceeded. Session closed.") }
    }
    func applyColors(_ colors: [String: String], background: UIColor) {
        guard colors != self.colors else { return }
        self.colors = colors
        web.backgroundColor = background
        web.underPageBackgroundColor = background
        if ready { WSApplyTerminalPalette(web, colors) }
    }
    private func connect() {
        state = "Connecting…"
        let buffers = SSHBuffers(), pipe = self.pipe
        buffers.wakeFD = pipe.wakeFD
        buffers.terminalInput = pipe.read
        buffers.terminalOutputReady = pipe.canReadOutput
        buffers.terminalOutput = { [weak self] data in
            let chunk = data.base64EncodedString()
            pipe.deliver { [weak self] in
                guard let self, !self.finished else { pipe.acknowledged(); return }
                let interval = OSSignpostID(log: Self.performanceLog)
                self.renderInterval = interval
                os_signpost(.begin, log: Self.performanceLog, name: "Terminal WebKit write", signpostID: interval)
                WSRenderChunk(self.web, chunk) {
                    self.end("Terminal rendering failed.")
                }
            }
        }
        let login = secret
        secret = ""
        let job = self.job
        let server = self.server
        task = Task { [weak self] in
            do {
                let code = try await job.run(server, secret: login) { [weak self] client in
                    DispatchQueue.main.async {
                        if let self, !self.finished { self.state = "Remote shell" }
                    }
                    return try buffers.command(client, text: "", pty: true)
                }
                self?.end("Shell exited (\(code)).")
            } catch is HostChallenge {
                self?.end("Host verification required. Use Test Connection.")
            } catch {
                self?.end(error.localizedDescription)
            }
        }
    }
    private func finishRenderInterval() {
        if let interval = renderInterval {
            os_signpost(.end, log: Self.performanceLog, name: "Terminal WebKit write", signpostID: interval)
            renderInterval = nil
        }
    }
    func end(_ message: String = "Disconnected.") {
        guard !finished else { return }
        finishRenderInterval()
        finished = true
        state = message
        secret = ""
        pipe.close()
        job.cancel()
        task?.cancel()
        task = nil
    }
}

private struct TerminalScreen: UIViewRepresentable {
    let session: RemoteTerminal
    @Environment(\.workbenchPalette) private var palette

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        let web = session.web
        web.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(web)
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            web.topAnchor.constraint(equalTo: host.topAnchor),
            web.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        return host
    }

    func updateUIView(_ view: UIView, context: Context) {
        let colors = palette.colors
        session.applyColors([
            "terminal": colors.terminal, "chrome": colors.toolbar, "separator": colors.separator,
            "primary": colors.primary, "accent": colors.accent, "selection": colors.selection
        ], background: palette.uiColor(\.terminal))
    }

    static func dismantleUIView(_ view: UIView, coordinator: ()) {
        view.endEditing(true)
    }
}

struct RemoteTerminalView: View {
    @ObservedObject var session: RemoteTerminal
    let canReconnect: () -> Bool
    let reconnect: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack {
            HStack {
                Text("#\(session.number) · \(session.state)").font(.caption)
                Spacer()
                Button("Ctrl+C") { session.send("\u{3}") }.disabled(session.finished)
                if session.finished { Button("Reconnect", action: reconnect).disabled(!canReconnect()) }
                else { Button("Disconnect") { session.end() } }
                Button("Back") { dismiss() }
            }.padding(.horizontal)
            TerminalScreen(session: session)
        }
    }
}

// Sessions are owned by the project workbench, independently of the currently
// visible dock tab. The same WKWebView and SSH worker survive hide/show.
@MainActor
final class WorkbenchTerminals: ObservableObject {
    @Published private(set) var sessions: [RemoteTerminal] = []
    @Published var selection: UUID?
    @Published private(set) var local = LocalCommandSession()
    private var observations: [UUID: AnyCancellable] = [:]
    private var project: String?
    private var sequence = 0

    var current: RemoteTerminal? { sessions.first { $0.id == selection } }
    var connectedServer: Server? { current.flatMap { $0.connected ? $0.server : nil } }
    var canOpen: Bool { sessions.filter { !$0.finished }.count < 4 }

    func activate(_ project: String?) {
        guard self.project != project else { return }
        self.project = project
        observations.removeAll()
        sessions.forEach { $0.end("Project closed.") }
        sessions.removeAll()
        selection = nil
        sequence = 0
        local = LocalCommandSession()
    }

    func reconcile(_ servers: [Server]) {
        for session in sessions where !servers.contains(session.server) {
            session.end("Server profile changed or was removed.")
        }
    }

    func open(_ server: Server, secret: String = "") {
        guard project != nil, canOpen else { return }
        while sessions.count >= 8, let index = sessions.firstIndex(where: { $0.finished }) {
            observations.removeValue(forKey: sessions[index].id)
            sessions.remove(at: index)
        }
        sequence += 1
        let session = RemoteTerminal(server: server, secret: secret, number: sequence)
        observations[session.id] = session.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        sessions.append(session)
        selection = session.id
    }
}

@MainActor
struct TerminalDock: View {
    let workspace: Workspace
    let project: String
    @ObservedObject var terminals: WorkbenchTerminals
    let servers: [Server]
    var showsControls = true
    let manageServers: () -> Void
    @Environment(\.workbenchPalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            if showsControls {
                TerminalDockControls(terminals: terminals, servers: servers, fillsWidth: true, manageServers: manageServers)
                Rectangle().fill(palette.separator).frame(height: 1)
            }
            if let session = terminals.current {
                VStack(spacing: 0) {
                    if session.finished {
                        Text(session.state)
                            .font(.caption)
                            .foregroundStyle(palette.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    TerminalScreen(session: session)
                }
                .id(session.id)
            } else {
                LocalConsoleContent(workspace: workspace, project: project, console: terminals.local)
            }
        }
        .background(palette.terminal)
        .foregroundStyle(palette.primary)
        .tint(palette.accent)
    }
}

@MainActor
struct TerminalDockControls: View {
    @ObservedObject var terminals: WorkbenchTerminals
    let servers: [Server]
    var fillsWidth = false
    let manageServers: () -> Void
    @Environment(\.workbenchPalette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                Button("Local commands") { terminals.selection = nil }
                ForEach(terminals.sessions) { session in
                    Button("\(session.server.label) #\(session.number) · \(session.state)") {
                        terminals.selection = session.id
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selectionTitle).font(.subheadline.weight(.medium)).lineLimit(1)
                        if let session = terminals.current {
                            Text(session.state)
                                .font(.caption2)
                                .foregroundStyle(session.connected ? palette.success : palette.secondary)
                                .lineLimit(1)
                        }
                    }
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Terminal session")
            .accessibilityValue(terminals.current.map { selectionTitle + ", " + $0.state } ?? selectionTitle)
            if fillsWidth { Spacer(minLength: 0) }
            if let current = terminals.current {
                remoteActions(current)
            }
            Menu {
                if !servers.isEmpty {
                    Section("Open SSH terminal") {
                        ForEach(servers) { server in
                            Button(server.label) { terminals.open(server) }
                                .disabled(!terminals.canOpen)
                        }
                    }
                }
                Button(action: manageServers) { Label("Manage Servers…", systemImage: "server.rack") }
            } label: {
                Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("New SSH terminal")
        }
        .background(palette.terminal)
        .foregroundStyle(palette.primary)
        .tint(palette.accent)
    }

    private var selectionTitle: String {
        guard let session = terminals.current else { return "Local commands" }
        return "SSH · \(session.server.label) #\(session.number)"
    }

    @ViewBuilder
    private func remoteActions(_ session: RemoteTerminal) -> some View {
        if !session.finished {
            Button { session.send("\u{3}") } label: {
                Text("Ctrl+C")
                    .font(.caption.monospaced())
                    .padding(.horizontal, 8)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Send Control-C")
            Button { session.end() } label: {
                Image(systemName: "stop.circle").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Disconnect SSH terminal")
        } else if servers.contains(session.server) {
            Button { terminals.open(session.server) } label: {
                Image(systemName: "arrow.clockwise").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Reconnect SSH terminal")
            .disabled(!terminals.canOpen)
        }
    }
}
