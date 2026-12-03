import Foundation
import Glibc

private func require(_ condition: @autoclosure () throws -> Bool, _ detail: String = "",
                     file: StaticString = #fileID, line: UInt = #line) throws {
    guard try condition() else { throw SyncFailure("\(file):\(line) failed: \(detail)") }
}

private func rejects(_ label: String, _ operation: () throws -> Void) throws {
    do { try operation() } catch { return }
    throw SyncFailure("Expected rejection: " + label)
}

private struct Fixture {
    let root: URL
    let port: Int32
    let slowPort: Int32
    let user: String
    let key: String
    let pin: [UInt8]
    let policy: SyncPolicy
    var checkout: URL { root.appendingPathComponent("local", isDirectory: true) }
    var parent: URL { root.appendingPathComponent("sftp", isDirectory: true) }
    var remote: URL { parent.appendingPathComponent("project", isDirectory: true) }
    var metadata: URL { root.appendingPathComponent("state", isDirectory: true) }
    let fm = FileManager.default

    init() throws {
        root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        port = Int32(CommandLine.arguments[2])!
        user = CommandLine.arguments[3]
        slowPort = Int32(CommandLine.arguments[4])!
        key = try String(contentsOf: root.appendingPathComponent("identity"), encoding: .utf8)
        let pub = try String(contentsOf: root.appendingPathComponent("host.pub"), encoding: .utf8)
        let blob = Data(base64Encoded: String(pub.split(separator: " ")[1]))!
        var digest = [UInt8](repeating: 0, count: 32)
        blob.withUnsafeBytes { ws_sha256($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &digest) }
        pin = digest
        policy = try SyncPolicy(exclude: "*.cache\nvendor/generated", include: "build\n.config\n.env\n*.pem")
        try fm.createDirectory(at: checkout, withIntermediateDirectories: true)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
    }

    func session<T>(folder: String = "project", profile: String = "server-1", policy override: SyncPolicy? = nil,
                    local: URL? = nil, paced: Bool = false,
                    report: @escaping (String, OpaquePointer) -> Void = { _, _ in },
                    _ work: (SyncEngine) throws -> T) throws -> T {
        guard let client = ws_new() else { throw SyncFailure("SSH allocation failed") }
        defer { ws_free(client) }
        var fingerprint = [UInt8](repeating: 0, count: 32)
        try require(ws_connect(client, "127.0.0.1", paced ? slowPort : port, &fingerprint) == nil && fingerprint == pin)
        try require(ws_auth(client, fingerprint, user, key, 1) == nil)
        let files = try SyncFiles(root: local ?? checkout, client: client, profileRoot: parent.path, folder: folder, checkCancellation: {})
        let store = try SyncStore(directory: metadata, workspace: ["project", files.localID],
                                  endpoint: [profile, user, files.hostKey, files.destination])
        return try work(SyncEngine(files: files, store: store, policy: override ?? policy, report: { report($0, client) }))
    }

    func put(_ base: URL, _ path: String, _ bytes: Data) throws {
        let url = base.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
    }

    func put(_ base: URL, _ path: String, _ text: String) throws { try put(base, path, Data(text.utf8)) }
    func read(_ base: URL, _ path: String) throws -> Data { try Data(contentsOf: base.appendingPathComponent(path)) }
    func exists(_ base: URL, _ path: String) -> Bool { fm.fileExists(atPath: base.appendingPathComponent(path).path) }
    func remove(_ base: URL, _ path: String) throws { try fm.removeItem(at: base.appendingPathComponent(path)) }
}

@main
private struct Integration {
    static func main() throws {
        let f = try Fixture()
        try manifests(f)
        try conflicts(f)
        try interruptions(f)
        try verification(f)
        try boundaries(f)
        try buildGate(f)
        try slow(f)
        print("PASS production synchronization over verified OpenSSH/SFTP")
    }

