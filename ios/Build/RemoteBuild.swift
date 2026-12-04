import Foundation

enum BuildAction: String, CaseIterable { case build = "Build", test = "Test", run = "Run" }

struct BuildProfile {
    let directory: String
    let command: String
    let environment: String

    func invocation(root: String, windows: Bool) throws -> String {
        guard directory.isEmpty || SyncPolicy.validPath(directory),
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !command.contains("\0") else {
            throw SyncFailure("Enter a command and a relative working directory.")
        }
        var path = directory.isEmpty ? root : root + "/" + directory
        var setup = [String]()
        for line in environment.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
            guard pair.count == 2, pair.allSatisfy({ $0.range(of: #"^[A-Za-z_][A-Za-z_0-9]*$"#, options: .regularExpression) != nil }) else {
                throw SyncFailure("Use NAME=SERVER_VARIABLE for each environment reference.")
            }
            let name = pair[0], reference = pair[1]
            setup.append(windows
                ? "if (!(Test-Path Env:\(reference))) { exit 125 }; $env:\(name) = $env:\(reference)"
                : "export \(name)=\"${\(reference)?Missing server environment variable}\"")
        }
        if windows {
            if path.range(of: #"^/[A-Za-z]:/"#, options: .regularExpression) != nil { path.removeFirst() }
            guard path.range(of: #"^[A-Za-z]:/"#, options: .regularExpression) != nil else {
                throw SyncFailure("Native Windows builds need a drive-qualified SFTP workspace.")
            }
            let encodedPath = Data(path.utf8).base64EncodedString()
            let location = "[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('\(encodedPath)'))"
            let script = (["$ErrorActionPreference = 'Stop'", "Set-Location -LiteralPath (\(location))"] + setup +
                [command, "if ($null -ne $LASTEXITCODE) { exit $LASTEXITCODE }; if (!$?) { exit 1 }; exit 0"]).joined(separator: "\n")
            guard let encoded = script.data(using: .utf16LittleEndian) else { throw SyncFailure("Cannot encode PowerShell command.") }
            return "powershell.exe -NoProfile -NonInteractive -EncodedCommand " + encoded.base64EncodedString()
        }
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
        let script = (["cd " + quote(path) + " || exit 125"] + setup + [command]).joined(separator: "\n")
        return "sh -c " + quote(script)
    }
}

// Only a bounded tail crosses to the UI, at the display timer's cadence.
final class BuildOutput {
    private let lock = NSLock()
    private var data = Data()
    private var interrupted = false
    private var changed = false
    func execute(client: OpaquePointer, command: String, terminal: Bool) throws -> Int32 {
        let context = Unmanaged.passUnretained(self).toOpaque()
        var code: Int32 = -1
        let error = ws_command(client, command, terminal ? Int32(WS_PTY_EXEC) : Int32(WS_EXEC), &code, { ctx, bytes, count, _ in
            guard let bytes else { return }
            Unmanaged<BuildOutput>.fromOpaque(ctx!).takeUnretainedValue().append(Data(bytes: bytes, count: count))
        }, { ctx, bytes, capacity, _, _ in
            guard let bytes, capacity > 0, Unmanaged<BuildOutput>.fromOpaque(ctx!).takeUnretainedValue().takeInterrupt() else { return 0 }
            bytes[0] = 3
            return 1
        }, context)
        if let error { throw SyncFailure(String(cString: error)) }
        return code
    }

    func append(_ bytes: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(bytes)
        if data.count > 65536 { data.removeFirst(data.count - 65536) }
        changed = true
    }
    func display() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard changed else { return nil }
        changed = false
        return String(decoding: data, as: UTF8.self)
    }
    func interrupt() {
        lock.lock(); defer { lock.unlock() }
        interrupted = true
    }
    func takeInterrupt() -> Bool {
        lock.lock(); defer { lock.unlock() }
        defer { interrupted = false }
        return interrupted
    }
}

struct BuildLocation: Hashable {
    let path: String
    let line: Int

    func selection(in source: NSString) throws -> NSRange {
        var offset = 0
        for _ in 1..<line {
            guard offset < source.length else { throw SyncFailure("Diagnostic line exceeds file length.") }
            var end = 0, contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            guard end > contentsEnd else { throw SyncFailure("Diagnostic line exceeds file length.") }
            offset = end
        }
        return NSRange(location: offset, length: 0)
    }

