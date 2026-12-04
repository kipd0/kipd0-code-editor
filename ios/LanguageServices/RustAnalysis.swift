import Foundation

#if canImport(Combine)
    import Combine
#endif

private final class LSPWire {
    private let lock = NSLock()
    private var outgoing = Data()
    private var parser = LSPFrames()
    func send(_ message: LSPObject) throws {
        let frame = try LSPFrames.encode(message)
        lock.lock()
        defer { lock.unlock() }
        guard outgoing.count + frame.count <= LSPFrames.limit else {
            throw LSPError.invalid("Analyzer input queue full.")
        }
        outgoing.append(frame)
    }
    func run(_ client: OpaquePointer, root: LSPRoot, receive: @escaping ([LSPObject]) -> Void) throws {
        let buffers = SSHBuffers(limit: 8192)
        var parseError: Error?
        buffers.standardOutput = { chunk in
            guard parseError == nil else { return }
            do {
                let messages = try self.parser.receive(chunk)
                if !messages.isEmpty { receive(messages) }
            } catch {
                parseError = error
                ws_cancel(client)
            }
        }
        buffers.terminalInput = { destination, capacity, _, _ in
            self.lock.lock()
            defer { self.lock.unlock() }
            let n = min(self.outgoing.count, capacity)
            self.outgoing.copyBytes(to: destination, count: n)
            self.outgoing.removeFirst(n)
            return n
        }
        let code: Int32
        do { code = try buffers.stdio(client, command: AnalyzerLaunch.command(root)) } catch {
            throw parseError ?? error
        }
        throw LSPError.invalid(AnalyzerLaunch.failure(code, stderr: buffers.diagnostic))
    }
}

struct AnalysisChoice: Identifiable {
    let id = UUID()
    let label: String
    let action: @MainActor () throws -> Void
}

struct RustDiagnostic {
    enum Severity: Int {
        case error = 1, warning, information, hint
    }

    let line: Int?
    let severity: Severity?
    let message: String

    var display: String { line.map { "Line \($0) · " + message } ?? message }
}