    static func buildGate(_ f: Fixture) throws {
        let source = f.root.appendingPathComponent("build-local")
        try f.put(source, "Main.java", "class Main { public static void main(String[] args) { System.exit(17); } }")
        let policy = try SyncPolicy(verifyUnchanged: true)
        let remote = f.parent.appendingPathComponent("build-gate")
        try f.put(remote, "target/cache", "retain")
        var client: OpaquePointer?
        try f.session(folder: "build-gate", policy: policy, local: source, report: { _, c in client = c }) { engine in
            let reviewed = try engine.preview()
            try engine.withBuildSnapshot(reviewed, choices: []) { digest in
                try require(digest.count == 64)
                var code: Int32 = -1
                let command = "cd '" + remote.path + "' && java -m jdk.compiler/com.sun.tools.javac.Main -d target Main.java && java -cp target Main"
                let error = ws_command(client, command, 0, &code, { _, _, _, _ in }, nil, nil)
                try require(error == nil && code == 17)
            }
            try f.put(remote, "Main.java", "conflict")
            let conflict = try engine.preview()
            var ran = false
            try rejects("unresolved conflict") {
                try engine.withBuildSnapshot(conflict, choices: []) { _ in ran = true }
            }
            try rejects("stale build review") {
                try engine.withBuildSnapshot(reviewed, choices: []) { _ in ran = true }
            }
            try require(!ran)
            try require(try f.read(remote, "target/cache") == Data("retain".utf8))
        }
        print("PASS verified remote compile, exit status, cache retention and failed-sync build gate")
    }

    static func manifests(_ f: Fixture) throws {
        // Write an ordinary workspace before the first network connection.
        for index in 0..<36 { try f.put(f.checkout, "src/\(index).txt", "line \(index)\r\n") }
        try f.put(f.checkout, "src/🌱.bin", Data([0, 255, 1, 13, 10]))
        try f.put(f.checkout, "empty", Data())
        try f.put(f.checkout, "already", "identical")
        try f.put(f.checkout, "build/source", "explicit source")
        try f.put(f.checkout, ".config/example", "included")
        for path in [".git/config", ".env", "auth.pem", "node_modules/lib/index", "nested/output.cache", "vendor/generated/a"] {
            try f.put(f.checkout, path, "excluded")
        }
        try f.put(f.checkout, "renamed-key.txt", "-----BEGIN OPENSSH PRIVATE KEY-----")
        try f.put(f.remote, "already", "identical")
        try f.put(f.remote, "server-only", "untouched")
        try f.put(f.remote, "target/cache", "retained")
        try f.fm.createSymbolicLink(at: f.checkout.appendingPathComponent("outside"), withDestinationURL: f.root)
        let plan = try f.session { engine -> SyncPlan in
            let plan = try engine.preview()
            try require(engine.files.payload.written == 0 && !f.exists(f.remote, "src"))
            try require(plan.rows.filter { $0.action == .upload }.count == 40)
            try require(plan.rows.first { $0.path == "already" }?.action == .identical)
            try require(plan.rows.first { $0.path == "renamed-key.txt" }?.action == .excluded)
            try require(plan.rows.first { $0.path == "outside" }?.action == .excluded)
            try require(plan.rows.first { $0.path == "server-only" }?.action == .remoteOnly)
            return plan
        }
        try f.session { engine in
            let result = try engine.apply(plan, choices: [])
            try require(result.uploaded == 40 && result.deleted == 0 && result.bytes > 0)
            try require(engine.files.payload.written == UInt64(result.bytes))
        }
        try require(try f.read(f.remote, "src/🌱.bin") == f.read(f.checkout, "src/🌱.bin"))
        try require(try f.read(f.remote, "empty").isEmpty)
        try require(!f.exists(f.remote, ".git") && !f.exists(f.remote, ".env") && !f.exists(f.remote, "auth.pem"))
        try require(!f.exists(f.remote, "node_modules") && !f.exists(f.remote, "nested") && !f.exists(f.remote, "outside"))
        try require(try f.read(f.remote, "target/cache") == Data("retained".utf8))
        try f.session { engine in
            let plan = try engine.preview()
            let result = try engine.apply(plan, choices: [])
            try require(result.uploaded == 0 && result.deleted == 0)
            try require(engine.files.payload == (0, 0), "unchanged sync transferred file payload")
        }
        print("PASS offline batch, first-sync adoption, exclusions/overrides, binary/empty/Unicode, zero file bytes in either direction on repeat")

        for path in ["src/0.txt", "src/1.txt"] {
            let url = f.checkout.appendingPathComponent(path)
            let time = try f.fm.attributesOfItem(atPath: url.path)[.modificationDate]!
            try f.put(f.checkout, path, "edit !\r\n")
            try f.fm.setAttributes([.modificationDate: time], ofItemAtPath: url.path)
        }
        try f.fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: f.remote.appendingPathComponent("src/0.txt").path)
        try f.session { engine in
            let result = try engine.apply(engine.preview(), choices: [])
            try require(result.uploaded == 2 && result.bytes == 16 && engine.files.payload.written == 16)
        }
        let mode = try f.fm.attributesOfItem(atPath: f.remote.appendingPathComponent("src/0.txt").path)[.posixPermissions] as? NSNumber
        try require(mode?.intValue == 0o750)
        print("PASS same-size/mtime changes upload only the two edited files and retain remote mode")

