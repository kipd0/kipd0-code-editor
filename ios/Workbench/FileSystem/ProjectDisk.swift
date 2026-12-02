import Foundation

enum DiskError: String, LocalizedError {
    case name = "Use a single name without slashes, leading dots, or surrounding spaces."
    case link = "Symbolic links are unavailable in this workspace."
    case format = "Open a UTF-8 text file of 2 MiB or less."
    case conflict = "The file changed on disk. Your edits are still open. Copy them before reloading."
    var errorDescription: String? { rawValue }
}

struct Entry: Identifiable {
    let path: [String]
    let folder: Bool
    var id: [String] { path }
    var name: String { path.last ?? "" }
}

actor ProjectDisk {
    private let root: URL
    private let fm = FileManager.default
    static let limit = 2 * 1024 * 1024

    init(documents: URL) {
        root = documents.appendingPathComponent("Projects", isDirectory: true)
    }

    private func checked(_ path: [String]) throws -> URL {
        var url = root
        try rejectLink(url)
        for part in path {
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
        guard !path.isEmpty else { throw DiskError.name }
        let url = try checked(path)
        if folder {
            guard !fm.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
        } else { try Data().write(to: url, options: .withoutOverwriting) }
    }

    func rename(_ path: [String], to name: String) throws {
        guard !path.isEmpty else { throw DiskError.name }
        let target = try checked(Array(path.dropLast()) + [name])
        try fm.moveItem(at: checked(path), to: target)
    }

    func delete(_ path: [String]) throws {
        guard !path.isEmpty else { throw DiskError.name }
        try fm.removeItem(at: checked(path))
    }

    private func bytes(_ url: URL) throws -> Data {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw DiskError.format }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.limit + 1) ?? Data()
        guard data.count <= Self.limit, !data.contains(0) else { throw DiskError.format }
        return data
    }

    func read(_ path: [String]) throws -> String {
        guard let value = String(data: try bytes(checked(path)), encoding: .utf8) else { throw DiskError.format }
        return value
    }

    func save(_ text: String, path: [String], baseline: String) throws {
        let data = Data(text.utf8)
        guard data.count <= Self.limit, !data.contains(0) else { throw DiskError.format }
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: try checked(path), options: .forReplacing, error: &coordinationError) { url in
            result = Result {
                _ = try checked(path)
                guard try bytes(url) == Data(baseline.utf8) else { throw DiskError.conflict }
                try data.write(to: url, options: .atomic)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }
}