@MainActor
final class RustAnalysis: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var ready = false
    @Published var message = ""
    @Published private(set) var toolchainHint: String?
    @Published private(set) var diagnosticItems: [RustDiagnostic]?
    @Published private(set) var choices = [AnalysisChoice]()
    @Published private(set) var suggestions = [AnalysisChoice]()
    @Published private(set) var path = [String]()
    private var automatic = false
    private var remote: LSPRoot?
    private struct Document {
        let uri: String
        var snapshot = ""
        var version = 0
        var diagnostics: [RustDiagnostic]?
    }
    private struct Approval {
        let project: String
        let server: Server
        let root: LSPRoot
        let documentsRoot: LSPRoot
        let pin: Data
        let usesSavedLogin: Bool
        let restoreOnForeground: Bool
        var paths: Set<[String]>
    }
    private var approval: Approval?
    private var foreground = true
    private var resumePending = false
    private var documents = [[String]: Document]()
    private var snapshot: String { documents[path]?.snapshot ?? "" }
    private var version = 0
    private var generation = UUID()
    private var sequence = 1
    private var pending: (id: Int, method: String, version: Int, offset: Int)?
    // This task finishes only after SSHJob.perform has freed the channel, session and socket.
    private var worker: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var wire: LSPWire?
    private weak var workspace: Workspace?

    private static func directoryKey(project: String, server: Server) -> String {
        "rustAnalysis.v1.\(server.id)/\(project)"
    }

    static func savedDirectory(project: String, server: Server) -> String? {
        UserDefaults.standard.string(forKey: directoryKey(project: project, server: server))
    }

    static func forgetDirectory(project: String, server: Server) {
        UserDefaults.standard.removeObject(forKey: directoryKey(project: project, server: server))
    }

    var canReconnect: Bool {
        guard let approval, approval.usesSavedLogin, let path = workspace?.file else { return false }
        return approval.paths.contains(path) && workspace?.buffers[path]?.large == false
            && workspace?.project == approval.project
    }

    func canReconnect(to server: Server?) -> Bool {
        canReconnect && server != nil && approval?.server.id == server?.id
    }

    var connectedServer: Server? { ready ? approval?.server : nil }

    func stop(_ reason: String = "") {
        generation = UUID()
        version += 1
        resumePending = false
        worker?.cancel()
        debounce?.cancel()
        timeout?.cancel()
        wire = nil
        remote = nil
        active = false
        ready = false
        documents.removeAll()
        path = []
        pending = nil
        diagnosticItems = nil
        choices = []
        suggestions = []
        message = reason
        toolchainHint = nil
    }

    func reset() {
        if approval != nil || active || !message.isEmpty { stop() }
        approval = nil
        workspace = nil
    }

    func revoke(_ server: Server) {
        if approval?.server.id == server.id { reset() }
    }

    func suspend() {
        guard foreground else { return }
        foreground = false
        guard active else { return }
        let resume = approval?.restoreOnForeground == true
        stop("Analysis paused while the app was inactive.")
        resumePending = resume
    }

    func enterForeground() { foreground = true }

    func resumeIfRequested(afterRefresh: Bool = true) {
        guard foreground, resumePending else { return }
        resumePending = false
        if afterRefresh { reconnect() }
    }

    func reconnect() {
        guard foreground, !active, canReconnect, let approval, let workspace, let path = workspace.file else { return }
        do {
            guard try approval.server.trust.read() == approval.pin else {
                reset()
                throw LSPError.invalid("The trusted host key changed. Review the server and start analysis again.")
            }
            try launch(approval, path: path, secret: "")
        } catch { stop(error.localizedDescription) }
    }

    // UI stop is synchronous. A caller that owns the process lifetime must also join the worker.
    func stopAndWait() async {
        stop()
        await worker?.value
    }

    func start(
        _ server: Server, secret: String, directory: String, workspace: Workspace,
        includeOpenRustFiles: Bool = false, restoreOnForeground: Bool = false, workspaceDirectory: String? = nil
    ) {
        reset()
        do {
            guard foreground, server.shell != "PowerShell", let path = workspace.file,
                let project = workspace.project, path.first == project,
                path.last?.hasSuffix(".rs") == true, workspace.buffers[path]?.large == false
            else {
                throw LSPError.invalid("Open a small Rust source file and select a POSIX server.")
            }
            let root = try LSPRoot(directory)
            guard let pin = try server.trust.read(), pin.count == 32 else {
                throw LSPError.invalid("Verify the host key using Test Connection first.")
            }
            let targets =
                includeOpenRustFiles
                ? workspace.buffers.keys.filter {
                    $0.first == project && $0.last?.hasSuffix(".rs") == true
                        && workspace.buffers[$0]?.large == false
                } : [path]
            let mapped = workspaceDirectory.flatMap { try? LSPRoot($0) }
            let approved = Approval(project: project, server: server, root: root, documentsRoot: root.documentRoot(mappedTo: mapped),
                                    pin: pin, usesSavedLogin: secret.isEmpty,
                                    restoreOnForeground: restoreOnForeground && secret.isEmpty, paths: Set(targets))
            self.workspace = workspace
            try launch(approved, path: path, secret: secret)
        } catch { stop(error.localizedDescription) }
    }

    private func launch(_ approved: Approval, path: [String], secret: String) throws {
        let root = approved.root
        for target in approved.paths {
            documents[target] = Document(uri: try approved.documentsRoot.uri(Array(target.dropFirst())))
        }
        try checkDocumentSizes()
        approval = approved
        self.path = path
        remote = approved.documentsRoot
        let wire = LSPWire()
        let token = generation
        self.wire = wire
        active = true
        message = "Starting rust-analyzer…"
        try wire.send([
            "jsonrpc": "2.0", "id": 0, "method": "initialize",
            "params": [
                "processId": NSNull(), "rootUri": root.url.absoluteString,
                "workspaceFolders": [
                    ["uri": root.url.absoluteString, "name": root.url.lastPathComponent]
                ],
                "capabilities": [
                    "workspace": ["workspaceEdit": ["documentChanges": true]],
                    "general": ["positionEncodings": ["utf-16"]],
                    "textDocument": [
                        "publishDiagnostics": ["versionSupport": true],
                        "completion": ["completionItem": ["snippetSupport": false]],
                    ],
                ],
            ],
        ])
        armTimeout()
        let previous = worker
        worker = Task {
            // Even an already-cancelled replacement must drain its predecessor.
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                try await SSHJob().run(approved.server, secret: secret, expectedPin: approved.pin) { client in
                    try wire.run(client, root: root) { messages in
                        DispatchQueue.main.sync {
                            guard self.generation == token else { return }
                            do { for obj in messages where self.active { try self.receive(obj) } } catch {
                                self.stop(error.localizedDescription)
                            }
                        }
                    }
                }
            } catch {
                if generation == token {
                    stop(error is HostChallenge
                        ? "The SSH host key differs from the pinned key. Verify it in Test Connection before starting again."
                        : error.localizedDescription)
                }
            }
        }
    }

    func focus(_ path: [String]?) {
        guard active, path != self.path else { return }
        guard let path, documents[path] != nil else {
            stop("Analysis paused outside the approved Rust tabs.")
            return
        }
        do {
            try invalidateRequests()
            self.path = path
            if let doc = documents[path], workspace?.buffers[path]?.text.utf8.elementsEqual(doc.snapshot.utf8) == true {
                diagnosticItems = doc.diagnostics
            } else { diagnosticItems = nil }
            message = ready ? "Connected. Place the editor cursor on a Rust symbol." : "Starting rust-analyzer…"
        } catch { stop(error.localizedDescription) }
    }

    func closed(_ path: [String]) {
        approval?.paths.remove(path)
        if approval?.paths.isEmpty == true { approval = nil }
        guard let doc = documents.removeValue(forKey: path) else { return }
        do {
            try invalidateRequests()
            if doc.version > 0 { try notify("textDocument/didClose", ["textDocument": ["uri": doc.uri]]) }
        } catch { stop(error.localizedDescription) }
    }

    private func invalidateRequests() throws {
        version += 1
        debounce?.cancel()
        if let pending {
            try notify("$/cancelRequest", ["id": pending.id])
            self.pending = nil
            timeout?.cancel()
            message = "Cursor or document changed. Request again."
        }
        choices = []
        suggestions = []
    }
    private func armTimeout() {
        timeout?.cancel()
        timeout = Task {
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            stop("Analyzer timed out. Check the connection and restart analysis.")
        }
    }
    private func notify(_ method: String, _ params: LSPObject) throws {
        try wire?.send(["jsonrpc": "2.0", "method": method, "params": params])
    }
    func edited(_ changed: [String], suggest: Bool = false) {
        guard active, documents[changed] != nil else { return }
        do {
            if pending != nil || !choices.isEmpty || !suggestions.isEmpty { try invalidateRequests() }
        } catch { stop(error.localizedDescription); return }
        documents[changed]?.diagnostics = nil
        if changed == path && diagnosticItems != nil { diagnosticItems = nil }
        debounce?.cancel()
        debounce = Task {
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            do {
                try update()
                if suggest, changed == path, ready, let b = workspace?.buffers[path],
                    b.selection.length == 0, b.selection.location > 0,
                    b.selection.location <= (b.text as NSString).length
                {
                    let text = b.text as NSString
                    let previous = text.rangeOfComposedCharacterSequence(at: b.selection.location - 1)
                    if let last = text.substring(with: previous).first,
                        last.isLetter || last.isNumber || last == "_" || last == "."
                    {
                        request("completion", inline: true)
                    }
                }
            } catch { stop(error.localizedDescription) }
        }
    }

    private func checkDocumentSizes() throws {
        var total = 0
        for key in documents.keys {
            guard let buffer = workspace?.buffers[key], !buffer.large else {
                throw LSPError.invalid("An analyzed document closed or exceeded the size limit.")
            }
            total += buffer.text.utf8.count
        }
        guard total <= 1024 * 1024 else {
            throw LSPError.invalid("Open Rust sources exceed the 1 MiB session limit.")
        }
    }

    private func update() throws {
        guard ready else { return }
        try checkDocumentSizes()
        for key in Array(documents.keys) {
            guard var doc = documents[key], let b = workspace?.buffers[key], !b.large else {
                throw LSPError.invalid("An analyzed document closed or exceeded the size limit.")
            }
            if doc.version == 0 {
                doc.version = 1
                try notify(
                    "textDocument/didOpen",
                    [
                        "textDocument": [
                            "uri": doc.uri, "languageId": "rust", "version": doc.version, "text": b.text,
                        ]
                    ])
            } else {
                guard !doc.snapshot.utf8.elementsEqual(b.text.utf8) else { continue }
                let change = try LSPText.change(from: doc.snapshot, to: b.text)
                doc.version += 1
                try notify(
                    "textDocument/didChange",
                    ["textDocument": ["uri": doc.uri, "version": doc.version], "contentChanges": [change]])
            }
            doc.snapshot = b.text
            documents[key] = doc
            version += 1
        }
    }
    func request(_ method: String, newName: String = "", inline: Bool = false) {
        do {
            guard ready, let b = workspace?.buffers[path], let uri = documents[path]?.uri else { return }
            try update()
            if !inline { debounce?.cancel() }
            automatic = inline
            suggestions = []
            let offset = b.selection.location
            var params: LSPObject = [
                "textDocument": ["uri": uri], "position": try LSPText.position(offset, in: snapshot),
            ]
            if method == "rename" { params["newName"] = newName }
            if method == "references" { params["context"] = ["includeDeclaration": true] }
            if let pending { try notify("$/cancelRequest", ["id": pending.id]) }
            sequence += 1
            pending = (sequence, method, version, offset)
            choices = []
            message = "Requesting \(method)…"
            try wire?.send([
                "jsonrpc": "2.0", "id": sequence, "method": "textDocument/" + method, "params": params,
            ])
            armTimeout()
        } catch { stop(error.localizedDescription) }
    }
    private func receive(_ obj: LSPObject) throws {
        if let method = obj["method"] as? String {
            let params = obj["params"] as? LSPObject ?? [:]
            if let id = obj["id"] {
                var reply: LSPObject = ["jsonrpc": "2.0", "id": id]
                if method == "workspace/configuration", let items = params["items"] as? [Any] {
                    reply["result"] = Array(repeating: NSNull(), count: items.count)
                } else {
                    reply["error"] = ["code": -32601, "message": "Unsupported client request"]
                }
                try wire?.send(reply)
            } else if method == "textDocument/publishDiagnostics",
                let location = params["uri"] as? String,
                let parts = remote?.local(location), let project = approval?.project,
                let doc = documents[[project] + parts], doc.version > 0,
                (params["version"] as? Int ?? doc.version) == doc.version,
                workspace?.buffers[[project] + parts]?.text.utf8.elementsEqual(doc.snapshot.utf8) == true
            {
                let target = [project] + parts
                guard let payload = params["diagnostics"] as? [LSPObject] else { return }
                let messages = payload.prefix(100).compactMap { item -> RustDiagnostic? in
                    guard let value = item["message"] as? String else { return nil }
                    let start = (item["range"] as? LSPObject)?["start"] as? [String: Int]
                    let line = start?["line"].flatMap { (0..<Int.max).contains($0) ? $0 + 1 : nil }
                    let severity = (item["severity"] as? Int).flatMap(RustDiagnostic.Severity.init(rawValue:))
                    return RustDiagnostic(line: line, severity: severity, message: String(value.prefix(1000)))
                }
                guard payload.isEmpty || !messages.isEmpty else { return }
                documents[target]?.diagnostics = messages
                if target == path { diagnosticItems = messages }
            } else if method == "window/logMessage" || method == "window/showMessage" {
                if let type = params["type"] as? Int, type <= 2, let text = params["message"] as? String,
                    let hint = AnalyzerLaunch.toolchainHint(text) {
                    toolchainHint = hint
                }
            }
            return
        }
        guard let id = obj["id"] as? Int else { return }
        if id == 0 && !ready {
            guard let caps = (obj["result"] as? LSPObject)?["capabilities"] as? LSPObject,
                (caps["positionEncoding"] as? String ?? "utf-16") == "utf-16",
                let b = workspace?.buffers[path], !b.large
            else {
                let detail = (obj["error"] as? LSPObject)?["message"] as? String ?? ""
                throw LSPError.invalid(AnalyzerLaunch.toolchainHint(detail)
                    ?? "rust-analyzer could not initialize with UTF-16 positions. Check its version and Cargo setup.")
            }
            timeout?.cancel()
            try notify("initialized", [:])
            ready = true
            try update()
            if let approval {
                UserDefaults.standard.set(approval.root.url.path, forKey: Self.directoryKey(project: approval.project, server: approval.server))
            }
            message = "Connected. Place the editor cursor on a Rust symbol."
            return
        }
        guard let req = pending, req.id == id else { return }
        timeout?.cancel()
        pending = nil
        guard current(req.version), workspace?.buffers[path]?.selection.location == req.offset else {
            message = "Cursor or document changed. Request again."
            return
        }
        if let error = obj["error"] as? LSPObject {
            let detail = error["message"] as? String ?? ""
            if (error["code"] as? Int) == -32801 || detail.lowercased() == "content modified" {
                message = "Content modified"
            } else if (error["code"] as? Int) == -32800 {
                message = "Analyzer request cancelled."
            } else {
                message = AnalyzerLaunch.toolchainHint(detail) ?? "Analyzer could not complete \(req.method). Retry after indexing."
            }
            return
        }
        let result = obj["result"]
        message = "No results."
        switch req.method {
        case "hover":
            let value = (result as? LSPObject)?["contents"]
            let parts = value as? [Any] ?? [value as Any]
            let content = parts.compactMap {
                ($0 as? String) ?? (($0 as? LSPObject)?["value"] as? String)
            }.joined(separator: "\n")
            if !content.isEmpty { message = String(content.prefix(8000)) }
        case "completion":
            let items = result as? [LSPObject] ?? (result as? LSPObject)?["items"] as? [LSPObject] ?? []
            let prefix = (snapshot as NSString).substring(to: req.offset)
            let word = String(prefix.reversed().prefix { $0 == "_" || $0.isLetter || $0.isNumber }.reversed())
            let fallbackRange = [
                "start": try LSPText.position(req.offset - word.utf16.count, in: snapshot),
                "end": try LSPText.position(req.offset, in: snapshot),
            ]
            let matches = items.filter { item in
                guard let name = (item["filterText"] ?? item["label"]) as? String else { return false }
                return word.isEmpty || name.lowercased().hasPrefix(word.lowercased())
            }.sorted { ($0["sortText"] as? String ?? "") < ($1["sortText"] as? String ?? "") }
            for item in matches.prefix(100) {
                guard let label = item["label"] as? String, item["insertTextFormat"] as? Int != 2 else { continue }
                var edits = item["additionalTextEdits"] as? [LSPObject] ?? []
                if let edit = item["textEdit"] as? LSPObject {
                    edits.append(edit)
                } else {
                    edits.append(["range": fallbackRange, "newText": item["insertText"] as? String ?? label])
                }
                addEdit(label, edits, req.version, at: req.offset)
            }
            if automatic { suggestions = Array(choices.prefix(6)) }
        case "rename":
            do { try reviewRename(result, expected: req.version, offset: req.offset) } catch {
                message = error.localizedDescription
            }
        default:
            let locations = result as? [LSPObject] ?? (result as? LSPObject).map { [$0] } ?? []
            for loc in locations.prefix(100) {
                guard let link = (loc["uri"] ?? loc["targetUri"]) as? String, let parts = remote?.local(link),
                    let range = (loc["range"] ?? loc["targetSelectionRange"]) as? LSPObject,
                    let row = (range["start"] as? [String: Int])?["line"],
                    (0..<Int.max).contains(row), let project = path.first
                else { continue }
                choices.append(
                    AnalysisChoice(label: "\(parts.joined(separator:"/")) · \(row + 1)") { [weak self] in
                        guard let self, current(req.version), let workspace,
                            workspace.buffers[path]?.selection.location == req.offset else {
                            throw LSPError.invalid("Location expired.")
                        }
                        let target = [project] + parts
                        workspace.run {
                            guard workspace.project == project else { return }
                            try await workspace.load(target)
                            let r = try LSPText.range(range, in: workspace.text)
                            workspace.select(target, range: r)
                        }
                    })
            }
        }
        if !choices.isEmpty { message = "\(choices.count) results" }
    }
    private func reviewRename(_ result: Any?, expected: Int, offset: Int) throws {
        guard let edit = result as? LSPObject, let project = path.first else {
            throw LSPError.invalid("No rename available.")
        }
        var proposed = [[String]: String]()
        var count = 0
        func collect(_ uri: String, _ edits: [LSPObject], _ revision: Int?) throws {
            guard let parts = remote?.local(uri), let doc = documents[[project] + parts],
                remote?.local(doc.uri)?.elementsEqual(parts, by: { $0.utf8.elementsEqual($1.utf8) }) == true,
                revision == nil || revision == doc.version, proposed[[project] + parts] == nil
            else {
                throw LSPError.invalid(
                    "Rename needs a current, analyzed buffer for every target. Open the affected Rust tabs and include them when starting analysis."
                )
            }
            proposed[[project] + parts] = try LSPText.applying(edits, to: doc.snapshot)
            count += edits.count
        }
        if let changes = edit["documentChanges"] as? [LSPObject], edit["changes"] == nil {
            for change in changes {
                guard let target = change["textDocument"] as? LSPObject, let uri = target["uri"] as? String,
                    let edits = change["edits"] as? [LSPObject], change["kind"] == nil
                else {
                    throw LSPError.invalid("Rename requires unsupported filesystem operations.")
                }
                try collect(uri, edits, target["version"] as? Int)
            }
        } else if let changes = edit["changes"] as? [String: [LSPObject]],
            edit["documentChanges"] == nil
        {
            for (uri, edits) in changes { try collect(uri, edits, nil) }
        } else {
            throw LSPError.invalid("Unsupported workspace edit.")
        }
        guard count > 0 else { throw LSPError.invalid("No rename edits.") }
        let files = proposed.keys.map { $0.dropFirst().joined(separator: "/") }.sorted().joined(
            separator: ", ")
        choices.append(
            AnalysisChoice(label: "Apply \(count) rename edits · " + files) { [weak self] in
                guard let self, current(expected), let workspace,
                    workspace.buffers[path]?.selection.location == offset else {
                    throw LSPError.invalid("Documents changed. Request rename again.")
                }
                for (target, replacement) in proposed { workspace.edit(target, text: replacement) }
                message = "Rename applied to local buffers."
            })
    }
    private func current(_ expected: Int) -> Bool {
        ready && version == expected && workspace?.file == path
            && documents.allSatisfy { key, doc in
                workspace?.buffers[key]?.text.utf8.elementsEqual(doc.snapshot.utf8) == true
            }
    }
    private func addEdit(_ label: String, _ edits: [LSPObject], _ expected: Int, at offset: Int) {
        choices.append(
            AnalysisChoice(label: String(label.prefix(180))) { [weak self] in
                guard let self, current(expected), let workspace,
                    workspace.buffers[path]?.selection.location == offset,
                    let primary = edits.last, let range = primary["range"] as? LSPObject,
                    let insertion = primary["newText"] as? String
                else { throw LSPError.invalid("Completion expired.") }
                let replacement = try LSPText.applying(edits, to: snapshot)
                let main = try LSPText.range(range, in: snapshot)
                var caret = main.location + insertion.utf16.count
                for edit in edits.dropLast() {
                    guard let value = edit["range"] as? LSPObject, let text = edit["newText"] as? String
                    else { continue }
                    let r = try LSPText.range(value, in: snapshot)
                    if NSMaxRange(r) <= main.location { caret += text.utf16.count - r.length }
                }
                workspace.edit(path, text: replacement)
                workspace.select(path, range: NSRange(location: caret, length: 0))
                message = "Applied to the local buffer."
            })
    }
}
