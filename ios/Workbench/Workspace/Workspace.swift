import SwiftUI

@MainActor
final class Workspace: ObservableObject {
    private let disk = ProjectDisk(documents: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
    @Published var projects: [Entry] = []
    @Published var recent = UserDefaults.standard.stringArray(forKey: "recent") ?? []
    @Published var project: String?
    @Published var tree: [[String]: [Entry]] = [:]
    @Published var file: [String]?
    @Published var text = ""
    @Published var baseline = ""
    @Published var busy = false
    @Published var error: String?
    var dirty: Bool { !text.utf8.elementsEqual(baseline.utf8) }

    func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await operation() } catch { self.error = error.localizedDescription }
        }
    }

    func start() async throws {
        try await refreshProjects()
        guard let last = UserDefaults.standard.string(forKey: "workspace"), recent.contains(last) else { return }
        let path = UserDefaults.standard.stringArray(forKey: "file")
        try await open(last)
        if let path, path.first == last, path.count > 1 { try await load(path) }
    }

    func refreshProjects() async throws {
        projects = try await disk.entries([])
        recent.removeAll { name in !projects.contains { $0.name == name } }
        UserDefaults.standard.set(recent, forKey: "recent")
    }

    func open(_ name: String) async throws {
        let entries = try await disk.entries([name])
        clearFile()
        project = name
        tree = [[name]: entries]
        recent.removeAll { $0 == name }
        recent.insert(name, at: 0)
        recent = Array(recent.prefix(12))
        UserDefaults.standard.set(recent, forKey: "recent")
        UserDefaults.standard.set(name, forKey: "workspace")
    }

    func close() async throws {
        try await refreshProjects()
        clearFile()
        project = nil
        tree = [:]
        UserDefaults.standard.removeObject(forKey: "workspace")
    }

    private func clearFile() {
        file = nil
        text = ""
        baseline = ""
        UserDefaults.standard.removeObject(forKey: "file")
    }

    func expand(_ path: [String]) async throws {
        if tree[path] == nil { tree[path] = try await disk.entries(path) }
        else { tree = tree.filter { !$0.key.starts(with: path) } }
    }

    func load(_ path: [String]) async throws {
        let contents = try await disk.read(path)
        text = contents
        baseline = contents
        file = path
        UserDefaults.standard.set(path, forKey: "file")
    }

    func save() async throws {
        guard let file, dirty else { return }
        let snapshot = text
        try await disk.save(snapshot, path: file, baseline: baseline)
        baseline = snapshot
    }

    func create(parent: [String], name: String, folder: Bool) async throws {
        let path = parent + [name]
        try await disk.create(path, folder: folder)
        if parent.isEmpty {
            try await refreshProjects()
            try await open(name)
        } else {
            tree[parent] = try await disk.entries(parent)
            if !folder { try await load(path) }
        }
    }

    func change(_ path: [String], newName: String?) async throws {
        if let newName { try await disk.rename(path, to: newName) }
        else { try await disk.delete(path) }
        if let file, file.starts(with: path) { clearFile() }
        tree = tree.filter { !$0.key.starts(with: path) }
        let parent = Array(path.dropLast())
        if parent.isEmpty {
            if let newName, let index = recent.firstIndex(of: path[0]) { recent[index] = newName }
            try await refreshProjects()
        } else { tree[parent] = try await disk.entries(parent) }
    }
}
