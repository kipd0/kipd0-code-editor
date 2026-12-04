import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct SyncFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private func checkIO(_ error: UnsafePointer<CChar>?, _ path: String) throws {
    if let error { throw SyncFailure("\(path.isEmpty ? "Workspace" : path): \(String(cString: error))") }
}

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

func syncDigest(_ data: Data) -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    data.withUnsafeBytes { raw in
        ws_sha256(raw.bindMemory(to: UInt8.self).baseAddress, raw.count, &bytes)
    }
    return hex(bytes)
}

enum SyncKind: Int32 { case absent = 0, file, directory, special }

private final class DirectoryEntries {
    var items: [(String, SyncKind)] = []
    static let receive: WSSyncEntry = { context, name, kind in
        guard let name, let name = String(validatingUTF8: name), let kind = SyncKind(rawValue: kind) else { return 1 }
        Unmanaged<DirectoryEntries>.fromOpaque(context!).takeUnretainedValue().items.append((name, kind))
        return 0
    }
}

private final class UploadProgress {
    let update: (Int) -> Void
    init(_ update: @escaping (Int) -> Void) { self.update = update }
    static let receive: WSSyncProgress = { context, count in
        Unmanaged<UploadProgress>.fromOpaque(context!).takeUnretainedValue().update(count)
    }
}

// One instance belongs to one SSHJob worker. It reuses the authenticated SFTP
// subsystem across the entire manifest and opens one local file at a time.
final class SyncFiles {
    private let root: URL
    private let fd: Int32
    private let remote: OpaquePointer
    let localID: String
    let destination: String
    let hostKey: String
    let checkCancellation: () throws -> Void

    init(root: URL, client: OpaquePointer, profileRoot: String, folder: String,
         checkCancellation: @escaping () throws -> Void) throws {
        self.root = root
        self.checkCancellation = checkCancellation
        fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        guard fd >= 0 else { throw SyncFailure("Local project directory unavailable.") }
        guard fstat(fd, &info) == 0 else { close(fd); throw SyncFailure("Could not identify the local project.") }
        localID = "\(info.st_dev)/\(info.st_ino)"
        do {
            let resolved = try Self.openWorkspace(client: client, profileRoot: profileRoot, folder: folder)
            remote = resolved.session
            destination = resolved.path
            hostKey = resolved.hostKey
        } catch {
            close(fd)
            throw error
        }
    }

    private static func openWorkspace(client: OpaquePointer, profileRoot: String, folder: String)
        throws -> (session: OpaquePointer, path: String, hostKey: String) {
        guard SyncPolicy.validName(folder), !folder.hasPrefix("."), !profileRoot.contains("\0") else {
            throw SyncFailure("Choose a single, visible remote workspace folder name.")
        }
        var session: OpaquePointer?
        var path = [CChar](repeating: 0, count: Int(WS_PATH_CAP))
        var pin = [UInt8](repeating: 0, count: 32)
        try checkIO(ws_sync_open(client, profileRoot, folder, &session, &path, &pin), folder)
        guard let session, let label = String(validatingUTF8: path) else {
            if let session { ws_sync_close(session) }
            throw SyncFailure("Remote workspace path is unavailable or is not UTF-8.")
        }
        return (session, label, hex(pin))
    }

    static func resolveExistingWorkspace(client: OpaquePointer, profileRoot: String, folder: String)
        throws -> (path: String, hostKey: String) {
        let resolved = try openWorkspace(client: client, profileRoot: profileRoot, folder: folder)
        defer { ws_sync_close(resolved.session) }
        var kind: Int32 = 0
        try checkIO(ws_sync_kind(resolved.session, "", &kind), folder)
        guard kind == SyncKind.directory.rawValue else {
            throw SyncFailure("The configured remote workspace folder is missing or is not a directory. Check Batch Sync settings.")
        }
        return (resolved.path, resolved.hostKey)
    }

    deinit { ws_sync_close(remote); close(fd) }

