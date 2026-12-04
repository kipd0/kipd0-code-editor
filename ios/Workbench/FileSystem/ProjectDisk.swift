import Foundation
import Darwin
import CryptoKit

enum DiskError: String, LocalizedError {
    case name = "Use a single name without slashes, leading dots, or surrounding spaces."
    case link = "Symbolic links are unavailable in this workspace."
    case format = "Open a UTF-8 text file of 2 MiB or less."
    case upload = "Choose a regular file within the transfer size limit."
    case command = "Unsupported command or missing argument. Type help."
    case tabs = "Close a tab before opening another (20-tab limit)."
    case conflict = "The file changed on disk. Your edits are still open. Copy them before reloading."
    case newerEdits = "The buffer changed during this operation. Review and save the newer edits before continuing."
    var errorDescription: String? { rawValue }
}

struct Entry: Identifiable {
    let path: [String]
    let folder: Bool
    var id: [String] { path }
    var name: String { path.last ?? "" }
}

struct SearchHit: Identifiable {
    let path: [String]
    let line: Int?
    let preview: String
    var id: String { path.joined(separator: "/") + ":" + String(line ?? 0) }
}

actor ProjectDisk {
    private let metadata: URL
    private let root: URL
    private let fm = FileManager.default
    static let limit = 2 * 1024 * 1024

    init(documents: URL, metadata: URL? = nil) {
        self.metadata = metadata ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = documents.appendingPathComponent("Projects", isDirectory: true)
    }

    struct Draft: Codable {
        let text: String
        let baseline: String
    }

    private func journalURL(_ path: [String]) throws -> URL {
        let directory = metadata.appendingPathComponent("EditorRecovery", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: try JSONEncoder().encode(path))
        return directory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined())
    }

    func checkpoint(_ draft: Draft, path: [String]) throws {
        try JSONEncoder().encode(draft).write(to: journalURL(path), options: .atomic)
    }

    func draft(_ path: [String]) throws -> Draft? {
        let url = try journalURL(path)
        guard fm.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Draft.self, from: Data(contentsOf: url))
    }

    func discardDraft(_ path: [String]) throws {
        let url = try journalURL(path)
        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
    }

    private var mounted: (id: String, url: URL)?
    private var bookmarks: [String: Data] {
        get { UserDefaults.standard.dictionary(forKey: "externalBookmarks") as? [String: Data] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "externalBookmarks") }
    }

    func register(_ url: URL) throws -> String {
        guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        defer { url.stopAccessingSecurityScopedResource() }
        for (id, data) in bookmarks {
            var stale = false
            if let previous = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
               previous.standardizedFileURL == url.standardizedFileURL {
                bookmarks[id] = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
                return id
            }
        }
        let id = ".external-" + UUID().uuidString
        bookmarks[id] = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
        var names = externalNames()
        names[id] = url.lastPathComponent
        UserDefaults.standard.set(names, forKey: "externalNames")
        return id
    }

    func externalNames() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: "externalNames") as? [String: String] ?? [:]
    }

    // Forget only the app's registration, never resolve or delete the folder.
    func forgetExternal(_ id: String) throws {
        guard id.hasPrefix(".external-"), bookmarks[id] != nil || externalNames()[id] != nil else { throw DiskError.name }
        if mounted?.id == id { unmount() }
        var saved = bookmarks
        saved.removeValue(forKey: id)
        bookmarks = saved
        var names = externalNames()
        names.removeValue(forKey: id)
        UserDefaults.standard.set(names, forKey: "externalNames")
    }

    func unmount() {
        mounted?.url.stopAccessingSecurityScopedResource()
        mounted = nil
    }

    func mount(_ id: String) throws {
        unmount()
        guard let data = bookmarks[id] else { return }
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        mounted = (id, url)
        if stale {
            bookmarks[id] = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
    }

    private func checked(_ path: [String]) throws -> URL {
        let external = mounted != nil && mounted?.id == path.first
        var url = (external ? mounted?.url : nil) ?? root
        try rejectLink(url)
        for part in path.dropFirst(external ? 1 : 0) {
            guard !part.isEmpty, !part.hasPrefix("."), !part.contains("/"), !part.contains("\0"),
                  part == part.trimmingCharacters(in: .whitespacesAndNewlines)
            else { throw DiskError.name }
            url.appendPathComponent(part)
            try rejectLink(url)
        }
        return url
    }

    private func rejectLink(_ url: URL) throws {
        if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil { throw DiskError.link }
    }

    func fileCommand(_ command: String, project name: String) throws -> String {
        let parts = command.split(separator: " ", maxSplits: 1)
        guard let verb = parts.first, verb == "ls" || (verb == "cat" && parts.count == 2)
        else { throw DiskError.command }
        let path = [name] + (parts.count == 2 ? parts[1].components(separatedBy: "/") : [])
        if verb == "ls" { return try entries(path).map { $0.name + ($0.folder ? "/" : "") }.joined(separator: "\n") }
        return String(try read(path).prefix(65536))
    }

    func localProjectURL(_ name: String) throws -> URL { try checked([name]) }

    func entries(_ path: [String]) throws -> [Entry] {
        let url = try checked(path)
        if path.isEmpty { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        return try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
            .compactMap { item -> Entry? in
                let info = try item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard info.isSymbolicLink != true, !path.isEmpty || info.isDirectory == true else { return nil }
                return Entry(path: path + [item.lastPathComponent], folder: info.isDirectory == true)
            }.sorted { $0.folder != $1.folder ? $0.folder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func create(_ path: [String], folder: Bool) throws {
        guard !path.isEmpty, path.count > 1 || path.first != mounted?.id else { throw DiskError.name }
        let url = try checked(path)
        if folder {
            guard !fm.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
        } else { try Data().write(to: url, options: .withoutOverwriting) }
    }

    func rename(_ path: [String], to name: String) throws {
        guard !path.isEmpty, path.count > 1 || path.first != mounted?.id else { throw DiskError.name }
        let target = try checked(Array(path.dropLast()) + [name])
        try fm.moveItem(at: checked(path), to: target)
    }

    func delete(_ path: [String]) throws {
        guard !path.isEmpty, path.count > 1 || path.first != mounted?.id else { throw DiskError.name }
        try fm.removeItem(at: checked(path))
    }

    func search(project: String, query: String, content: Bool) throws -> [SearchHit] {
        guard !query.isEmpty || !content else { return [] }
        var pending = [[project]]
        var hits: [SearchHit] = []
        var visited = 0
        while let folder = pending.popLast(), visited < 10_000, hits.count < 200 {
            try Task.checkCancellation()
            for entry in try entries(folder) {
                try Task.checkCancellation()
                visited += 1
                if visited > 10_000 || hits.count >= 200 { break }
                if entry.folder { pending.append(entry.path); continue }
                if !content {
                    if query.isEmpty || entry.path.dropFirst().joined(separator: "/").localizedCaseInsensitiveContains(query) {
                        hits.append(SearchHit(path: entry.path, line: nil, preview: entry.name))
                    }
                } else if let source = try? read(entry.path) {
                    var number = 0
                    source.enumerateLines { line, stop in
                        number += 1
                        if line.localizedCaseInsensitiveContains(query) {
                            hits.append(SearchHit(path: entry.path, line: number, preview: String(line.prefix(240))))
                        }
                        if hits.count >= 200 || Task.isCancelled { stop = true }
                    }
                }
            }
        }
        try Task.checkCancellation()
        return hits
    }

    private func bytes(_ url: URL) throws -> Data {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw DiskError.format }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.limit + 1) ?? Data()
        guard data.count <= Self.limit, !data.contains(0) else { throw DiskError.format }
        return data
    }

    static func readTransferFile(_ url: URL, limit: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw DiskError.upload }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= Int64(limit) else { throw DiskError.upload }
        var bytes = Data()
        while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
            guard bytes.count + chunk.count <= limit else { throw DiskError.upload }
            bytes.append(chunk)
        }
        return bytes
    }

    func previewBytes(_ path: [String]) throws -> Data {
        guard path.count > 1 else { throw PreviewError.path }
        let projectRoot = try checked([path[0]])
        var error: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: try checked(path), options: [], error: &error) { _ in
            result = Result { try PreviewResource.read(root: projectRoot, path: Array(path.dropFirst())) }
        }
        if let error { throw error }
        guard let result else { throw PreviewError.read }
        return try result.get()
    }

    func transferBytes(_ path: [String], limit: Int) throws -> Data {
        guard path.count > 1 else { throw DiskError.upload }
        var error: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: try checked(path), options: [], error: &error) { url in
            result = Result {
                _ = try checked(path)
                return try Self.readTransferFile(url, limit: limit)
            }
        }
        if let error { throw error }
        guard let result else { throw DiskError.upload }
        return try result.get()
    }

    func read(_ path: [String]) throws -> String {
        var coordinationError: NSError?
        var result: Result<String, Error>?
        NSFileCoordinator().coordinate(readingItemAt: try checked(path), options: [], error: &coordinationError) { url in
            result = Result {
                _ = try checked(path)
                guard let value = String(data: try bytes(url), encoding: .utf8) else { throw DiskError.format }
                return value
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    private func versionsDirectory() throws -> URL {
        let directory = metadata.appendingPathComponent("EditorHistory", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func historyPrefix(_ path: [String]) throws -> String {
        try journalURL(path).lastPathComponent + "-"
    }

    func history(_ path: [String]) throws -> [URL] {
        let prefix = try historyPrefix(path)
        return try fm.contentsOfDirectory(at: versionsDirectory(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func version(_ url: URL, path: [String]) throws -> String {
        guard try history(path).contains(url) else { throw CocoaError(.fileNoSuchFile) }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func keepVersion(_ data: Data, path: [String]) throws {
        let directory = try versionsDirectory()
        let prefix = try historyPrefix(path)
        let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
        let target = directory.appendingPathComponent(prefix + String(timestamp))
        try data.write(to: target, options: .atomic)
        // At most four revisions per document and 32 MiB across the library.
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])
        let newest = try files.map { ($0, try $0.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])) }
            .sorted { ($0.1.contentModificationDate ?? .distantPast) > ($1.1.contentModificationDate ?? .distantPast) }
        var total = 0
        var count = 0
        for (index, record) in newest.enumerated() {
            let (url, info) = record
            let same = url.lastPathComponent.hasPrefix(prefix)
            if same { count += 1 }
            let size = info.fileSize ?? 0
            if index >= 128 || (same && count > 4) || total + size > 32 * 1024 * 1024 { try fm.removeItem(at: url) }
            else { total += size }
        }
    }

    func save(_ text: String, path: [String], baseline: String) throws {
        let data = Data(text.utf8)
        guard data.count <= Self.limit, !data.contains(0) else { throw DiskError.format }
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: try checked(path), options: .forReplacing, error: &coordinationError) { url in
            result = Result {
                _ = try checked(path)
                let original = try bytes(url)
                guard original == Data(baseline.utf8) else { throw DiskError.conflict }
                guard data != original else { return }
                try keepVersion(original, path: path)
                try data.write(to: url, options: .atomic)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }
}
