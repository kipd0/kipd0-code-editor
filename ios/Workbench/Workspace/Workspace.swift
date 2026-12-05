import SwiftUI
import Combine

@MainActor
final class Workspace: ObservableObject {
    private let disk = ProjectDisk(documents: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
    @Published var projects: [Entry] = []
    @Published private(set) var trashItems: [TrashEntry] = []
    @Published var recent = UserDefaults.standard.stringArray(forKey: "recent") ?? []
    @Published var project: String?
    @Published private(set) var tree: [[String]: [Entry]] = [:] {
        didSet { rebuildVisibleEntries() }
    }
    private(set) var visibleEntries: [Entry] = []
    @Published var file: [String]?
    struct Buffer {
        var text: String
        var baseline: String
        var selection = NSRange(location: 0, length: 0)
        // Conservative dirty flag: undoing to the original content is checked on save.
        var dirty = false
        var changes = 0
        var revision = 0
        var large: Bool
        init(text: String, baseline: String, revision: Int = 0) {
            self.text = text
            self.baseline = baseline
            self.revision = revision
            self.large = text.utf16.count > SourceEditor.highlightLimit
        }
    }
    // Large native edits update the snapshot immediately without invalidating the
    // entire SwiftUI workbench for every character. Publish on visible changes.
    private(set) var buffers: [[String]: Buffer] = [:]
    @Published private(set) var tabs: [[String]] = []
    @Published var secondary: [String]?
    var text: String { file.flatMap { buffers[$0]?.text } ?? "" }
    var baseline: String { file.flatMap { buffers[$0]?.baseline } ?? "" }
    var anyDirty: Bool { buffers.values.contains { $0.dirty } }
    // Programmatic edits (find/replace and completion) advance the revision so
    // the native editor can distinguish them from its own delegate callbacks.
    @Published var externalNames: [String: String] = [:]
    let previewChanges = PassthroughSubject<[String], Never>()
    let workingTreeChanges = PassthroughSubject<Void, Never>()
    private struct JournalWrite {
        let id: UUID
        let task: Task<Void, Never>
    }
    private var journals: [[String]: JournalWrite] = [:]
    private var autosaves: [[String]: Task<Void, Never>] = [:]
    private var writes: [[String]: Task<Void, Error>] = [:]
    private var cursors: [[String]: Task<Void, Never>] = [:]
    private var restoringTabs = false

    private func rebuildVisibleEntries() {
        var ordered: [Entry] = []
        func appendChildren(_ parent: [String]) {
            for entry in tree[parent] ?? [] {
                ordered.append(entry)
                if entry.folder { appendChildren(entry.path) }
            }
        }
        if let project { appendChildren([project]) }
        visibleEntries = ordered
    }

    private func remember(_ path: [String], _ range: NSRange) {
        cursors[path]?.cancel()
        cursors[path] = Task {
            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            UserDefaults.standard.set([range.location, range.length], forKey: "cursor/" + path.joined(separator: "/"))
            cursors[path] = nil
        }
    }

    @Published var autosaveEnabled = UserDefaults.standard.object(forKey: "autosaveEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autosaveEnabled, forKey: "autosaveEnabled")
            rescheduleAutosaves()
        }
    }
    @Published var autosaveDelay = min(30, max(1, UserDefaults.standard.object(forKey: "autosaveDelay") as? Int ?? 2)) {
        didSet {
            UserDefaults.standard.set(autosaveDelay, forKey: "autosaveDelay")
            rescheduleAutosaves()
        }
    }
    private func rescheduleAutosaves() {
        for path in tabs where buffers[path]?.dirty == true { scheduleAutosave(path) }
    }
    private func changed(_ path: [String]) {
        if let filename = path.last, PreviewKind(filename: filename) != nil || PreviewResource.mimeType(filename) != nil {
            previewChanges.send(path)
        }
        scheduleJournal(path)
        scheduleAutosave(path)
    }

    private func scheduleAutosave(_ path: [String]) {
        autosaves[path]?.cancel()
        guard autosaveEnabled else { autosaves[path] = nil; return }
        let delay = UInt64(autosaveDelay) * 1_000_000_000
        autosaves[path] = Task {
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            autosaves[path] = nil
            do { try await saveBuffer(path) } catch { self.error = error.localizedDescription }
        }
    }

