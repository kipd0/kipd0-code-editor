import Foundation
import Darwin
import CryptoKit

enum DiskError: String, LocalizedError {
    case name = "Use a single name without slashes, leading dots, or surrounding spaces."
    case link = "Symbolic links are unavailable in this workspace."
    case drop = "Drop a file or folder into an existing project folder."
    case recursiveMove = "A folder cannot be moved into itself or one of its descendants."
    case format = "Open a UTF-8 text file of 2 MiB or less."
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

struct TrashEntry: Codable, Identifiable {
    let id: UUID
    let path: [String]
    let folder: Bool
    let deletedAt: Date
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

    // Item providers may delete their temporary URL as soon as their callback
    // returns. Stage a private copy synchronously while access is still valid.
    static func stageDrop(_ source: URL, suggestedName: String? = nil) throws -> URL {
        guard source.isFileURL else { throw DiskError.drop }
        let fm = FileManager.default
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<URL, Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            result = Result {
                let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                guard info.isSymbolicLink != true else { throw DiskError.link }
                guard info.isDirectory == true || info.isRegularFile == true else { throw DiskError.drop }
                var name = suggestedName?.isEmpty == false ? suggestedName! : source.lastPathComponent
                if info.isRegularFile == true, (name as NSString).pathExtension.isEmpty, !source.pathExtension.isEmpty {
                    name += "." + source.pathExtension
                }
                guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\0"),
                      name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { throw DiskError.name }
                try validateDropTree(url)
                let staging = fm.temporaryDirectory.appendingPathComponent("WorkbenchDrop-" + UUID().uuidString, isDirectory: true)
                try fm.createDirectory(at: staging, withIntermediateDirectories: false)
                do {
                    let target = staging.appendingPathComponent(name, isDirectory: info.isDirectory == true)
                    try fm.copyItem(at: url, to: target)
                    return target
                } catch {
                    try? fm.removeItem(at: staging)
                    throw error
                }
            }
        }
        if let coordinationError {
            if case let .success(staged)? = result { try? fm.removeItem(at: staged.deletingLastPathComponent()) }
            throw coordinationError
        }
        guard let result else { throw DiskError.drop }
        return try result.get()
    }

    private static func validateDropTree(_ root: URL) throws {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        func validate(_ url: URL) throws -> Bool {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true else { throw DiskError.link }
            guard values.isDirectory == true || values.isRegularFile == true else { throw DiskError.drop }
            return values.isDirectory == true
        }
        guard try validate(root) else { return }
        var enumerationError: Error?
        guard let items = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [],
                                        errorHandler: { _, error in enumerationError = error; return false }) else {
            throw DiskError.drop
        }
        for case let item as URL in items { _ = try validate(item) }
        if let enumerationError { throw enumerationError }
    }

    func importDrop(_ staged: URL, into parent: [String]) throws {
        guard !parent.isEmpty else { throw DiskError.drop }
        let folder = try checked(parent)
        guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw DiskError.drop }
        let target = try checked(parent + [staged.lastPathComponent])
        guard !fm.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
        try Self.validateDropTree(staged)
        // Copy to a hidden sibling first, so a failed transfer never leaves
        // a partially imported file/folder at the requested destination.
        let pending = folder.appendingPathComponent(".workbench-drop-" + UUID().uuidString)
        defer { try? fm.removeItem(at: pending) }
        try fm.copyItem(at: staged, to: pending)
        try fm.moveItem(at: pending, to: target)
    }

    func copyEntry(_ path: [String], into parent: [String], duplicate: Bool = false) throws -> [String] {
        guard path.count > 1, !parent.isEmpty, path.first == parent.first,
              let name = path.last else { throw DiskError.drop }
        guard !parent.starts(with: path) else { throw DiskError.recursiveMove }
        let source = try checked(path)
        let isFolder = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let folder = try checked(parent)
        guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw DiskError.drop }
        var targetName = name
        if duplicate || Array(path.dropLast()) == parent {
            let ext = isFolder ? "" : (name as NSString).pathExtension
            let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
            var number = 1
            repeat {
                let suffix = number == 1 ? " copy" : " copy \(number)"
                targetName = stem + suffix + (ext.isEmpty ? "" : "." + ext)
                number += 1
            } while fm.fileExists(atPath: try checked(parent + [targetName]).path)
        }
        let staged = try Self.stageDrop(source, suggestedName: targetName)
        defer { try? fm.removeItem(at: staged.deletingLastPathComponent()) }
        try importDrop(staged, into: parent)
        return parent + [targetName]
    }

    private func trashDirectory() throws -> URL {
        let url = metadata.appendingPathComponent("WorkspaceTrash", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func trashEntries() throws -> [TrashEntry] {
        try fm.contentsOfDirectory(at: trashDirectory(), includingPropertiesForKeys: nil)
            .compactMap { folder in
                guard let data = try? Data(contentsOf: folder.appendingPathComponent("record.json")),
                      let record = try? JSONDecoder().decode(TrashEntry.self, from: data),
                      folder.lastPathComponent == record.id.uuidString,
                      fm.fileExists(atPath: folder.appendingPathComponent("payload").path) else { return nil }
                return record
            }.sorted { $0.deletedAt > $1.deletedAt }
    }

    func trash(_ path: [String]) throws {
        guard !path.isEmpty, path.count > 1 || path.first != mounted?.id else { throw DiskError.name }
        let source = try checked(path)
        let folder = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let record = TrashEntry(id: UUID(), path: path, folder: folder, deletedAt: Date())
        let location = try trashDirectory().appendingPathComponent(record.id.uuidString, isDirectory: true)
        try fm.createDirectory(at: location, withIntermediateDirectories: false)
        do {
            try JSONEncoder().encode(record).write(to: location.appendingPathComponent("record.json"), options: .atomic)
            try fm.moveItem(at: source, to: location.appendingPathComponent("payload"))
        } catch {
            // Never discard a payload if the provider has already moved it.
            if !fm.fileExists(atPath: location.appendingPathComponent("payload").path) {
                try? fm.removeItem(at: location)
            }
            throw error
        }
    }

    func restoreTrash(_ id: UUID) throws -> [String] {
        guard let record = try trashEntries().first(where: { $0.id == id }) else { throw DiskError.drop }
        let path = record.path
        guard path.first?.hasPrefix(".external-") != true || mounted?.id == path.first else { throw DiskError.drop }
        let target = try checked(path)
        guard !fm.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
        guard try target.deletingLastPathComponent().resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw DiskError.drop
        }
        let location = try trashDirectory().appendingPathComponent(id.uuidString)
        try fm.moveItem(at: location.appendingPathComponent("payload"), to: target)
        try? fm.removeItem(at: location)
        return path
    }

    func permanentlyDeleteTrash(_ id: UUID) throws {
        guard try trashEntries().contains(where: { $0.id == id }) else { throw DiskError.drop }
        try fm.removeItem(at: trashDirectory().appendingPathComponent(id.uuidString))
    }

    func moveEntry(_ path: [String], into parent: [String]) throws {
        guard path.count > 1, !parent.isEmpty, path.first == parent.first,
              let name = path.last else { throw DiskError.drop }
        guard !parent.starts(with: path) else { throw DiskError.recursiveMove }
        guard Array(path.dropLast()) != parent else { return }
        let folder = try checked(parent)
        guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw DiskError.drop }
        let target = try checked(parent + [name])
        guard !fm.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
        try fm.moveItem(at: checked(path), to: target)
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
