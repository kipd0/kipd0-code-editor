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
        try connected(paced: paced) { client in
            let files = try SyncFiles(root: local ?? checkout, client: client, profileRoot: parent.path,
                                      folder: folder, checkCancellation: {})
            let store = try SyncStore(directory: metadata, workspace: ["project", files.localID],
                                      endpoint: [profile, user, files.hostKey, files.destination])
            return try work(SyncEngine(files: files, store: store, policy: override ?? policy, report: { report($0, client) }))
        }
    }

    func connected<T>(paced: Bool = false, _ work: (OpaquePointer) throws -> T) throws -> T {
        guard let client = ws_new() else { throw SyncFailure("SSH allocation failed") }
        defer { ws_free(client) }
        var fingerprint = [UInt8](repeating: 0, count: 32)
        try require(ws_connect(client, "127.0.0.1", paced ? slowPort : port, &fingerprint) == nil && fingerprint == pin)
        try require(ws_auth(client, fingerprint, user, key, 1) == nil)
        return try work(client)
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
        try persistent(f)
        try manifests(f)
        try conflicts(f)
        try interruptions(f)
        try verification(f)
        try resetHistory(f)
        try boundaries(f)
        try buildGate(f)
        try rustProfile(f)
        try slow(f)
        print("PASS production synchronization over verified OpenSSH/SFTP")
    }

    static func persistent(_ f: Fixture) throws {
        let local = f.root.appendingPathComponent("helper-local")
        let full = try SyncPolicy(verifyUnchanged: true)
        let key = UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let source = Data(repeating: 65, count: 30000)
        try f.put(local, "src/input", source)
        var settings = BuildSettings()
        settings.directory = "src"
        settings.build = "sleep 1; cp input output; printf ready; exit 19"
        settings.artifacts = "src/output"
        var client: OpaquePointer?
        let record = try f.session(folder: "persistent", policy: full, local: local, report: { _, c in client = c }) { engine in
            let review = try engine.preview()
            guard let client else { throw SyncFailure("Missing SSH client") }
            let helper = PersistentJobClient(client: client)
            _ = try helper.detect()
            engine.files.helper = helper
            let record = try settings.execute(.build, profileName: "Persistent", plan: review, choices: [],
                                              engine: engine, client: client, windows: false, output: BuildOutput(), historyKey: key) {}
            try require(engine.files.payload.read == 0)
            return record
        }
        try f.put(f.parent, "persistent/src/input", "changed after submission")
        try f.session(folder: "persistent", policy: full, local: local, report: { _, c in client = c }) { engine in
            _ = try engine.preview()
            guard let client else { throw SyncFailure("Missing SSH client") }
            let helper = PersistentJobClient(client: client)
            var reply = try helper.call(["op": "read", "id": record.jobID, "offset": 0])
            for _ in 0..<50 where reply.state == "running" {
                Thread.sleep(forTimeInterval: 0.1)
                reply = try helper.call(["op": "read", "id": record.jobID, "offset": 0])
            }
            try require(reply.exit == 19 && reply.bytes == Data("ready".utf8).base64EncodedString())
            let (progress, log) = try helper.readLog(record, restart: false, check: {})
            try require(progress.duration != nil && progress.logOffset == 5 && log == Data("ready".utf8))
            let (_, end) = try helper.readLog(progress, restart: false, check: {})
            let (_, replay) = try helper.readLog(progress, restart: true, check: {})
            try require(end.isEmpty && replay == log)
            try require(try helper.artifact(record, path: "src/output") == source)
            try rejects("undeclared helper artifact") { _ = try helper.artifact(record, path: "src/input") }
        }
        print("PASS Swift helper detection, verified snapshot, zero SFTP hash payload, reconnect and chunked artifact")
    }

    static func buildGate(_ f: Fixture) throws {
        let source = f.root.appendingPathComponent("build-local")
        try f.put(source, "Main.java", "class Main { public static void main(String[] args) { System.exit(17); } }")
        let policy = try SyncPolicy(verifyUnchanged: true)
        let remote = f.parent.appendingPathComponent("build's gate")
        try f.put(remote, "target/cache", "retain")
        var client: OpaquePointer?
        try f.session(folder: remote.lastPathComponent, policy: policy, local: source, report: { _, c in client = c }) { engine in
            let reviewed = try engine.preview()
            try engine.withBuildSnapshot(reviewed, choices: []) { digest in
                try require(digest.count == 64)
                guard let client else { throw SyncFailure("Missing SSH session") }
                let profile = BuildProfile(directory: "", command: "test -n \"$BUILD_HOME\" && java -m jdk.compiler/com.sun.tools.javac.Main -d target Main.java && java -cp target Main",
                                           environment: "BUILD_HOME=HOME")
                let output = BuildOutput()
                let command = try profile.invocation(root: remote.path, windows: false)
                try require(try output.execute(client: client, command: command, terminal: true) == 17)
                let data = NSMutableData()
                let error = ws_files(client, f.parent.path, remote.lastPathComponent + "/target/Main.class", Int32(WS_GET),
                                     nil, 0, nil, { context, bytes, count, _ in
                    Unmanaged<NSMutableData>.fromOpaque(context!).takeUnretainedValue().append(bytes!, length: count)
                }, Unmanaged.passUnretained(data).toOpaque())
                try require(error == nil)
                try require(try data as Data == f.read(remote, "target/Main.class"))
                // Observe output while exec is still blocked, then interrupt its foreground job.
                let interrupted = BuildOutput()
                let observer = DispatchGroup()
                observer.enter()
                DispatchQueue.global().async {
                    defer { observer.leave() }
                    var observed = ""
                    for _ in 0..<150 {
                        if let tail = interrupted.display() { observed = tail }
                        if observed.contains("READY") { interrupted.interrupt(); return }
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                }
                let started = ProcessInfo.processInfo.systemUptime
                let interruptCode = try interrupted.execute(client: client, command: "trap 'exit 42' INT; echo READY; sleep 8; exit 99", terminal: true)
                observer.wait()
                try require(interruptCode == 42 && ProcessInfo.processInfo.systemUptime - started < 6, "foreground interrupt")

            }
            try f.put(source, "Main.java", "class Main {\n broken syntax here\n}")
            let invalid = try engine.preview()
            try engine.withBuildSnapshot(invalid, choices: []) { _ in
                guard let client else { throw SyncFailure("Missing SSH session") }
                let output = BuildOutput()
                let profile = BuildProfile(directory: "", command: "java -m jdk.compiler/com.sun.tools.javac.Main Main.java", environment: "")
                let command = try profile.invocation(root: remote.path, windows: false)
                try require(try output.execute(client: client, command: command, terminal: true) != 0)
                let hits = BuildLocation.parse(output.display() ?? "", root: remote.path, directory: "", parser: "Java")
                try require(hits.contains(BuildLocation(path: "Main.java", line: 2)))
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
            try f.remove(remote, "Main.java")
            try f.fm.createSymbolicLink(at: remote.appendingPathComponent("Main.java"), withDestinationURL: f.root)
            let masked = try engine.preview()
            try rejects("symlink masks saved source") {
                try engine.withBuildSnapshot(masked, choices: []) { _ in ran = true }
            }
            try require(!ran)
            try require(try f.read(remote, "target/cache") == Data("retain".utf8))
        }
        let rust = BuildLocation.parse("  \u{1B}[34m-->\u{1B}[0m src/main.rs:7:3", root: remote.path, directory: "crate", parser: "Rust")
        try require(rust == [BuildLocation(path: "crate/src/main.rs", line: 7)])
        try require(BuildLocation.parse("--> ../escape.rs:1:1", root: remote.path, directory: "", parser: "Rust").isEmpty)
        try rejects("unsafe working directory") {
            _ = try BuildProfile(directory: "../escape", command: "exit", environment: "").invocation(root: remote.path, windows: false)
        }
        try rejects("invalid environment reference") {
            _ = try BuildProfile(directory: "", command: "exit", environment: "KEY=BAD;exit").invocation(root: remote.path, windows: false)
        }
        let windows = BuildProfile(directory: "sub folder", command: "exit 23", environment: "ALIAS=VALUE")
        let script = try windows.invocation(root: "/C:/work/tree’s", windows: true)
        let encoded = script.components(separatedBy: " ").last ?? ""
        let decoded = Data(base64Encoded: encoded).flatMap { String(data: $0, encoding: .utf16LittleEndian) }
        let literal = Data("C:/work/tree’s/sub folder".utf8).base64EncodedString()
        try require(decoded?.contains(literal) == true && decoded?.contains("exit 23") == true)
        let windowsLocation = BuildLocation.parse("C:\\work\\tree\\Main.java:2: error", root: "/C:/work/tree", directory: "", parser: "Java")
        try require(windowsLocation == [BuildLocation(path: "Main.java", line: 2)])
        let diagnostic = BuildLocation(path: "Main.java", line: 2)
        try require(try diagnostic.selection(in: "🌱\r\nnext").location == 4)
        try require(try diagnostic.selection(in: "line\n").location == 5)
        try rejects("stale diagnostic after removal of newline") { _ = try diagnostic.selection(in: "line") }
        print("PASS streamed javac diagnostic, safe local Rust/Java line mapping and SFTP class file retrieval")
        print("PASS verified remote compile, exit status, cache retention and failed-sync build gate")
    }

    static func rustProfile(_ f: Fixture) throws {
        guard let compiler = ProcessInfo.processInfo.environment["BUILD_TEST_RUSTC"], compiler.hasPrefix("/") else {
            throw SyncFailure("Set BUILD_TEST_RUSTC to the loopback server's rustc executable.")
        }
        let source = f.root.appendingPathComponent("rust-local")
        let remote = f.parent.appendingPathComponent("rust-project")
        try f.put(source, "crate/lib.rs", "pub fn answer() -> u32 { 42 }")
        try f.put(remote, "crate/target/sentinel", "keep")
        let key = "test.rust-history." + UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: key) }
        var settings = BuildSettings()
        settings.directory = "crate"
        let rustc = "'" + compiler.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        settings.build = rustc + " --crate-type lib --emit metadata -o target/lib.rmeta lib.rs"
        settings.test = "test -s target/lib.rmeta"
        settings.run = "echo foreground; exit 23"
        let full = try SyncPolicy(verifyUnchanged: true)
        var client: OpaquePointer?
        try f.session(folder: "rust-project", policy: full, local: source, report: { _, c in client = c }) { engine in
            for (action, code) in [(BuildAction.build, 0), (.test, 0), (.run, 23)] {
                let plan = try engine.preview()
                guard let client else { throw SyncFailure("Missing session") }
                let output = BuildOutput()
                let record = try settings.execute(action, profileName: "Rust", plan: plan, choices: [], engine: engine,
                                                  client: client, windows: false, output: output, historyKey: key) {}
                try require(record.result == "Exit " + String(code), output.display() ?? record.result)
            }
            let records = try JSONDecoder().decode([BuildRecord].self, from: UserDefaults.standard.data(forKey: key)!)
            try require(records.count == 3 && Set(records.map(\.snapshot)).count == 1)
            try require(records.allSatisfy { $0.duration != nil && $0.profile == "Rust" })
            try f.put(source, "crate/lib.rs", "pub fn answer() -> u32 { missing }")
            let plan = try engine.preview()
            guard let client else { throw SyncFailure("Missing session") }
            let output = BuildOutput()
            let error = try settings.execute(.build, profileName: "Rust", plan: plan, choices: [], engine: engine,
                                             client: client, windows: false, output: output, historyKey: key) {}
            let log = output.display() ?? ""
            try require(error.result == "Exit 1" && error.snapshot != records[0].snapshot, log)
            try require(BuildLocation.parse(log, root: remote.path, directory: "crate", parser: "Rust")
                .contains(BuildLocation(path: "crate/lib.rs", line: 1)), log)
        }
        try f.put(source, "crate/lib.rs", "pub fn answer() -> u32 { 43 }")
        var started = false, cut = false
        let before = UserDefaults.standard.data(forKey: key)
        try f.session(folder: "rust-project", policy: full, local: source, report: { message, c in
            client = c
            if message == "Verifying upload · crate/lib.rs" { cut = true; ws_cancel(c) }
        }) { engine in
            let plan = try engine.preview()
            try rejects("start after failed transfer") {
                _ = try settings.execute(.build, profileName: "Rust", plan: plan, choices: [], engine: engine,
                                         client: client!, windows: false, output: BuildOutput(), historyKey: key) { started = true }
            }
        }
        try f.session(folder: "rust-project", policy: full, local: source) { engine in
            let pending = try engine.preview()
            try require(pending.pending != nil)
            try rejects("build while recovery unresolved") {
                try engine.withBuildSnapshot(pending, choices: []) { _ in started = true }
            }
            try engine.recover(pending)
        }
        try require(cut && !started && before == UserDefaults.standard.data(forKey: key))
        try require(try f.read(remote, "crate/target/sentinel") == Data("keep".utf8))
        print("PASS real Rust build/test/run profile, source snapshots, compiler error mapping and durable history")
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
            try rejects("reset while interrupted") { try engine.resetHistory() }
            try require(try engine.preview().pending == interrupted.pending)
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

    static func resetHistory(_ f: Fixture) throws {
        let local = f.root.appendingPathComponent("reset-local")
        let remote = f.parent.appendingPathComponent("reset-project")
        try f.put(local, "cargo.toml", "manifest")
        try f.put(local, "unchanged.txt", "same")
        try f.put(local, "edited.txt", "local")
        try f.put(remote, "server-only", "keep")
        for profile in ["reset-profile", "other-profile"] {
            try f.session(folder: "reset-project", profile: profile, local: local) { engine in
                _ = try engine.apply(engine.preview(), choices: [])
                try require(try engine.store.load().baseline.count == 3)
            }
        }
        // A stale case-only name in the baseline blocks preview even after
        // the old remote name is removed. Reset must work without a preview.
        try f.fm.moveItem(at: local.appendingPathComponent("cargo.toml"), to: local.appendingPathComponent("Cargo.toml"))
        try f.remove(remote, "cargo.toml")
        try f.put(remote, "edited.txt", "remote edit")
        try f.session(folder: "reset-project", profile: "reset-profile", local: local) { engine in
            try rejects("stale case-only baseline") { _ = try engine.preview() }
            try engine.resetHistory()
            try require(try engine.store.load().baseline.isEmpty)
            try require(engine.files.payload == (0, 0), "reset transferred file payload")
        }
        try f.session(folder: "reset-project", profile: "other-profile", local: local) { engine in
            try require(try engine.store.load().baseline["cargo.toml"] != nil)
        }
        try f.session(folder: "reset-project", profile: "reset-profile", local: local) { engine in
            let plan = try engine.preview()
            try require(plan.rows.first { $0.path == "Cargo.toml" }?.action == .upload)
            try require(plan.rows.first { $0.path == "unchanged.txt" }?.action == .identical)
            try require(plan.rows.first { $0.path == "edited.txt" }?.action == .conflict)
            try require(plan.rows.first { $0.path == "server-only" }?.action == .remoteOnly)
            try require(plan.rows.allSatisfy { $0.baseline == nil })
            try require(try f.read(local, "Cargo.toml") == Data("manifest".utf8))
            try require(try f.read(remote, "edited.txt") == Data("remote edit".utf8))
            try require(try f.read(remote, "server-only") == Data("keep".utf8))
            try require(!f.exists(remote, "Cargo.toml"))
            try f.put(remote, "cargo.toml", "real collision")
            try engine.resetHistory()
            try rejects("real collision after reset") { _ = try engine.preview() }
        }
        print("PASS scoped history reset, stale case-only baseline, first-sync conflict protection and genuine collision rejection")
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
        try f.connected { client in
            let homeDepth = f.fm.homeDirectoryForCurrentUser.pathComponents.count
            let relative = String(repeating: "../", count: homeDepth) + f.parent.path.dropFirst()
            let resolved = try SyncFiles.resolveExistingWorkspace(client: client, profileRoot: relative, folder: "project")
            try require(resolved.path == f.remote.resolvingSymlinksInPath().path)
            try require(resolved.hostKey == f.pin.map { String(format: "%02x", $0) }.joined())
            try rejects("resolve symlink workspace") {
                _ = try SyncFiles.resolveExistingWorkspace(client: client, profileRoot: relative, folder: "alias")
            }
            try rejects("resolve missing workspace") {
                _ = try SyncFiles.resolveExistingWorkspace(client: client, profileRoot: relative, folder: "never-created")
            }
            try require(!f.exists(f.parent, "never-created"))
        }
        print("PASS read-only relative workspace resolution, pin binding and symlink/missing-directory refusal")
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
