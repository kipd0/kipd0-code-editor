import Foundation

struct HelperReply: Decodable {
    let error, state, hash, os, arch, bytes: String?
    let features, tools, hashes: [String]?
    let locations: [BuildLocation]?
    let processors, maxJobs: Int?
    let size, next, exit: Int?
    let seconds: Double?
    let truncated: Bool?
    let `protocol`: Int?
}

struct PersistentJobClient {
    let client: OpaquePointer

    func call(_ fields: [String: Any]) throws -> HelperReply {
        let payload = try JSONSerialization.data(withJSONObject: fields)
        guard payload.count <= 1048576 else { throw SyncFailure("Helper request exceeds 1 MiB.") }
        var length = UInt32(payload.count).bigEndian
        var frame = Data([1])
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(payload)
        var buffer = [UInt8](repeating: 0, count: 65536)
        var received = 0
        let error = frame.withUnsafeBytes {
            ws_helper(client, $0.bindMemory(to: UInt8.self).baseAddress, frame.count, &buffer, 65536, &received)
        }
        if let error { throw SyncFailure(String(cString: error)) }
        guard received >= 5, buffer[0] == 1,
              buffer[1..<5].reduce(0, { $0 * 256 + Int($1) }) == received - 5 else {
            throw SyncFailure("Invalid helper response frame.")
        }
        let reply = try JSONDecoder().decode(HelperReply.self, from: Data(buffer[5..<received]))
        if let error = reply.error { throw SyncFailure("Helper: " + String(error.prefix(256))) }
        return reply
    }

    func detect() throws -> String {
        let hello = try call(["op": "hello"])
        let required = ["snapshot_jobs", "offset_logs", "artifact_chunks", "sha256", "batch_sha256"]
        guard hello.protocol == 1, let features = hello.features,
              required.allSatisfy(features.contains), let os = hello.os, let arch = hello.arch else {
            throw SyncFailure("Server lacks required helper capabilities.")
        }
        let tools = hello.tools?.joined(separator: ", ") ?? ""
        return "Helper v1 · " + os + " · " + arch + "\nCPUs: " + String(hello.processors ?? 0)
            + " · Job slots: " + String(hello.maxJobs ?? 0) + "\nOn PATH: " + tools
    }

    func digest(root: String, path: String) throws -> String {
        let reply = try call(["op": "hash", "root": root, "path": path])
        guard let hash = reply.hash, Self.validHash(hash) else { throw SyncFailure("Invalid helper SHA-256 response.") }
        return hash
    }

    private static func validHash(_ hash: String) -> Bool {
        hash.utf8.count == 64 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func digests(root: String, paths: [String], check: () throws -> Void) throws -> [String: String] {
        var result = [String: String]()
        for start in stride(from: 0, to: paths.count, by: 16) {
            try check()
            let group = Array(paths[start..<min(start + 16, paths.count)])
            let reply = try call(["op": "hashes", "root": root, "paths": group])
            guard let hashes = reply.hashes, hashes.count == group.count, hashes.allSatisfy(Self.validHash) else {
                throw SyncFailure("Invalid batch hash response.")
            }
            for (path, hash) in zip(group, hashes) { result[path] = hash }
        }
        return result
    }

    func readLog(_ previous: BuildRecord, restart: Bool, check: () throws -> Void) throws -> (BuildRecord, Data) {
        var record = previous
        var offset = restart ? 0 : record.logOffset ?? 0
        var tail = Data()
        // Bound each interaction, including a fast producer on a slow link.
        for _ in 0..<8 {
            try check()
            let page = try call(["op": "read", "id": record.jobID, "offset": offset])
            guard let bytes = page.bytes.flatMap({ Data(base64Encoded: $0) }),
                  bytes.count <= 24576, let size = page.size, size <= 8 * 1024 * 1024,
                  page.next == offset + bytes.count, size >= offset + bytes.count,
                  let state = page.state, ["running", "finished", "cancelled", "unknown"].contains(state)
            else { throw SyncFailure("Invalid job log response.") }
            tail.append(bytes)
            offset += bytes.count
            record.jobLocations = page.locations?.filter { SyncPolicy.validPath($0.path) && $0.line > 0 }
            record.duration = page.seconds
            record.result = page.exit.map { state + " · exit " + String($0) } ?? state
            if page.truncated == true { record.result += " · log capped at 8 MiB" }
            if offset == size || bytes.isEmpty { break }
        }
        record.logOffset = offset
        return (record, tail)
    }

    func artifact(_ record: BuildRecord, path: String) throws -> Data {
        var result = Data()
        var hash: String?
        var expectedSize: Int?
        repeat {
            let page = try call(["op": "artifact", "id": record.jobID, "path": path, "offset": result.count])
            guard let bytes = page.bytes.flatMap({ Data(base64Encoded: $0) }),
                  let size = page.size, (0...Int(WS_MAX_FILE)).contains(size),
                  bytes.count <= 24576, result.count + bytes.count <= size,
                  expectedSize == nil || size == expectedSize else {
                throw SyncFailure("Invalid or changed artifact.")
            }
            if result.isEmpty {
                guard let initial = page.hash, Self.validHash(initial) else { throw SyncFailure("Missing artifact digest.") }
                hash = initial
                expectedSize = size
            }
            result.append(bytes)
            if result.count == size {
                guard syncDigest(result) == hash else { throw SyncFailure("Artifact verification failed.") }
                return result
            }
            guard !bytes.isEmpty else { throw SyncFailure("Incomplete artifact.") }
        } while true
    }
}