    private func scheduleJournal(_ path: [String], immediate: Bool = false) {
        guard journals[path] == nil, writes[path] == nil, buffers[path]?.dirty == true else { return }
        let delay: UInt64 = buffers[path]?.large == true ? 750_000_000 : 250_000_000
        let id = UUID()
        let task = Task {
            defer { if journals[path]?.id == id { journals[path] = nil } }
            while !Task.isCancelled {
                if !immediate {
                    do { try await Task.sleep(nanoseconds: delay) } catch { return }
                }
                guard let buffer = buffers[path], buffer.dirty else { return }
                do { try await disk.checkpoint(.init(text: buffer.text, baseline: buffer.baseline), path: path) }
                catch { if !Task.isCancelled { self.error = error.localizedDescription }; return }
                if buffers[path]?.changes == buffer.changes { return }
            }
        }
        journals[path] = JournalWrite(id: id, task: task)
    }

    private func drainJournal(_ path: [String]) async {
        if let journal = journals[path] {
            journal.task.cancel()
            await journal.task.value
        }
    }

    func flushDrafts() async {
        for path in tabs where buffers[path]?.dirty == true {
            await drainJournal(path)
            while let write = writes[path] { _ = try? await write.value }
            scheduleJournal(path, immediate: true)
            await journals[path]?.task.value
        }
    }

    func openExternal(_ url: URL) async throws {
        let id = try await disk.register(url)
        try await refreshProjects()
        try await open(id)
    }

    func edit(_ path: [String], text: String) {
        guard var buffer = buffers[path], !buffer.text.utf8.elementsEqual(text.utf8) else { return }
        objectWillChange.send()
        buffer.text = text
        buffer.changes += 1
        buffer.dirty = true
        buffer.large = text.utf16.count > SourceEditor.highlightLimit
        buffer.revision += 1
        buffers[path] = buffer
        changed(path)
    }
    func nativeEdit(_ path: [String], text: String, range: NSRange?, length: Int) {
        guard var buffer = buffers[path] else { return }
        let large = length > SourceEditor.highlightLimit
        if !large || !buffer.dirty || buffer.large != large { objectWillChange.send() }
        buffer.text = text
        buffer.changes += 1
        buffer.dirty = true
        buffer.large = large
        if let range { buffer.selection = range; remember(path, range) }
        buffers[path] = buffer
        changed(path)
    }
    func select(_ path: [String], range: NSRange, native: Bool = false) {
        guard var buffer = buffers[path], buffer.selection != range else { return }
        if !native || !buffer.large { objectWillChange.send() }
        buffer.selection = range
        remember(path, range)
        buffers[path] = buffer
    }
    func activate(_ path: [String]) {
        guard buffers[path] != nil else { return }
        if secondary == path { secondary = file == path ? nil : file }
        file = path
        persistTabs()
    }

    private func persistTabs() {
        guard !restoringTabs else { return }
        UserDefaults.standard.set(tabs, forKey: "editorTabs")
        if let file { UserDefaults.standard.set(file, forKey: "file") }
        else { UserDefaults.standard.removeObject(forKey: "file") }
    }

    func requireSaved(_ paths: [[String]]) throws {
        guard !paths.contains(where: { buffers[$0]?.dirty == true }) else { throw DiskError.newerEdits }
    }

    func closeTab(_ path: [String]) async throws {
        try requireSaved([path])
        autosaves.removeValue(forKey: path)?.cancel()
        journals.removeValue(forKey: path)?.task.cancel()
        buffers.removeValue(forKey: path)
        tabs.removeAll { $0 == path }
        if secondary == path { secondary = nil }
        if file == path {
            if let next = tabs.last { activate(next) }
            else { file = nil }
        }
        persistTabs()
    }
    func reload(_ path: [String]) async throws {
        guard let before = buffers[path] else { return }
        defer { scheduleJournal(path) }
        autosaves.removeValue(forKey: path)?.cancel()
        await drainJournal(path)
        if let write = writes[path] { _ = try? await write.value }
        let value = try await disk.read(path)
        guard buffers[path]?.changes == before.changes, buffers[path]?.revision == before.revision else {
            throw DiskError.newerEdits
        }
        try await disk.discardDraft(path)
        guard buffers[path]?.changes == before.changes, buffers[path]?.revision == before.revision else {
            throw DiskError.newerEdits
        }
        objectWillChange.send()
        buffers[path] = Buffer(text: value, baseline: value, revision: (buffers[path]?.revision ?? 0) + 1)
        previewChanges.send(path)
    }
    func history(_ path: [String]) async throws -> [URL] { try await disk.history(path) }

    func restoreVersion(_ url: URL, path: [String]) async throws {
        edit(path, text: try await disk.version(url, path: path))
    }

    func refreshAfterShell(_ name: String) async {
        for path in Array(tree.keys) where path.first == name {
            let entries = try? await disk.entries(path)
            guard project == name else { return }
            if tree[path] != nil { tree[path] = entries }
        }
        guard project == name else { return }
        try? await refreshOpenFiles()
        workingTreeChanges.send(())
    }

