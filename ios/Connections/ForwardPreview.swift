import SwiftUI
import WebKit

private final class PortSignal {
    let ready: (Int) -> Void
    init(_ ready: @escaping (Int) -> Void) { self.ready = ready }
}
struct ForwardPreview: View {
    let server: Server
    let secret: String
    @State private var destination = "3000"
    @State private var local: Int?
    @State private var status = ""
    @State private var session: UUID?
    @State private var task: Task<Void, Never>?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 0) {
            if let local {
                LabeledContent("Forwarding", value: "127.0.0.1:\(local) → \(server.label):\(destination)")
                    .font(.caption.monospaced())
                    .workbenchFooter()
                TunnelPage(port: local)
            } else {
                Form {
                    Section {
                        TextField("Remote port", text: $destination)
                            .keyboardType(.numberPad)
                            .disabled(session != nil)
                        if session == nil { Button("Start Forwarded Preview", action: start) }
                    } header: {
                        Text(server.label)
                    } footer: {
                        Text("The web service must listen on the SSH server’s loopback address.")
                    }
                    .workbenchRow()
                }
            }
        }
        .workbenchList()
        .navigationTitle("Remote Web Preview")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if session != nil || !status.isEmpty {
                WorkbenchOperationFooter(message: status.isEmpty ? "Forwarding active" : status,
                                         inProgress: session != nil && local == nil,
                                         cancelTitle: "Stop Forwarding", cancel: session == nil ? nil : stop)
            }
        }
        .onDisappear(perform: stop)
        .onChange(of: phase) { if $0 != .active { stop() } }
    }
    private func stop() {
        session = nil
        task?.cancel()
        task = nil
        local = nil
        status = ""
    }
    private func start() {
        guard let port = Int32(destination), (1...65535).contains(port) else {
            status = "Enter a port from 1 to 65535."
            return
        }
        let id = UUID()
        session = id
        status = "Connecting…"
        let signal = PortSignal { port in
            DispatchQueue.main.async {
                guard session == id else { return }
                local = port
                status = ""
            }
        }
        task = Task {
            do {
                try await SSHJob().run(server, secret: secret) { c in
                    let error = withExtendedLifetime(signal) {
                        ws_forward(
                            c, port,
                            { ctx, port in
                                Unmanaged<PortSignal>.fromOpaque(ctx!).takeUnretainedValue().ready(Int(port))
                            }, Unmanaged.passUnretained(signal).toOpaque())
                    }
                    if let error { throw GitFailure(String(cString: error)) }
                }
            } catch {
                guard session == id else { return }
                stop()
                status =
                    error is HostChallenge
                    ? "Verify the host key with Test Connection first." : error.localizedDescription
            }
        }
    }
}

private struct TunnelPage: UIViewRepresentable {
    let port: Int
    final class Delegate: NSObject, WKNavigationDelegate {
        let port: Int
        init(_ port: Int) { self.port = port }
        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let url = action.request.url
            decisionHandler(
                url?.scheme == "http" && url?.host == "127.0.0.1" && url?.port == port ? .allow : .cancel)
        }
    }
    func makeCoordinator() -> Delegate { Delegate(port) }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsLinkPreview = false
        view.navigationDelegate = context.coordinator
        // Block external subresources before the first navigation. This web view has no app bridge.
        let rules =
            #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^http://127\\.0\\.0\\.1:\#(port)/"},"action":{"type":"ignore-previous-rules"}}]"#
        guard let store = WKContentRuleListStore.default() else { return view }
        store.compileContentRuleList(
            forIdentifier: "kipd0-forward-preview", encodedContentRuleList: rules
        ) { [weak view] list, _ in
            guard let view, view.navigationDelegate != nil else { return }
            guard let list else {
                view.loadHTMLString("Preview isolation rules unavailable.", baseURL: nil)
                return
            }
            view.configuration.userContentController.add(list)
            view.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!))
        }
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Delegate) {
        view.navigationDelegate = nil
        view.stopLoading()
    }
}