    static func parse(_ output: String, root: String, directory: String, parser: String) -> [Self] {
        guard parser != "Off" else { return [] }
        let pattern = parser == "Rust" ? #"^\s*-->\s+(.+?):([0-9]+):[0-9]+\s*$"# : #"^(.+?\.java):([0-9]+):"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        var seen = Set<Self>()
        var result = [Self]()
        let plain = output.replacingOccurrences(of: #"\x1B\[[0-9;]*m"#, with: "", options: .regularExpression)
        for raw in plain.components(separatedBy: .newlines) {
            let text = raw as NSString
            guard let m = expression.firstMatch(in: raw, range: NSRange(location: 0, length: text.length)),
                  let line = Int(text.substring(with: m.range(at: 2))), line > 0 else { continue }
            var path = text.substring(with: m.range(at: 1)).replacingOccurrences(of: "\\", with: "/")
            let windowsRoot = root.range(of: #"^/?[A-Za-z]:/"#, options: .regularExpression) != nil
            let prefix = windowsRoot && root.hasPrefix("/") ? String(root.dropFirst()) : root
            if path.hasPrefix(root + "/") { path.removeFirst(root.count + 1) }
            else if windowsRoot && path.lowercased().hasPrefix(prefix.lowercased() + "/") {
                path = String(path.split(separator: "/").dropFirst(prefix.split(separator: "/").count).joined(separator: "/"))
            }
            else {
                if path.hasPrefix("./") { path.removeFirst(2) }
                if !directory.isEmpty { path = directory + "/" + path }
            }
            guard SyncPolicy.validPath(path) else { continue }
            let location = Self(path: path, line: line)
            if seen.insert(location).inserted { result.append(location) }
            if result.count == 100 { break }
        }
        return result
    }
}

struct BuildSettings: Codable, Equatable {
    var directory = ""
    var build = ""
    var test = ""
    var run = ""
    var artifacts = ""
    var environment = ""
    var parser = "Rust"

    func profile(_ action: BuildAction) -> BuildProfile {
        let command: String
        switch action {
        case .build: command = build
        case .test: command = test
        case .run: command = run
        }
        return BuildProfile(directory: directory, command: command, environment: environment)
    }

    func execute(_ action: BuildAction, profileName: String, plan: SyncPlan, choices: Set<String>,
                 engine: SyncEngine, client: OpaquePointer, windows: Bool, output: BuildOutput,
                 historyKey: String, started: () -> Void) throws -> BuildRecord {
        let invocation = try profile(action).invocation(root: engine.files.helper == nil ? engine.files.destination : ".", windows: windows)
        return try engine.withBuildSnapshot(plan, choices: choices) { digest in
            guard try engine.files.kind(directory) == .directory else {
                throw SyncFailure("Working directory is unavailable.")
            }
            var record = BuildRecord(id: UUID(), profile: profileName, action: action.rawValue,
                                     root: engine.files.destination, snapshot: digest, started: Date())
            if let helper = engine.files.helper {
                let paths = artifacts.split(whereSeparator: \.isNewline).map(String.init)
                guard paths.count <= 64, paths.allSatisfy(SyncPolicy.validPath) else {
                    throw SyncFailure("Enter up to 64 valid relative artifact paths.")
                }
                let sources = plan.rows.compactMap { row in row.local.map { [row.path, $0] } }
                record.jobDirectory = directory
                record.jobParser = parser
                record.helperScope = engine.store.scope
                record.artifactPaths = Array(Set(paths)).sorted()
                record.result = "Submission unconfirmed"
                try record.save(key: historyKey)
                let reply = try helper.call(["op": "start", "id": record.jobID, "root": record.root,
                                             "sources": sources, "command": invocation, "artifacts": paths])
                guard reply.state == "running" else { throw SyncFailure("Unconfirmed helper job.") }
                record.result = "Submitted"
                try record.save(key: historyKey)
                return record
            }
            try record.save(key: historyKey)
            try engine.files.checkCancellation()
            let start = ProcessInfo.processInfo.systemUptime
            started()
            do {
                let code = try output.execute(client: client, command: invocation, terminal: true)
                record.result = "Exit " + String(code)
            } catch {
                record.result = "Exit unknown · " + error.localizedDescription
            }
            record.duration = ProcessInfo.processInfo.systemUptime - start
            try record.save(key: historyKey)
            return record
        }
    }

}

struct BuildRecord: Identifiable, Codable {
    let id: UUID
    let profile: String
    let action: String
    let root: String
    let snapshot: String
    let started: Date
    var result = "Exit unconfirmed"
    var duration: TimeInterval?

    var snapshotRoot: String?
    var jobDirectory: String?
    var jobParser: String?
    var helperScope: String?
    var artifactPaths: [String]?
    var logOffset: Int?
    var jobID: String { id.uuidString.lowercased().replacingOccurrences(of: "-", with: "") }

    // Call while holding the workspace lease. Keep commands and output out of persisted history.
    func save(key: String) throws {
        let old = UserDefaults.standard.data(forKey: key)
        var history = try old.map { try JSONDecoder().decode([Self].self, from: $0) } ?? []
        history.removeAll { $0.id == id }
        history.insert(self, at: 0)
        UserDefaults.standard.set(try JSONEncoder().encode(Array(history.prefix(30))), forKey: key)
    }
}