    func refreshOpenFiles() async throws {
        for path in tabs {
            guard let current = buffers[path], !current.dirty else { continue }
            let saved = try await disk.read(path)
            guard let latest = buffers[path], !latest.dirty, latest.revision == current.revision,
                  !saved.utf8.elementsEqual(latest.baseline.utf8) else { continue }
            var refreshed = Buffer(text: saved, baseline: saved, revision: current.revision + 1)
            refreshed.selection = NSRange(location: min(latest.selection.location, saved.utf16.count), length: 0)
            objectWillChange.send()
            buffers[path] = refreshed
            previewChanges.send(path)
        }
    }

    func search(_ query: String, content: Bool) async throws -> [SearchHit] {
        guard let project else { return [] }
        return try await disk.search(project: project, query: query, content: content)
    }
    @Published var busy = false
    @Published var error: String?
    var dirty: Bool { file.flatMap { buffers[$0]?.dirty } ?? false }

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
        restoringTabs = true
        defer { restoringTabs = false }
        try await open(last)
        for tab in restored.prefix(20) where tab.first == last && tab.count > 1 {
            do { try await load(tab) } catch { self.error = error.localizedDescription }
        }
        if let path, path.first == last, path.count > 1 { try await load(path) }
        restoringTabs = false
        persistTabs()
    }

    func previewBytes(_ path: [String]) async throws -> Data {
        guard path.first == project else { throw PreviewError.path }
        let data = try await disk.previewBytes(path)
        guard !Task.isCancelled, path.first == project else { throw CancellationError() }
        return data
    }

    func previewBuffers(project: String?) -> [[String]: String] {
        guard project != nil, project == self.project else { return [:] }
        return buffers.filter { $0.value.dirty && $0.key.last.flatMap(PreviewResource.mimeType) != nil }
            .mapValues(\.text)
    }

    func projectURL(_ name: String) async throws -> URL { try await disk.localProjectURL(name) }

    func refreshProjects() async throws {
        projects = try await disk.entries([])
        externalNames = await disk.externalNames()
        recent.removeAll { name in externalNames[name] == nil && !projects.contains { $0.name == name } }
        UserDefaults.standard.set(recent, forKey: "recent")
    }

    func removeExternal(_ id: String) async throws {
        // The library is available only after the open workspace has been closed.
        guard project == nil else { throw DiskError.newerEdits }
        try await disk.forgetExternal(id)
        externalNames = await disk.externalNames()
        recent.removeAll { $0 == id }
        UserDefaults.standard.set(recent, forKey: "recent")
        if UserDefaults.standard.string(forKey: "workspace") == id {
            UserDefaults.standard.removeObject(forKey: "workspace")
        }
    }

    func open(_ name: String) async throws {
        try await disk.mount(name)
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

    func close(discarding: Bool = false) async throws {
        defer { if discarding { for path in tabs { scheduleJournal(path) } } }
        if discarding {
            let paths = tabs
            let changes = paths.map { buffers[$0]?.changes }
            for path in paths {
                autosaves.removeValue(forKey: path)?.cancel()
                await drainJournal(path)
                if let write = writes[path] { _ = try? await write.value }
                try await disk.discardDraft(path)
            }
            guard paths.map({ buffers[$0]?.changes }) == changes else { throw DiskError.newerEdits }
        } else {
            try requireSaved(tabs)
        }
        clearFile()
        project = nil
        tree = [:]
        UserDefaults.standard.removeObject(forKey: "workspace")
        await disk.unmount()
        try await refreshProjects()
    }

    private func clearFile() {
        for path in tabs {
            autosaves.removeValue(forKey: path)?.cancel()
            journals.removeValue(forKey: path)?.task.cancel()
        }
        file = nil
        buffers = [:]
        tabs = []
        secondary = nil
        persistTabs()
    }

    func expand(_ path: [String]) async throws {
        if tree[path] == nil { tree[path] = try await disk.entries(path) }
        else { tree = tree.filter { !$0.key.starts(with: path) } }
    }

    func load(_ path: [String]) async throws {
        if buffers[path] == nil {
            guard tabs.count < 20 else { throw DiskError.tabs }
            let draft = try await disk.draft(path)
            var buffer: Buffer
            if let draft {
                let saved = try? await disk.read(path)
                let alreadySaved = saved?.utf8.elementsEqual(draft.text.utf8) == true
                buffer = Buffer(text: draft.text, baseline: alreadySaved ? draft.text : draft.baseline)
                buffer.dirty = !alreadySaved
                if alreadySaved { try await disk.discardDraft(path) }
                else { self.error = "Recovered unsaved edits to " + (path.last ?? "file") + ". Review and save." }
            } else {
                let contents = try await disk.read(path)
                buffer = Buffer(text: contents, baseline: contents)
            }
            if let cursor = UserDefaults.standard.array(forKey: "cursor/" + path.joined(separator: "/")) as? [Int], cursor.count == 2 {
                let length = buffer.text.utf16.count
                let start = min(max(0, cursor[0]), length)
                buffer.selection = NSRange(location: start, length: min(max(0, cursor[1]), length - start))
            }
            buffers[path] = buffer
            tabs.append(path)
        }
        activate(path)
    }

    func save() async throws {
        for path in tabs { try await saveBuffer(path) }
    }

    func saveBuffer(_ path: [String]) async throws {
        while let write = writes[path] { try await write.value }
        guard let buffer = buffers[path], buffer.dirty else { return }
        let write = Task { @MainActor in
            defer { writes[path] = nil; scheduleJournal(path) }
            await drainJournal(path)
            try await disk.save(buffer.text, path: path, baseline: buffer.baseline)
            workingTreeChanges.send(())
            guard var current = buffers[path] else { return }
            objectWillChange.send()
            current.baseline = buffer.text
            current.dirty = !current.text.utf8.elementsEqual(buffer.text.utf8)
            buffers[path] = current
            if current.dirty {
                try await disk.checkpoint(.init(text: current.text, baseline: current.baseline), path: path)
            } else {
                try await disk.discardDraft(path)
            }
        }
        writes[path] = write
        try await write.value
    }

    func create(parent: [String], name: String, folder: Bool) async throws {
        let path = parent + [name]
        try await disk.create(path, folder: folder)
        if parent.isEmpty {
            try await refreshProjects()
            try await open(name)
        } else {
            tree[parent] = try await disk.entries(parent)
            workingTreeChanges.send(())
            if !folder { try await load(path); previewChanges.send(path) }
        }
    }

    func importDrop(_ staged: URL, into parent: [String]) async throws {
        guard project == parent.first else { throw DiskError.drop }
        try await disk.importDrop(staged, into: parent)
        guard project == parent.first else { return }
        tree[parent] = try await disk.entries(parent)
        workingTreeChanges.send(())
    }

    func moveEntry(_ path: [String], into parent: [String]) async throws {
        guard project == path.first, project == parent.first else { throw DiskError.drop }
        let oldParent = Array(path.dropLast())
        guard oldParent != parent else { return }
        let affected = tabs.filter { $0.starts(with: path) }
        try requireSaved(affected)
        try await disk.moveEntry(path, into: parent)
        // A saved editor can be reopened at its new path; never discard dirty buffers.
        for tab in affected { try await closeTab(tab) }
        tree = tree.filter { !$0.key.starts(with: path) }
        tree[oldParent] = try await disk.entries(oldParent)
        tree[parent] = try await disk.entries(parent)
        previewChanges.send(path)
        workingTreeChanges.send(())
    }

    func copyEntry(_ path: [String], into parent: [String], duplicate: Bool = false) async throws {
        guard project == path.first, project == parent.first else { throw DiskError.drop }
        try requireSaved(tabs.filter { $0.starts(with: path) })
        _ = try await disk.copyEntry(path, into: parent, duplicate: duplicate)
        tree[parent] = try await disk.entries(parent)
        workingTreeChanges.send(())
    }

    func refreshTrash() async throws { trashItems = try await disk.trashEntries() }

    func restoreTrash(_ id: UUID) async throws {
        let path = try await disk.restoreTrash(id)
        try await refreshTrash()
        if path.count == 1 { try await refreshProjects() }
        else if project == path.first {
            let parent = Array(path.dropLast())
            if tree[parent] != nil { tree[parent] = try await disk.entries(parent) }
            workingTreeChanges.send(())
        }
    }

    func permanentlyDeleteTrash(_ id: UUID) async throws {
        try await disk.permanentlyDeleteTrash(id)
        try await refreshTrash()
    }

    func change(_ path: [String], newName: String?) async throws {
        if let newName { try await disk.rename(path, to: newName) }
        else { try await disk.trash(path) }
        let removed = tabs.filter { $0.starts(with: path) }
        for tab in removed {
            buffers.removeValue(forKey: tab)
        }
        tabs.removeAll { $0.starts(with: path) }
        if let secondary, removed.contains(secondary) { self.secondary = nil }
        if let file, removed.contains(file) {
            if let next = tabs.last { activate(next) }
            else { self.file = nil }
        }
        persistTabs()
        tree = tree.filter { !$0.key.starts(with: path) }
        let parent = Array(path.dropLast())
        if parent.isEmpty {
            if let newName, let index = recent.firstIndex(of: path[0]) { recent[index] = newName }
            try await refreshProjects()
        } else {
            tree[parent] = try await disk.entries(parent)
            previewChanges.send(path)
            workingTreeChanges.send(())
        }
    }
}
