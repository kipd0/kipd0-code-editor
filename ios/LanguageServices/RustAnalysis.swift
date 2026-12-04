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
        let buffers = SSHBuffers(limit: 0)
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
        let directory = root.url.path.replacingOccurrences(of: "'", with: "'\"'\"'")
        let code: Int32
        do { code = try buffers.stdio(client, command: "cd '\(directory)' && exec rust-analyzer") } catch {
            throw parseError ?? error
        }
        throw LSPError.invalid(
            "rust-analyzer exited (\(code)). Check its installation and the remote Cargo directory.")
    }
}

struct AnalysisChoice: Identifiable {
    let id = UUID()
    let label: String
    let action: @MainActor () throws -> Void
}

@MainActor
final class RustAnalysis: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var ready = false
    @Published var message = ""
    @Published private(set) var diagnostics = [String]()
    @Published private(set) var choices = [AnalysisChoice]()
    @Published private(set) var suggestions = [AnalysisChoice]()
    private var automatic = false
    private(set) var path = [String]()
    private var remote: LSPRoot?
    private var uri = ""
    private struct Document {
        let uri: String
        var snapshot = ""
        var version = 0
    }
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

    func stop(_ reason: String = "") {
        generation = UUID()
        worker?.cancel()
        debounce?.cancel()
        timeout?.cancel()
        wire = nil
        workspace = nil
        active = false
        ready = false
        documents.removeAll()
        path = []
        pending = nil
        diagnostics = []
        choices = []
        suggestions = []
        message = reason
    }
    // UI stop is synchronous. A caller that owns the process lifetime must also join the worker.
    func stopAndWait() async {
        stop()
        await worker?.value
    }

    func start(
        _ server: Server, secret: String, directory: String, workspace: Workspace,
        includeOpenRustFiles: Bool = false
    ) {
        stop()
        do {
            guard server.shell != "PowerShell", let path = workspace.file,
                path.first == workspace.project,
                path.last?.hasSuffix(".rs") == true, workspace.buffers[path]?.large == false
            else {
                throw LSPError.invalid("Open a small Rust source file and select a POSIX server.")
            }
            let root = try LSPRoot(directory)
            uri = try root.uri(Array(path.dropFirst()))
            self.path = path
            self.remote = root
            self.workspace = workspace
            let targets =
                includeOpenRustFiles
                ? workspace.buffers.keys.filter {
                    $0.first == workspace.project && $0.last?.hasSuffix(".rs") == true
                        && workspace.buffers[$0]?.large == false
                } : [path]
            guard targets.reduce(0, { $0 + (workspace.buffers[$1]?.text.utf8.count ?? 0) }) <= 1024 * 1024
            else {
                throw LSPError.invalid("Open Rust sources exceed the 1 MiB session limit.")
            }
            for target in targets {
                documents[target] = Document(uri: try root.uri(Array(target.dropFirst())))
            }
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
                    try await SSHJob().run(server, secret: secret) { client in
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
                        stop(
                            error is HostChallenge
                                ? "Verify the host key using Test Connection first." : error.localizedDescription)
                    }
                }
            }
        } catch { stop(error.localizedDescription) }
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
        choices = []
        diagnostics = []
        suggestions = []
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
                    let prefix = (b.text as NSString).substring(to: b.selection.location)
                    if let last = prefix.last, last.isLetter || last.isNumber || last == "_" || last == "." {
                        request("completion", inline: true)
                    }
                }
            } catch { stop(error.localizedDescription) }
        }
    }
    private func update() throws {
        guard ready else { return }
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
            guard ready, let b = workspace?.buffers[path] else { return }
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
                remote?.local(location) == Array(path.dropFirst()), let doc = documents[path],
                (params["version"] as? Int ?? doc.version) == doc.version,
                workspace?.buffers[path]?.text.utf8.elementsEqual(snapshot.utf8) == true
            {
                diagnostics = (params["diagnostics"] as? [LSPObject] ?? []).prefix(100).compactMap { item in
                    guard let value = item["message"] as? String else { return nil }
                    let start = (item["range"] as? LSPObject)?["start"] as? [String: Int]
                    return
                        "Line \((start?["line"].flatMap { (0..<Int.max).contains($0) ? $0 + 1 : nil }) ?? 0) · "
                        + String(value.prefix(1000))
                }
            }
            return
        }
        guard let id = obj["id"] as? Int else { return }
        if id == 0 && !ready {
            guard let caps = (obj["result"] as? LSPObject)?["capabilities"] as? LSPObject,
                (caps["positionEncoding"] as? String ?? "utf-16") == "utf-16",
                let b = workspace?.buffers[path], !b.large
            else { throw LSPError.invalid("Analyzer initialization failed.") }
            timeout?.cancel()
            version = 0
            try notify("initialized", [:])
            ready = true
            try update()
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
            message = String((error["message"] as? String ?? "Request failed.").prefix(1000))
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
            do { try reviewRename(result, expected: req.version) } catch {
                message = error.localizedDescription
            }
        default:
            let locations = result as? [LSPObject] ?? (result as? LSPObject).map { [$0] } ?? []
            for loc in locations.prefix(100) {
                guard let link = loc["uri"] as? String, let parts = remote?.local(link),
                    let range = loc["range"] as? LSPObject,
                    let row = (range["start"] as? [String: Int])?["line"],
                    (0..<Int.max).contains(row), let project = path.first
                else { continue }
                choices.append(
                    AnalysisChoice(label: "\(parts.joined(separator:"/")) · \(row + 1)") { [weak self] in
                        guard let self, current(req.version), let workspace else {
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
    private func reviewRename(_ result: Any?, expected: Int) throws {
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
                guard let self, current(expected), let workspace else {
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
