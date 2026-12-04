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
        guard try await disk.transferBytes(project + ["binary"], limit: 2) == Data([0xff, 0]) else {
            throw Failed(message: "Binary upload source changed")
        }
        for parts in [["alias", "outside"], ["..", "outside"], ["Sources"], [".git", "config"]] {
            try await expectFailure { _ = try await disk.transferBytes(project + parts, limit: 8) }
        }
        try await expectFailure { _ = try await disk.transferBytes(project + ["binary"], limit: 1) }
        try await expectFailure { _ = try await disk.read(project + ["binary"]) }
        guard try await disk.fileCommand("cat Sources/main.swift", project: project[0]) == content,
              try await disk.fileCommand("ls Sources", project: project[0]) == "main.swift"
        else { throw Failed(message: "Local file commands") }
        for command in ["rm Sources/main.swift", "cat ../outside", "ls /", "cat alias/file", "cat binary", "cat SOURCES/../binary"] {
            try await expectFailure { _ = try await disk.fileCommand(command, project: project[0]) }
        }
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
        try await disk.rename(folder, to: "Code")
        guard try await disk.read(project + ["Code", "main.swift"]) == content else { throw Failed(message: "Rename") }
        try await disk.delete(project)
        guard try await disk.entries([]).isEmpty else { throw Failed(message: "Delete") }
        try await testForgetExternal(disk: disk, temporary: temporary)
        print("Storage checks passed")
    }
}
