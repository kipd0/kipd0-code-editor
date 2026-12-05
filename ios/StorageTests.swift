import Foundation

// Run against ordinary directories on the macOS CI runner with the production store.
@main
struct StorageTests {
    struct Failed: Error { let message: String }

    static func expectFailure(_ operation: () async throws -> Void) async throws {
        do { try await operation() } catch { return }
        throw Failed(message: "Operation unexpectedly succeeded")
    }

    // Seed registrations rather than needing a document-picker security scope in a CLI test.
    static func testForgetExternal(disk: ProjectDisk, temporary: URL) async throws {
        let defaults = UserDefaults.standard
        let bookmarkKey = "externalBookmarks", nameKey = "externalNames"
        let previousBookmarks = defaults.object(forKey: bookmarkKey)
        let previousNames = defaults.object(forKey: nameKey)
        defer {
            defaults.set(previousBookmarks, forKey: bookmarkKey)
            defaults.set(previousNames, forKey: nameKey)
        }
        let folder = temporary.appendingPathComponent("External")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("keep.txt")
        let content = Data("keep me".utf8)
        try content.write(to: file)
        let id = ".external-" + UUID().uuidString
        let other = ".external-" + UUID().uuidString
        let bookmark = try folder.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set([id: bookmark, other: Data([1])], forKey: bookmarkKey)
        defaults.set([id: "External", other: "Other"], forKey: nameKey)
        try await expectFailure { try await disk.forgetExternal("Local") }
        try await disk.forgetExternal(id)
        let names = await disk.externalNames()
        let remaining = defaults.dictionary(forKey: bookmarkKey) as? [String: Data]
        guard names[id] == nil, names[other] == "Other", remaining?[id] == nil,
              remaining?[other] == Data([1]), try Data(contentsOf: file) == content else {
            throw Failed(message: "Forgetting external registration affected files or unrelated registrations")
        }
        try await expectFailure { try await disk.forgetExternal(id) }
    }

