import Foundation

// Run against ordinary directories on the macOS CI runner with the production store.
@main
struct StorageTests {
    struct Failed: Error { let message: String }

    static func expectFailure(_ operation: () async throws -> Void) async throws {
        do { try await operation() } catch { return }
        throw Failed(message: "Operation unexpectedly succeeded")
    }

    static func main() async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let disk = ProjectDisk(documents: temporary)
        _ = try await disk.entries([])
        let project = ["Example"]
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
        let projectURL = temporary.appendingPathComponent("Projects/Example")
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
        try await disk.rename(folder, to: "Code")
        guard try await disk.read(project + ["Code", "main.swift"]) == content else { throw Failed(message: "Rename") }
        try await disk.delete(project)
        guard try await disk.entries([]).isEmpty else { throw Failed(message: "Delete") }
        print("Storage checks passed")
    }
}