    private func coordinated<T>(_ path: String, _ read: () throws -> T) throws -> T {
        try checkCancellation()
        var opened = stat(), current = stat()
        guard fstat(fd, &opened) == 0, lstat(root.path, &current) == 0,
              opened.st_dev == current.st_dev, opened.st_ino == current.st_ino else {
            throw SyncFailure("Project directory changed. Preview again.")
        }
        #if canImport(Darwin)
        let url = path.isEmpty ? root : root.appendingPathComponent(path)
        var issue: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &issue) { location in
            result = Result {
                if location.standardizedFileURL.path != url.standardizedFileURL.path {
                    // File providers can vend a different URL to the same item.
                    var requested = stat(), supplied = stat()
                    guard lstat(url.path, &requested) == 0, lstat(location.path, &supplied) == 0,
                          requested.st_dev == supplied.st_dev, requested.st_ino == supplied.st_ino else {
                        throw SyncFailure("Local item moved during synchronization. Preview again.")
                    }
                }
                return try read()
            }
        }
        if let issue { throw issue }
        guard let result else { throw SyncFailure("Local provider did not complete the read.") }
        return try result.get()
        #else
        return try read()
        #endif
    }

    func list(_ path: String, local: Bool) throws -> [(String, SyncKind)] {
        let entries = DirectoryEntries()
        let context = Unmanaged.passUnretained(entries).toOpaque()
        if local {
            try coordinated(path) {
                try checkIO(ws_local_list(fd, path, DirectoryEntries.receive, context), path)
            }
        } else {
            try checkIO(ws_sync_list(remote, path, DirectoryEntries.receive, context), path)
        }
        return entries.items
    }

    func localBytes(_ path: String) throws -> Data {
        try coordinated(path) {
            let source = ws_local_open(fd, path, 0)
            guard source >= 0 else { throw SyncFailure("\(path): Local file moved or is unreadable.") }
            let handle = FileHandle(fileDescriptor: source, closeOnDealloc: true)
            defer { try? handle.close() }
            var bytes = Data()
            while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
                try checkCancellation()
                guard bytes.count + chunk.count <= Int(WS_MAX_FILE) else {
                    throw SyncFailure("\(path): File exceeds 8 MiB. Exclude it and preview again.")
                }
                bytes.append(chunk)
            }
            return bytes
        }
    }

    // Only ENOENT means absent. A symlink, inaccessible provider or type change
    // must never authorize deletion. Reopen anchored parents immediately before it.
    func requireLocalAbsence(_ path: String) throws {
        try coordinated("") {
            let source = ws_local_open(fd, path, 0)
            if source >= 0 { close(source) }
            guard source < 0 && errno == ENOENT else { throw SyncFailure("\(path): Local state changed. Preview again.") }
        }
    }

    var payload: (read: UInt64, written: UInt64) {
        var read: UInt64 = 0, written: UInt64 = 0
        ws_sync_payload(remote, &read, &written)
        return (read, written)
    }

    func kind(_ path: String) throws -> SyncKind {
        var value: Int32 = -1
        try checkIO(ws_sync_kind(remote, path, &value), path)
        guard let kind = SyncKind(rawValue: value) else { throw SyncFailure("Unsupported SFTP entry.") }
        return kind
    }

    var helper: PersistentJobClient?

    func hash(_ path: String) throws -> String? {
        guard try kind(path) != .absent else { return nil }
        if let helper { return try helper.digest(root: destination, path: path) }
        var bytes = [UInt8](repeating: 0, count: 32)
        try checkIO(ws_sync_hash(remote, path, &bytes), path)
        return hex(bytes)
    }

    func makeParents(_ path: String) throws {
        try checkIO(ws_sync_mkdir(remote, ""), destination)
        var parent = ""
        for name in path.split(separator: "/").dropLast() {
            parent = parent.isEmpty ? String(name) : parent + "/" + name
            try checkIO(ws_sync_mkdir(remote, parent), parent)
        }
    }

    func stage(_ bytes: Data, at path: String, progress: @escaping (Int) -> Void) throws {
        let receiver = UploadProgress(progress)
        try bytes.withUnsafeBytes { raw in
            try withExtendedLifetime(receiver) {
                try checkIO(ws_sync_stage(remote, path, raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                                          UploadProgress.receive, Unmanaged.passUnretained(receiver).toOpaque()), path)
            }
        }
    }

    func setStageMode(_ stage: String, source: String, replacing: Bool) throws {
        let file = ws_local_open(fd, source, 0)
        guard file >= 0 else { throw SyncFailure("Local file moved. Preview again.") }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0 else { throw SyncFailure("Cannot read local file permissions.") }
        try checkIO(ws_sync_stage_mode(remote, stage, replacing ? source : nil, info.st_mode & 0o111 != 0 ? 1 : 0), source)
    }

    func move(_ from: String, _ to: String) throws {
        try checkIO(ws_sync_move(remote, from, to), to)
    }

    func cleanup(_ path: String) throws {
        try checkIO(ws_sync_cleanup(remote, path), path)
    }
}
