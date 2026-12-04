import Foundation

private func checkedSSH(_ error: UnsafePointer<CChar>?) throws {
    if let error { throw GitFailure(String(cString: error)) }
}

// Each operation has an independent session, a serial worker and an interruptible socket.
final class SSHJob: @unchecked Sendable {
    private let lock = NSLock()
    private var active: OpaquePointer?
    private var stopped = false

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
        if let active { ws_cancel(active) }
    }

    func checkCancellation() throws {
        lock.lock()
        defer { lock.unlock() }
        if stopped { throw CancellationError() }
    }

    private func perform<T>(_ server: Server, secret: String, expectedPin: Data?, _ work: (OpaquePointer) throws -> T) throws -> T {
        guard let client = ws_new() else { throw GitFailure("Could not initialize SSH.") }
        defer {
            lock.lock()
            active = nil
            lock.unlock()
            ws_free(client)
        }
        lock.lock()
        let abort = stopped
        active = client
        lock.unlock()
        if abort { throw CancellationError() }
        var hash = [UInt8](repeating: 0, count: 32)
        try checkedSSH(ws_connect(client, server.host, Int32(server.port), &hash))
        let pin = try server.trust.read()
        if let expectedPin, pin != expectedPin {
            throw GitFailure("The trusted host key changed. Review the server and start analysis again.")
        }
        guard pin == Data(hash) else { throw HostChallenge(server: server, old: pin, new: Data(hash)) }
        let login = try secret.isEmpty ? server.credential.read().flatMap { String(data: $0, encoding: .utf8) } ?? "" : secret
        guard !login.isEmpty, !login.contains("\0") else { throw GitFailure("Enter a password or import an unencrypted private key.") }
        try checkedSSH(ws_auth(client, hash, server.user, login, server.keyAuth ? 1 : 0))
        return try work(client)
    }

    func run<T>(_ server: Server, secret: String, expectedPin: Data? = nil, _ work: @escaping (OpaquePointer) throws -> T) async throws -> T {
        try server.validate()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try self.perform(server, secret: secret, expectedPin: expectedPin, work) })
                }
            }
        } onCancel: { self.cancel() }
    }
}

struct RemoteEntry: Identifiable {
    let name: String
    let directory: Bool
    var id: String { name }
}
final class SSHBuffers {
    var entries: [RemoteEntry] = []
    var bytes = Data()
    var diagnostic = Data()
    var truncated = false
    let limit: Int
    var standardOutput: ((Data) -> Void)?
    var terminalOutput: ((Data) -> Void)?
    var terminalOutputReady: (() -> Bool)?
    var wakeFD: Int32 = -1
    var terminalInput: ((UnsafeMutablePointer<UInt8>, Int, inout Int32, inout Int32) -> Int)?
    init(limit: Int = Int(WS_MAX_FILE)) { self.limit = limit }

    private var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
    private static func object(_ context: UnsafeMutableRawPointer?) -> SSHBuffers {
        Unmanaged<SSHBuffers>.fromOpaque(context!).takeUnretainedValue()
    }
    private static let output: WSOutput = { ctx, buffer, count, stream in
        guard let buffer else { return }
        let target = object(ctx)
        if stream == 0, let sink = target.standardOutput {
            sink(Data(bytes: buffer, count: count))
            return
        }
        if let terminal = target.terminalOutput { terminal(Data(bytes: buffer, count: count)); return }
        let keep = min(count, max(0, target.limit - target.bytes.count - target.diagnostic.count))
        if keep < count { target.truncated = true }
        if stream == 1 { target.diagnostic.append(buffer, count: keep) }
        else { target.bytes.append(buffer, count: keep) }
    }
    private static let input: WSInput = { ctx, buffer, capacity, cols, rows in
        guard let buffer, let cols, let rows, let read = object(ctx).terminalInput else { return 0 }
        return read(buffer, capacity, &cols.pointee, &rows.pointee)
    }
    private static let outputReady: WSReadReady = { ctx in
        object(ctx).terminalOutputReady?() == false ? 0 : 1
    }
    private static let entry: WSEntry = { ctx, name, directory in
        if let name, let text = String(validatingUTF8: name) {
            object(ctx).entries.append(RemoteEntry(name: text, directory: directory != 0))
        }
        return 0
    }
    func files(_ c: OpaquePointer, server: Server, path: [String], op: Int32, upload: Data = Data()) throws {
        try upload.withUnsafeBytes { raw in
            try checkedSSH(ws_files(c, server.root, path.joined(separator: "/"), op,
                                    raw.bindMemory(to: UInt8.self).baseAddress, raw.count, Self.entry, Self.output, context))
        }
    }
    func stdio(_ c: OpaquePointer, command: String) throws -> Int32 {
        var code: Int32 = -1
        try checkedSSH(ws_command(c, command, Int32(WS_STDIO), &code, Self.output, Self.input, context))
        return code
    }
    func command(_ c: OpaquePointer, text: String, pty: Bool = false) throws -> Int32 {
        var code: Int32 = -1
        let outputReady = terminalOutputReady == nil ? nil : Self.outputReady
        try checkedSSH(ws_command_flow(c, text, pty ? 1 : 0, &code, Self.output, Self.input, context, wakeFD, outputReady))
        return code
    }
}
