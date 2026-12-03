import os.signpost
import Darwin
import SwiftUI
import WebKit

// The SSH worker waits for the renderer to consume each chunk. A noisy server cannot
// build an unbounded queue of main-thread work while a terminal is off screen.
private final class TerminalPipe {
    private let lock = NSLock()
    private let drained = DispatchSemaphore(value: 0)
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
        keyboard.removeAll()
        lock.unlock()
        drained.signal()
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
    func acknowledged() { drained.signal() }
    func deliver(_ send: @escaping @MainActor () -> Void) {
        lock.lock()
        let stopped = closed
        lock.unlock()
        guard !stopped else { return }
        DispatchQueue.main.async { send() }
        drained.wait()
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
    @Published var state = "Opening terminal…"
    @Published var finished = false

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
        guard let url = Bundle.main.url(forResource: "terminal", withExtension: "html", subdirectory: "TerminalAssets")
        else { end("Terminal assets unavailable."); return }
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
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
        if message["ready"] as? Bool == true && task == nil { connect() }
    }
    func send(_ text: String) {
        if !pipe.feed(Data(text.utf8)) { end("Input limit exceeded. Session closed.") }
    }
    private func connect() {
        state = "Connecting…"
        let buffers = SSHBuffers(), pipe = self.pipe
        buffers.wakeFD = pipe.wakeFD
        buffers.terminalInput = pipe.read
        buffers.terminalOutput = { [weak self] data in
            pipe.deliver { [weak self] in
                guard let self, !self.finished else { pipe.acknowledged(); return }
                let interval = OSSignpostID(log: Self.performanceLog)
                self.renderInterval = interval
                os_signpost(.begin, log: Self.performanceLog, name: "Terminal WebKit write", signpostID: interval)
                WSRenderChunk(self.web, data.base64EncodedString()) {
                    self.end("Terminal rendering failed.")
                }
            }
        }
        let login = secret
        secret = ""
        task = Task {
            do {
                let code = try await job.run(server, secret: login) { client in
                    DispatchQueue.main.async { if !self.finished { self.state = "Remote shell" } }
                    return try buffers.command(client, text: "", pty: true)
                }
                if !finished { end("Shell exited (\(code)).") }
            } catch is HostChallenge { end("Host verification required. Use Test Connection.") }
            catch { if !finished { end(error.localizedDescription) } }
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
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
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
            TerminalScreen(web: session.web)
        }
    }
}