    static func main() async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let disk = ProjectDisk(documents: temporary, metadata: temporary.appendingPathComponent("Metadata"))
        _ = try await disk.entries([])
        let project = ["Example-" + UUID().uuidString]
        let folder = project + ["Sources"]
        let file = folder + ["main.swift"]
        try await disk.create(project, folder: true)
        try await disk.create(folder, folder: true)
        try await disk.create(file, folder: false)
        let content = "// café 🧑🏽‍💻\r\n"
        try await disk.save(content, path: file, baseline: "")
        try await expectFailure { try await disk.create(file, folder: false) }
        try await expectFailure { try await disk.save("stale", path: file, baseline: "") }
        guard try await disk.read(file).utf8.elementsEqual(content.utf8) else { throw Failed(message: "Round trip") }
        try await expectFailure { try await disk.create(project + ["../escape"], folder: true) }
        let projectURL = temporary.appendingPathComponent("Projects").appendingPathComponent(project[0])
        try FileManager.default.createSymbolicLink(at: projectURL.appendingPathComponent("alias"), withDestinationURL: temporary)
        try await expectFailure { try await disk.create(project + ["alias", "escape"], folder: false) }
        try Data([0xff, 0]).write(to: projectURL.appendingPathComponent("binary"))
        try await expectFailure { _ = try await disk.read(project + ["binary"]) }
        let recoveryPath = [UUID().uuidString, "draft.swift"]
        try await disk.checkpoint(.init(text: content, baseline: "original"), path: recoveryPath)
        let restored = try await disk.draft(recoveryPath)
        guard restored?.text == content, restored?.baseline == "original" else { throw Failed(message: "Recovery snapshot") }
        try await disk.discardDraft(recoveryPath)
        guard try await disk.draft(recoveryPath) == nil else { throw Failed(message: "Draft removal") }
        // Simulate termination after the journal flush and a simultaneous Files edit.
        try await disk.checkpoint(.init(text: "recovered", baseline: content), path: file)
        let reopened = ProjectDisk(documents: temporary, metadata: temporary.appendingPathComponent("Metadata"))
        let external = "changed by another editor"
        try Data(external.utf8).write(to: projectURL.appendingPathComponent("Sources/main.swift"), options: .atomic)
        guard let recovered = try await reopened.draft(file) else { throw Failed(message: "Restart lost draft") }
        try await expectFailure { try await reopened.save(recovered.text, path: file, baseline: recovered.baseline) }
        guard try await reopened.read(file) == external else { throw Failed(message: "External edit overwritten") }
        try await reopened.discardDraft(file)
        try await reopened.save(content, path: file, baseline: external)
        let versions = try await reopened.history(file)
        guard let latest = versions.first, try await reopened.version(latest, path: file) == external
        else { throw Failed(message: "Previous revision unavailable") }
        // Import a file and a recursive folder without overwriting existing files.
        let incoming = temporary.appendingPathComponent("Incoming")
        let nested = incoming.appendingPathComponent("Nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("dropped text".utf8).write(to: nested.appendingPathComponent("text.txt"))
        let stagedFolder = try ProjectDisk.stageDrop(incoming)
        defer { try? FileManager.default.removeItem(at: stagedFolder.deletingLastPathComponent()) }
        try await disk.importDrop(stagedFolder, into: folder)
        guard try await disk.read(folder + ["Incoming", "Nested", "text.txt"]) == "dropped text" else {
            throw Failed(message: "Recursive folder drop")
        }
        try await expectFailure { try await disk.importDrop(stagedFolder, into: folder) }
        let stagedFile = try ProjectDisk.stageDrop(nested.appendingPathComponent("text.txt"))
        defer { try? FileManager.default.removeItem(at: stagedFile.deletingLastPathComponent()) }
        try await disk.importDrop(stagedFile, into: project)
        try await disk.moveEntry(project + ["text.txt"], into: folder)
        guard try await disk.read(folder + ["text.txt"]) == "dropped text",
              !FileManager.default.fileExists(atPath: projectURL.appendingPathComponent("text.txt").path),
              FileManager.default.fileExists(atPath: nested.appendingPathComponent("text.txt").path) else {
            throw Failed(message: "Copy or internal move")
        }
        try await expectFailure { try await disk.moveEntry(folder, into: folder + ["Incoming"]) }
        try await expectFailure { try await disk.importDrop(stagedFile, into: folder) }
        try FileManager.default.createSymbolicLink(at: incoming.appendingPathComponent("bad-link"), withDestinationURL: temporary)
        try await expectFailure { _ = try ProjectDisk.stageDrop(incoming) }

        // Copy, duplicate, and recover a folder and its nested content.
        let duplicate = try await disk.copyEntry(folder + ["text.txt"], into: folder, duplicate: true)
        guard duplicate.last == "text copy.txt", try await disk.read(duplicate) == "dropped text" else {
            throw Failed(message: "Duplicate file")
        }
        let copied = try await disk.copyEntry(folder + ["Incoming"], into: project)
        guard try await disk.read(copied + ["Nested", "text.txt"]) == "dropped text" else {
            throw Failed(message: "Copy folder")
        }
        try await disk.trash(copied)
        guard let trashed = try await disk.trashEntries().first(where: { $0.path == copied }),
              !FileManager.default.fileExists(atPath: projectURL.appendingPathComponent("Incoming").path) else {
            throw Failed(message: "Trash move")
        }
        // Reopen storage to verify deletion is recoverable after app restart.
        let trashReopened = ProjectDisk(documents: temporary, metadata: temporary.appendingPathComponent("Metadata"))
        let restoredPath = try await trashReopened.restoreTrash(trashed.id)
        guard restoredPath == copied,
              try await trashReopened.read(copied + ["Nested", "text.txt"]) == "dropped text" else {
            throw Failed(message: "Trash restore")
        }
        try await disk.trash(duplicate)
        let duplicateTrash = try await disk.trashEntries().first { $0.path == duplicate }
        guard let duplicateTrash else { throw Failed(message: "Trash entry missing") }
        try await disk.create(duplicate, folder: false)
        try await expectFailure { _ = try await disk.restoreTrash(duplicateTrash.id) }
        try await disk.permanentlyDeleteTrash(duplicateTrash.id)

        try await disk.rename(folder, to: "Code")
        guard try await disk.read(project + ["Code", "main.swift"]) == content else { throw Failed(message: "Rename") }
        try await disk.delete(project)
        guard try await disk.entries([]).isEmpty else { throw Failed(message: "Delete") }
        try await testForgetExternal(disk: disk, temporary: temporary)
        print("Storage checks passed")
    }
}
