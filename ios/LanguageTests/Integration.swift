// Linux host adapter for the iOS-only editor, Combine bindings and Keychain.
// Exercise the production analysis controller, SSH job, buffers and libssh2 bridge.
import Foundation

protocol ObservableObject {}
@propertyWrapper struct Published<T> { var wrappedValue: T }
final class Item {
    var bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    func read() throws -> Data? { bytes }
}
struct Server {
    var id = UUID()
    var root = ".", shell = "POSIX", host = "127.0.0.1"
    let port: Int, user: String
    var keyAuth = true
    let trust: Item
    var credential = Item(bytes: Data())
    func validate() throws {}
}
struct HostChallenge: Error { let server: Server, old: Data?, new: Data }
struct GitFailure: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}
@MainActor final class Workspace {
    struct Buffer {
        var text: String
        var selection: NSRange
        var large = false
    }
    let project: String? = "fixture"
    var file: [String]? = ["fixture", "src", "main.rs"]
    var buffers = [[String]: Buffer]()
    var text: String { buffers[file!]!.text }
    func run(_ work: @escaping @MainActor () async throws -> Void) { Task { try await work() } }
    func load(_ path: [String]) async throws { file = path }
    func select(_ path: [String], range: NSRange) { buffers[path]!.selection = range }
    func edit(_ path: [String], text: String) { buffers[path]!.text = text }
}

@main struct Integration {
    @MainActor static func main() async throws {
        let analysis = RustAnalysis()
        do {
            try await exercise(analysis)
        } catch {
            await analysis.stopAndWait()
            throw error
        }
        await analysis.stopAndWait()
        print("PASS rust-analyzer integration and joined SSH worker shutdown")
    }

