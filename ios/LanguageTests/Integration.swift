// Linux host adapter for the iOS-only editor, Combine bindings and Keychain.
// Exercise the production analysis controller, SSH job, buffers and libssh2 bridge.
import Foundation

protocol ObservableObject {}
@propertyWrapper struct Published<T> { var wrappedValue: T }
struct Item {
    var bytes: Data
    func read() throws -> Data? { bytes }
}
struct Server {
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
        let server = Server(
            port: Int(args[1])!, user: args[2], trust: Item(bytes: Data(base64Encoded: args[3])!))
        let secret = try String(contentsOfFile: args[4], encoding: .utf8)
        let root = args[5]
        let workspace = Workspace()
        let path = workspace.file!
        let source = try String(contentsOfFile: root + "/src/main.rs", encoding: .utf8)
        workspace.buffers[path] = .init(text: source, selection: NSRange(location: 0, length: 0))
        let other = ["fixture", "src", "other.rs"]
        let otherSource = try String(contentsOfFile: root + "/src/other.rs", encoding: .utf8)
        workspace.buffers[other] = .init(text: otherSource, selection: NSRange(location: 0, length: 0))
        func start() {
            analysis.start(
                server, secret: secret, directory: root, workspace: workspace, includeOpenRustFiles: true)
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
        // Cancel an established channel and immediately supersede a queued restart.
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
        try await until { !analysis.diagnostics.isEmpty }
        let disk = try String(contentsOfFile: root + "/src/main.rs", encoding: .utf8)
        precondition(disk == source)
        print(
            "PASS rust-analyzer over pinned SSH: definition, hover, references, rename, incremental completion, diagnostics and unchanged remote source"
        )
    }
}
