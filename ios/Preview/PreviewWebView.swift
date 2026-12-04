import SwiftUI
import WebKit

struct PreviewLog: Identifiable {
    let id = UUID()
    let level: String
    let text: String
}

enum PreviewWebEvent {
    case loading, ready, failed(String), logs([PreviewLog])
}

struct PreviewWebView: UIViewRepresentable {
    let workspace: Workspace
    let path: [String]
    let revision: UUID
    let report: (PreviewWebEvent) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(workspace: workspace, report: report) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        config.setURLSchemeHandler(context.coordinator, forURLScheme: PreviewResource.scheme)
        let controller = config.userContentController
        controller.add(context.coordinator, name: "previewConsole")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsLinkPreview = false
        context.coordinator.prepare(web)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.report = report
        context.coordinator.update(web, path: path, revision: revision)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.navigationDelegate = nil
        web.stopLoading()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "previewConsole")
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject, WKURLSchemeHandler, WKNavigationDelegate, WKScriptMessageHandler {
        private let workspace: Workspace
        var report: (PreviewWebEvent) -> Void
        private var preparation: Result<Void, PreviewError>?
        private var entry: (path: [String], revision: UUID)?
        private var host = ""
        private var activeProject: String?
        private var loadedRevision: UUID?
        private var navigation: WKNavigation?
        private var svgDocumentURL: URL?
        private var buffers: [[String]: String] = [:]
        private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
        private var logBatch: [PreviewLog] = []
        private var logDelivery: Task<Void, Never>?
        private var logWindow = ProcessInfo.processInfo.systemUptime
        private var logCount = 0
        private var stopped = false

        init(workspace: Workspace, report: @escaping (PreviewWebEvent) -> Void) {
            self.workspace = workspace
            self.report = report
        }

        func prepare(_ web: WKWebView) {
            guard let scriptURL = Bundle.main.url(forResource: "PreviewConsole", withExtension: "js"),
                  let script = try? String(contentsOf: scriptURL, encoding: .utf8) else {
                preparation = .failure(.protection)
                return
            }
            web.configuration.userContentController.addUserScript(
                WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            )
            let rules = """
            [
              {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
              {"trigger":{"url-filter":"^kipd-preview:"},"action":{"type":"ignore-previous-rules"}},
              {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
              {"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}}
            ]
            """
            guard let ruleStore = WKContentRuleListStore.default() else {
                preparation = .failure(.protection)
                return
            }
            ruleStore.compileContentRuleList(
                forIdentifier: "kipd-preview-offline-v1", encodedContentRuleList: rules
            ) { [weak self, weak web] list, _ in
                Task { @MainActor in
                    guard let self, let web, !self.stopped else { return }
                    if let list {
                        web.configuration.userContentController.add(list)
                        self.preparation = .success(())
                    } else {
                        self.preparation = .failure(.protection)
                    }
                    self.load(web)
                }
            }
        }

        func update(_ web: WKWebView, path: [String], revision: UUID) {
            guard entry?.path != path || entry?.revision != revision else { return }
            entry = (path, revision)
            // UIViewRepresentable updates run during SwiftUI's view update.
            Task { [weak self, weak web] in
                guard let self, let web, !self.stopped,
                      self.entry?.revision == revision, self.entry?.path == path else { return }
                self.load(web)
            }
        }

        private func load(_ web: WKWebView) {
            guard let preparation, let entry, loadedRevision != entry.revision else { return }
            loadedRevision = entry.revision
            switch preparation {
            case .failure(let error): report(.failed(error.localizedDescription))
            case .success:
                web.stopLoading()
                resetLogs()
                host = UUID().uuidString.lowercased()
                activeProject = entry.path.first
                buffers = workspace.previewBuffers(project: entry.path.first)
                guard let url = PreviewResource.url(host: host, path: Array(entry.path.dropFirst())) else {
                    report(.failed(PreviewError.path.localizedDescription))
                    return
                }
                svgDocumentURL = entry.path.last.map(PreviewKind.isSVG) == true ? url : nil
                report(.loading)
                navigation = web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            }
        }

        func stop() {
            stopped = true
            requests.values.forEach { $0.cancel() }
            requests.removeAll()
            resetLogs()
        }

        private func resetLogs() {
            logDelivery?.cancel()
            logDelivery = nil
            logBatch.removeAll()
            logCount = 0
            logWindow = ProcessInfo.processInfo.systemUptime
        }

        func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
            guard let project = activeProject, project == workspace.project,
                  let url = urlSchemeTask.request.url,
                  urlSchemeTask.request.httpMethod == "GET",
                  let path = PreviewResource.path(for: url, host: host),
                  let filename = path.last, let mime = PreviewResource.mimeType(filename),
                  requests.count < 64 else {
                urlSchemeTask.didFailWithError(PreviewError.path)
                return
            }
            let requestHost = host
            let displaysSVG = url == svgDocumentURL
            let fullPath = [project] + path
            let text = buffers[fullPath]
            let key = ObjectIdentifier(urlSchemeTask)
            requests[key] = Task {
                defer { requests[key] = nil }
                do {
                    let saved = text == nil ? try await workspace.previewBytes(fullPath) : nil
                    let data = try await PreviewResource.webData(saved, text: text, mime: mime, displaysSVG: displaysSVG)
                    let responseType = displaysSVG ? "text/html" : mime
                    try Task.checkCancellation()
                    guard requestHost == host else { throw CancellationError() }
                    guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                        "Content-Type": responseType + (responseType.hasPrefix("text/") ? "; charset=utf-8" : ""),
                        "Content-Security-Policy": PreviewResource.policy,
                        "X-Content-Type-Options": "nosniff",
                        "X-DNS-Prefetch-Control": "off",
                        "Cache-Control": "no-store"
                    ]) else { throw PreviewError.read }
                    urlSchemeTask.didReceive(response)
                    urlSchemeTask.didReceive(data)
                    urlSchemeTask.didFinish()
                } catch {
                    if !Task.isCancelled { urlSchemeTask.didFailWithError(error) }
                }
            }
        }

        func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
            // Keep the key occupied until the cancelled task unwinds. Its defer
            // must not remove a newer task's registration.
            requests[ObjectIdentifier(urlSchemeTask)]?.cancel()
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.targetFrame?.isMainFrame == true,
                  let url = action.request.url, let path = PreviewResource.path(for: url, host: host),
                  let filename = path.last, PreviewKind(filename: filename) == .web || url == svgDocumentURL,
                  action.request.httpMethod == "GET" else {
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            self.navigation = navigation
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if self.navigation == navigation { report(.ready) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if self.navigation == navigation { report(.failed(error.localizedDescription)) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            self.webView(webView, didFail: navigation, withError: error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            report(.failed("The preview stopped. Tap Refresh to start it again."))
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "previewConsole", message.frameInfo.isMainFrame,
                  message.frameInfo.request.url?.host == host,
                  let fields = message.body as? [String], fields.count == 2,
                  ["log", "info", "warn", "error", "debug"].contains(fields[0]),
                  fields[1].utf16.count <= 1024 else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if now - logWindow >= 1 { logWindow = now; logCount = 0 }
            guard logCount < 50 else { return }
            logCount += 1
            logBatch.append(PreviewLog(level: fields[0], text: fields[1]))
            guard logDelivery == nil else { return }
            logDelivery = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                guard let self else { return }
                self.logDelivery = nil
                let batch = self.logBatch
                self.logBatch.removeAll()
                self.report(.logs(batch))
            }
        }
    }
}
