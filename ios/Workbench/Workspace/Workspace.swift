import SwiftUI

@MainActor
final class Workspace: ObservableObject {
    private let disk = ProjectDisk(documents: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
    @Published var projects: [Entry] = []
    @Published var recent = UserDefaults.standard.stringArray(forKey: "recent") ?? []
    @Published var project: String?
    @Published var tree: [[String]: [Entry]] = [:]
    @Published var file: [String]?
    struct Buffer {
        var text: String
        var baseline: String
        var selection = NSRange(location: 0, length: 0)
        var dirty: Bool { !text.utf8.elementsEqual(baseline.utf8) }
    }
    @Published private(set) var buffers: [[String]: Buffer] = [:]
    @Published private(set) var tabs: [[String]] = []
    @Published var secondary: [String]?
    var text: String { file.flatMap { buffers[$0]?.text } ?? "" }
    var baseline: String { file.flatMap { buffers[$0]?.baseline } ?? "" }
    var anyDirty: Bool { buffers.values.contains { $0.dirty } }
    func edit(_ path: [String], text: String) {
        guard var buffer = buffers[path], !buffer.text.utf8.elementsEqual(text.utf8) else { return }
        buffer.text = text
        buffers[path] = buffer
    }
    func select(_ path: [String], range: NSRange) {
        guard var buffer = buffers[path], buffer.selection != range else { return }
        buffer.selection = range
        buffers[path] = buffer
    }
    func activate(_ path: [String]) {
        guard buffers[path] != nil else { return }
        if secondary == path { secondary = file == path ? nil : file }
        file = path
        UserDefaults.standard.set(path, forKey: "file")
        persistTabs()
    }
    private func persistTabs() { UserDefaults.standard.set(tabs, forKey: "editorTabs") }
    func closeTab(_ path: [String]) async throws {
        try await save()
        buffers.removeValue(forKey: path)
        tabs.removeAll { $0 == path }
        if secondary == path { secondary = nil }
        if file == path {
            file = nil
            if let next = tabs.last { activate(next) }
            else { UserDefaults.standard.removeObject(forKey: "file") }
        }
        persistTabs()
    }
    func reload(_ path: [String]) async throws {
        let value = try await disk.read(path)
        buffers[path] = Buffer(text: value, baseline: value)
    }
    func search(_ query: String, content: Bool) async throws -> [SearchHit] {
        guard let project else { return [] }
        return try await disk.search(project: project, query: query, content: content)
    }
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
        let restored = UserDefaults.standard.array(forKey: "editorTabs") as? [[String]] ?? []
        try await open(last)
        for tab in restored.prefix(20) where tab.first == last && tab.count > 1 {
            do { try await load(tab) } catch { self.error = error.localizedDescription }
        }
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
        buffers = [:]
        tabs = []
        secondary = nil
        persistTabs()
        UserDefaults.standard.removeObject(forKey: "file")
    }

    func expand(_ path: [String]) async throws {
        if tree[path] == nil { tree[path] = try await disk.entries(path) }
        else { tree = tree.filter { !$0.key.starts(with: path) } }
    }

    func load(_ path: [String]) async throws {
        if buffers[path] == nil {
            guard tabs.count < 20 else { throw DiskError.tabs }
            let contents = try await disk.read(path)
            buffers[path] = Buffer(text: contents, baseline: contents)
            tabs.append(path)
        }
        activate(path)
    }

    func save() async throws {
        for path in tabs {
            guard let buffer = buffers[path], buffer.dirty else { continue }
            try await disk.save(buffer.text, path: path, baseline: buffer.baseline)
            buffers[path]?.baseline = buffer.text
        }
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
        let removed = tabs.filter { $0.starts(with: path) }
        for tab in removed { buffers.removeValue(forKey: tab) }
        tabs.removeAll { $0.starts(with: path) }
        if let secondary, removed.contains(secondary) { self.secondary = nil }
        if let file, removed.contains(file) {
            self.file = nil
            if let next = tabs.last { activate(next) }
            else { UserDefaults.standard.removeObject(forKey: "file") }
        }
        persistTabs()
        tree = tree.filter { !$0.key.starts(with: path) }
        let parent = Array(path.dropLast())
        if parent.isEmpty {
            if let newName, let index = recent.firstIndex(of: path[0]) { recent[index] = newName }
            try await refreshProjects()
        } else { tree[parent] = try await disk.entries(parent) }
    }
}