    @MainActor private static func exercise(_ analysis: RustAnalysis) async throws {
        let args = CommandLine.arguments
        var server = Server(
            port: Int(args[1])!, user: args[2], trust: Item(bytes: Data(base64Encoded: args[3])!))
        let secret = try String(contentsOfFile: args[4], encoding: .utf8)
        server.credential = Item(bytes: Data(secret.utf8))
        let root = args[5]
        let workspace = Workspace()
        defer { RustAnalysis.forgetDirectory(project: "fixture", server: server) }
        let remoteWorkspace = URL(fileURLWithPath: root).deletingLastPathComponent().path
        let crate = URL(fileURLWithPath: root).lastPathComponent
        workspace.file = ["fixture", crate, "src", "main.rs"]
        let path = workspace.file!
        let source = try String(contentsOfFile: root + "/src/main.rs", encoding: .utf8)
        workspace.buffers[path] = .init(text: source, selection: NSRange(location: 0, length: 0))
        let other = ["fixture", crate, "src", "other.rs"]
        let otherSource = try String(contentsOfFile: root + "/src/other.rs", encoding: .utf8)
        workspace.buffers[other] = .init(text: otherSource, selection: NSRange(location: 0, length: 0))
        func start(restore: Bool = false) {
            analysis.start(
                server, secret: "", directory: root, workspace: workspace, includeOpenRustFiles: true,
                restoreOnForeground: restore, workspaceDirectory: remoteWorkspace)
        }
        func until(_ condition: () -> Bool) async throws {
            for _ in 0..<300 {
                if condition() { return }
                guard analysis.active else { throw GitFailure(analysis.message) }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            throw GitFailure("Timeout: " + analysis.message)
        }
        start()
        try await until { analysis.ready }
        precondition(RustAnalysis.savedDirectory(project: "fixture", server: server) == root)
        precondition(RustAnalysis.savedDirectory(project: "another-project", server: server) == nil)
        var otherServer = server
        otherServer.id = UUID()
        precondition(RustAnalysis.savedDirectory(project: "fixture", server: otherServer) == nil)
        analysis.suspend()
        analysis.enterForeground()
        analysis.resumeIfRequested()
        precondition(!analysis.active && analysis.canReconnect)
        precondition(analysis.canReconnect(to: server) && !analysis.canReconnect(to: otherServer))
        // Cancel an established channel and immediately supersede a queued restart.
        analysis.reconnect()
        try await until { analysis.ready }
        analysis.stop()
        start()
        start()
        try await until { analysis.ready }
        func cursor(_ substring: String, _ advance: Int = 1) {
            let r = (workspace.text as NSString).range(of: substring, options: .backwards)
            precondition(r.location != NSNotFound)
            workspace.select(path, range: NSRange(location: r.location + advance, length: 0))
        }
        func query(_ method: String, _ name: String = "") async throws {
            for _ in 0..<20 {
                analysis.request(method, newName: name)
                try await until { !analysis.message.hasPrefix("Requesting") }
                // Cargo indexing can invalidate an in-flight server query.
                if analysis.message.lowercased() != "content modified" { return }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            throw GitFailure("Continuous analyzer invalidation: " + method)
        }
        cursor("square(2)")
        // Cargo metadata loading is asynchronous after initialize.
        for _ in 0..<30 {
            try await query("definition")
            if !analysis.choices.isEmpty { break }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        guard !analysis.choices.isEmpty else {
            throw GitFailure("Missing definition: " + analysis.message)
        }
        for _ in 0..<60 {
            try await query("references")
            if analysis.choices.count >= 3 { break }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        guard analysis.choices.count >= 3 else { throw GitFailure("References: " + analysis.message) }
        guard analysis.choices.contains(where: { $0.label.contains("src/other.rs") }) else {
            throw GitFailure("Cross-file reference missing.")
        }
        workspace.file = other
        analysis.focus(other)
        precondition(analysis.ready && analysis.path == other && analysis.choices.isEmpty)
        let otherOffset = (otherSource as NSString).range(of: "square").location + 1
        workspace.select(other, range: NSRange(location: otherOffset, length: 0))
        try await query("definition")
        guard analysis.choices.contains(where: { $0.label.contains("src/main.rs") }) else {
            throw GitFailure("Definition missing after switching to an approved tab: " + analysis.message)
        }
        workspace.file = path
        analysis.focus(path)
        try await query("definition")
        guard let definition = analysis.choices.first else { throw GitFailure("Definition missing.") }
        try definition.action()
        try await until {
            workspace.buffers[path]!.selection.location == (source as NSString).range(of: "square").location
        }
        cursor("square(2)")
        try await query("hover")
        guard analysis.message.contains("square") else {
            throw GitFailure("Hover: " + analysis.message)
        }
        try await query("rename", "squared")
        guard let rename = analysis.choices.first else {
            throw GitFailure("Rename: " + analysis.message)
        }
        workspace.edit(other, text: otherSource + "// unsent")
        do {
            try rename.action()
            throw GitFailure("Stale rename accepted.")
        } catch is LSPError {}
        precondition(workspace.text == source)
        workspace.edit(other, text: otherSource)
        try rename.action()
        guard workspace.buffers[other]!.text.contains("super::squared(") else {
            throw GitFailure("Cross-file rename incomplete.")
        }
        guard workspace.text.contains("fn squared"), workspace.text.contains("squared(2)") else {
            throw GitFailure("Incomplete rename.")
        }
        workspace.edit(
            path, text: workspace.text.replacingOccurrences(of: "squared(2)", with: "squ(2)"))
        cursor("squ(2)", 3)
        analysis.edited(path, suggest: true)
        try await until { !analysis.suggestions.isEmpty }
        guard let completion = analysis.suggestions.first(where: { $0.label.contains("squared") })
        else { throw GitFailure("Completion: " + analysis.message) }
        try completion.action()
        workspace.edit(path, text: workspace.text + "\nfn broken( {\n")
        analysis.edited(path)
        try await until {
            analysis.diagnosticItems?.contains { $0.severity == .error && $0.line != nil } == true
        }
        workspace.edit(path, text: workspace.text.replacingOccurrences(of: "\nfn broken( {\n", with: ""))
        analysis.edited(path)
        precondition(analysis.diagnosticItems == nil, "An edited buffer must invalidate the previous diagnostic count.")
        let disk = try String(contentsOfFile: root + "/src/main.rs", encoding: .utf8)
        precondition(disk == source)
        let otherDisk = try String(contentsOfFile: root + "/src/other.rs", encoding: .utf8)
        precondition(otherDisk == otherSource)

        start(restore: true)
        try await until { analysis.ready }
        analysis.suspend()
        analysis.suspend()
        precondition(!analysis.active)
        analysis.enterForeground()
        analysis.resumeIfRequested()
        try await until { analysis.ready && analysis.path == path }
        analysis.closed(other)
        precondition(analysis.active)
        workspace.file = other
        analysis.focus(other)
        precondition(!analysis.active && !analysis.canReconnect)
        workspace.file = path
        precondition(analysis.canReconnect)
        analysis.reconnect()
        try await until { analysis.ready }
        analysis.suspend()
        let pinned = server.trust.bytes
        server.trust.bytes = Data(repeating: 0xff, count: pinned.count)
        analysis.enterForeground()
        analysis.resumeIfRequested()
        precondition(!analysis.active && !analysis.canReconnect)
        precondition(analysis.message.contains("trusted host key changed"))
        server.trust.bytes = pinned

        func checkLaunchFailure(_ directory: String, _ expected: String) async throws {
            analysis.start(server, secret: "", directory: directory, workspace: workspace)
            for _ in 0..<100 where analysis.active { try await Task.sleep(nanoseconds: 100_000_000) }
            guard !analysis.active, analysis.message.contains(expected) else {
                throw GitFailure("Expected analyzer launch error: " + analysis.message)
            }
            precondition(RustAnalysis.savedDirectory(project: "fixture", server: server) == root)
        }
        try await checkLaunchFailure(root + "/missing", "Cannot open the remote Cargo directory")
        try await checkLaunchFailure(root + "/src", "Cargo.toml is missing")
        let alias = root + " link"
        try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: root)
        try await checkLaunchFailure(alias, "resolves to a different path")
        print(
            "PASS rust-analyzer over pinned SSH: analysis tools, approved tab switching, foreground reconnect, scoped directory recall, launch errors and unchanged remote source"
        )
    }
}