        try f.session(folder: "another") { engine in
            let independent = try engine.preview()
            try require(!f.exists(f.parent, "another"), "preview created remote directory")
            try require(independent.rows.contains { $0.path == "src/0.txt" && $0.action == .upload && $0.baseline == nil })
            try rejects("cross-root preview") { _ = try engine.apply(plan, choices: []) }
        }
        try f.session(profile: "second-profile") { engine in
            try require(try engine.preview().rows.contains { $0.path == "already" && $0.action == .identical && $0.baseline == nil })
            try rejects("concurrent workspace job") {
                _ = try SyncStore(directory: f.metadata, workspace: ["project", engine.files.localID], endpoint: ["another"])
            }
        }
        print("PASS independent roots/profile baselines and workspace-wide exclusion")
    }

    static func conflicts(_ f: Fixture) throws {
        let path = "src/3.txt"
        try f.put(f.remote, path, "server edit")
        try f.session(policy: SyncPolicy(verifyUnchanged: true)) { engine in
            try require(try engine.preview().rows.first { $0.path == path }?.action == .conflict)
        }
        try f.put(f.checkout, path, "local edit")
        try f.put(f.checkout, "preexisting", "local")
        try f.put(f.remote, "preexisting", "remote")
        try f.remove(f.remote, "empty")
        try f.session { engine in
            let plan = try engine.preview()
            for name in [path, "preexisting", "empty"] {
                try require(plan.rows.first { $0.path == name }?.action == .conflict)
            }
            let result = try engine.apply(plan, choices: [])
            try require(result.uploaded == 0 && result.kept == 3 && engine.files.payload.written == 0)
            try require(try f.read(f.remote, path) == Data("server edit".utf8) && !f.exists(f.remote, "empty"))
            try f.put(f.remote, path, "changed after preview")
            try rejects("stale conflict consent") { _ = try engine.apply(plan, choices: [path]) }
            try require(try f.read(f.remote, path) == Data("changed after preview".utf8))
            let applied = try engine.apply(engine.preview(), choices: [path, "preexisting", "empty"])
            try require(applied.uploaded == 3 && applied.deleted == 0)
        }
        let old = "src/4.txt", new = "moved.txt"
        try f.fm.moveItem(at: f.checkout.appendingPathComponent(old), to: f.checkout.appendingPathComponent(new))
        try f.remove(f.checkout, "src/5.txt")
        try f.put(f.remote, "src/5.txt", "changed remotely before local removal")
        try f.session { engine in
            let plan = try engine.preview()
            try require(plan.rows.first { $0.path == old }?.renamedTo == new)
            try require(plan.rows.first { $0.path == "src/5.txt" }?.action == .conflict)
            let result = try engine.apply(plan, choices: [])
            try require(result.uploaded == 1 && result.deleted == 0 && f.exists(f.remote, old))
            let deletion = try engine.preview()
            try f.put(f.checkout, old, "locally restored")
            try rejects("stale local deletion") { _ = try engine.apply(deletion, choices: [old]) }
            try f.remove(f.checkout, old)
            let removed = try engine.apply(engine.preview(), choices: [old])
            try require(removed.deleted == 1 && removed.uploaded == 0 && !f.exists(f.remote, old))
            try require(f.exists(f.remote, "src/5.txt") && f.exists(f.remote, "server-only"))
        }
        print("PASS both-side edits, first-sync collision, remote deletion, fresh consent, rename and individually reviewed deletion")
    }

    static func interruptions(_ f: Fixture) throws {
        let a = "a-checkpoint", b = "b-interrupt"
        try f.put(f.checkout, a, "original a")
        try f.put(f.checkout, b, "original b")
        _ = try f.session { try $0.apply($0.preview(), choices: []) }
        try f.put(f.checkout, a, "first done")
        try f.put(f.checkout, b, Data(repeating: 73, count: 160_000))
        let plan = try f.session { try $0.preview() }
        var cancelled = false
        try f.session(report: { message, client in
            if !cancelled && message.contains(b + " · ") {
                cancelled = true
                ws_cancel(client)
            }
        }) { engine in
            try rejects("drop during stage write") { _ = try engine.apply(plan, choices: []) }
        }
        try require(cancelled && (try f.read(f.remote, a)) == Data("first done".utf8))
        try require(try f.read(f.remote, b) == Data("original b".utf8))
        try f.session { engine in
            let interrupted = try engine.preview()
            try require(interrupted.pending?.path == b)
            try engine.recover(interrupted)
            let retry = try engine.preview()
            try require(retry.rows.first { $0.path == a }?.action == .unchanged)
            let result = try engine.apply(retry, choices: [])
            try require(result.uploaded == 1 && result.bytes == 160_000)
        }

        try f.put(f.checkout, b, "next saved version")
        var cut = false
        try f.session(report: { message, client in
            if message == "Publishing · " + b { cut = true; ws_cancel(client) }
        }) { engine in
            try rejects("drop after capture") { _ = try engine.apply(engine.preview(), choices: []) }
        }
        try require(cut && !f.exists(f.remote, b))
        try f.session { engine in
            let pending = try engine.preview()
            try require(pending.pending?.path == b)
            try engine.recover(pending)
            try require(try f.read(f.remote, b) == Data(repeating: 73, count: 160_000))
        }
        // Real competing writer after the approved version has been captured.
        var created = false
        try f.session(report: { message, _ in
            if message == "Publishing · " + b {
                do { try f.put(f.remote, b, "independent writer"); created = true } catch { }
            }
        }) { engine in
            try rejects("competing publish") { _ = try engine.apply(engine.preview(), choices: []) }
        }
        try require(created && (try f.read(f.remote, b)) == Data("independent writer".utf8))
        try f.session { engine in
            let pending = try engine.preview()
            guard let tx = pending.pending else { throw SyncFailure("Missing recovery journal") }
            try rejects("cannot discard either version") { try engine.recover(pending) }
            try require(try f.read(f.remote, tx.previous) == Data(repeating: 73, count: 160_000))
            try f.fm.moveItem(at: f.remote.appendingPathComponent(tx.previous), to: f.remote.appendingPathComponent("owner-retained"))
            try engine.recover(pending)
            try require(try engine.preview().rows.first { $0.path == b }?.action == .conflict)
        }
        print("PASS socket cancellation mid-file, checkpointed retry, capture-gap restoration, concurrent writer preserves both versions")
    }

    static func verification(_ f: Fixture) throws {
        let path = "verify-content"
        try f.put(f.checkout, path, "before")
        _ = try f.session { try $0.apply($0.preview(), choices: []) }
        try f.put(f.checkout, path, "after")
        var corrupted = false
        try f.session(report: { message, _ in
            if message == "Verifying upload · " + path {
                do {
                    let names = try f.fm.contentsOfDirectory(atPath: f.remote.path)
                    guard let stage = names.first(where: { $0.hasPrefix(".kipd0-sync-") && $0.hasSuffix(".part") }) else { return }
                    try f.put(f.remote, stage, "wrong bytes")
                    corrupted = true
                } catch { }
            }
        }) { engine in
            try rejects("corrupt stage") { _ = try engine.apply(engine.preview(), choices: []) }
            try require(try engine.preview().pending == nil)
        }
        try require(corrupted && (try f.read(f.remote, path)) == Data("before".utf8))
        var changed = false
        try f.session(report: { message, _ in
            if message == "Verifying upload · " + path {
                do { try f.put(f.remote, path, "late remote edit"); changed = true } catch { }
            }
        }) { engine in
            try rejects("remote edited while staging") { _ = try engine.apply(engine.preview(), choices: []) }
            try require(try engine.preview().rows.first { $0.path == path }?.action == .conflict)
        }
        try require(changed && (try f.read(f.remote, path)) == Data("late remote edit".utf8))
        print("PASS corrupt stage rejected and late remote edit restored intact")
    }

    static func slow(_ f: Fixture) throws {
        let local = f.root.appendingPathComponent("slow-local")
        let bytes = Data((0..<(192 * 1024)).map { UInt8(truncatingIfNeeded: $0) })
        try f.put(local, "paced.bin", bytes)
        var updates = 0
        let started = ProcessInfo.processInfo.systemUptime
        try f.session(folder: "paced", local: local, paced: true, report: { message, _ in
            if message.contains("paced.bin · ") { updates += 1 }
        }) { engine in
            let result = try engine.apply(engine.preview(), choices: [])
            try require(result.uploaded == 1 && result.bytes == bytes.count && updates > 1)
        }
        try require(try f.read(f.parent, "paced/paced.bin") == bytes)
        let seconds = ProcessInfo.processInfo.systemUptime - started
        try require(seconds >= 1)
        print("PASS 192 KiB over a 96 KiB/s upload link with transfer progress and verified bytes")
    }

    static func boundaries(_ f: Fixture) throws {
        for name in ["../escape", "/tmp/x", ".git", "COM1", "NUL.txt", "x\\y", "bad:stream", "name."] {
            try rejects("unsafe root " + name) { try f.session(folder: name) { _ in } }
        }
        try f.fm.createSymbolicLink(at: f.parent.appendingPathComponent("alias"), withDestinationURL: f.root)
        try rejects("symlink sync root") { try f.session(folder: "alias") { _ = try $0.preview() } }
        try f.put(f.checkout, "alias/file", "regular")
        try f.fm.createSymbolicLink(at: f.remote.appendingPathComponent("alias"), withDestinationURL: f.root)
        try f.session { engine in
            let plan = try engine.preview()
            try require(plan.rows.first { $0.path == "alias" }?.action == .excluded)
            try require(!plan.rows.contains { $0.path == "alias/file" })
            for bad in ["../host", "src//0.txt", "alias/host", "/src", "src/../host"] {
                try rejects("remote traversal") { _ = try engine.files.kind(bad) }
            }
            try rejects("local symlink ancestor") { _ = try engine.files.localBytes("outside/identity") }
            try rejects("local traversal") { _ = try engine.files.localBytes("../identity") }
        }
        try f.put(f.checkout, "Case.txt", "x")
        try f.put(f.remote, "case.txt", "y")
        try rejects("case collision across sides") { _ = try f.session { try $0.preview() } }
        try f.remove(f.checkout, "Case.txt")
        try f.remove(f.remote, "case.txt")
        try f.put(f.checkout, "CON.txt", "reserved")
        try rejects("reserved nested component") { _ = try f.session { try $0.preview() } }
        try f.remove(f.checkout, "CON.txt")
        try f.put(f.checkout, "large", Data(repeating: 1, count: Int(WS_MAX_FILE) + 1))
        try rejects("file size cap") { _ = try f.session { try $0.preview() } }
        try f.remove(f.checkout, "large")
        try require(!f.exists(f.root, "file"))
        print("PASS traversal, symlink root/ancestors, case collisions, reserved names and bounded reads")
    }
}
