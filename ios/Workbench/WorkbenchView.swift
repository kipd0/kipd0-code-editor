import SwiftUI
import UniformTypeIdentifiers

private enum Naming {
    case create([String], Bool), rename([String])
    var title: String {
        switch self {
        case let .create(parent, folder): return parent.isEmpty ? "New Project" : folder ? "New Folder" : "New File"
        case .rename: return "Rename"
        }
    }
}

struct WorkbenchView: View {
    @StateObject private var model = Workspace()
    @Environment(\.horizontalSizeClass) private var width
    @AppStorage("codingSymbols") private var symbols = "{ ( [ : ="
    @AppStorage("fontSize") private var size = 15.0
    @AppStorage("editorTheme") private var theme = "System"
    @State private var searchMode: String?
    @State private var query = ""
    @State private var replacement = ""
    private struct ReplacementReview {
        let path: [String]
        let change: LiteralReplacement
    }
    @State private var replacementReview: ReplacementReview?
    @State private var replacementTask: Task<Void, Never>?
    @State private var hits: [SearchHit] = []
    @State private var searching = false
    @State private var searchError: String?
    @Environment(\.scenePhase) private var phase
    @State private var flushingDrafts = false
    @State private var versions: [URL] = []
    @State private var importing = false
    @State private var gitSelection: GitSelection?
    @State private var github = false
    @State private var servers = false
    @State private var rustTools = false
    @State private var console = false
    @State private var settings = false
    @AppStorage("explorerWidth") private var explorerWidth = 260.0
    @GestureState private var resizing: CGFloat = 0
    @State private var previewPath: [String]?
    @State private var previewFullscreen = false
    @State private var previewExplorer = false
    @State private var sidebar = true
    @State private var compactExplorer = true
    @State private var naming: Naming?
    @State private var name = ""
    @State private var selection: Entry?
    @State private var managedProject: Entry?
    @State private var deletion: Entry?
    @State private var discarding = false
    @State private var closing = false
    private struct LeaveRequest {
        let paths: [[String]]
        let action: @MainActor () async throws -> Void
    }
    @State private var pendingLeave: LeaveRequest?

    private func leaving(_ paths: [[String]], _ action: @escaping @MainActor () async throws -> Void) {
        let dirty = paths.filter { model.buffers[$0]?.dirty == true }
        if !model.autosaveEnabled && !dirty.isEmpty {
            pendingLeave = LeaveRequest(paths: dirty, action: action)
        } else {
            model.run {
                for path in dirty { try await model.saveBuffer(path) }
                try model.requireSaved(paths)
                try await action()
            }
        }
    }
    private func switchFile(to path: [String], _ action: @escaping @MainActor () async throws -> Void) {
        leaving(model.file.flatMap { $0 == path ? nil : [$0] } ?? [], action)
    }
    private func setSplit(_ path: [String]?) {
        leaving(model.secondary.flatMap { $0 == path ? nil : [$0] } ?? []) { model.secondary = path }
    }
    private func closeTab(_ path: [String]) {
        leaving([path]) { try await model.closeTab(path) }
    }

    private func openPreview(_ path: [String]) {
        previewPath = path
        previewExplorer = false
        compactExplorer = false
        if width == .compact || previewFullscreen { dismissKeyboard() }
    }

    private func closePreview() {
        previewPath = nil
        previewFullscreen = false
        previewExplorer = false
    }

    private func toggleExplorer() {
        if width == .compact {
            if previewPath != nil { closePreview(); compactExplorer = true }
            else { compactExplorer.toggle() }
        } else if previewPath != nil {
            previewFullscreen = false
            previewExplorer.toggle()
        } else {
            sidebar.toggle()
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if model.project != nil {
                    Button(action: toggleExplorer) { Image(systemName: "sidebar.left") }.accessibilityLabel("Toggle explorer")
                }
                Image(systemName: "chevron.left.forwardslash.chevron.right").foregroundStyle(.tint)
                Text(model.project.map { model.externalNames[$0] ?? $0 } ?? "kipd0").bold().lineLimit(1)
                Spacer()
                if model.busy { ProgressView() }
                if model.project != nil {
                    Button("Projects") { leaving(model.tabs) { try await model.close(); selection = nil } }
                    Button { beginSearch("Command Palette") } label: {
                        Image(systemName: "command").frame(minWidth: 32, minHeight: 44)
                    }
                    .accessibilityLabel("Command Palette")
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    Menu {
                        Button("GitHub") { github = true }
                        Button("Rust language tools") { rustTools = true }
                        Button("Servers & Terminal") { servers = true }
                        Button("Local Commands") { console = true }
                        Button("Quick Open") { beginSearch("Quick Open") }.keyboardShortcut("p")
                        Button("Project Search") { beginSearch("Project Search") }.keyboardShortcut("f", modifiers: [.command, .shift])
                        Button("Toggle Explorer", action: toggleExplorer).keyboardShortcut("b")
                    } label: { Image(systemName: "magnifyingglass").accessibilityLabel("Workspace search") }
                }
                Button { settings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
            }.padding().background(.bar)
            Divider()
            if let project = model.project {
                projectWorkbench(project)
            } else { library }
        }
        .disabled(model.busy)
        .task { model.run { try await model.start() } }
        .onChange(of: model.project) { _ in closePreview() }
        .onChange(of: phase) { phase in
            if phase == .active {
                model.analysis.enterForeground()
                if model.project != nil && !model.busy {
                    model.run {
                        do { try await model.refreshOpenFiles() }
                        catch { model.analysis.resumeIfRequested(afterRefresh: false); throw error }
                        model.analysis.resumeIfRequested()
                    }
                } else { model.analysis.resumeIfRequested(afterRefresh: false) }
            } else {
                model.analysis.suspend()
                if !flushingDrafts {
                    flushingDrafts = true
                    Task { await model.flushDrafts(); flushingDrafts = false }
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): model.run { try await model.openExternal(url); compactExplorer = true }
            case .failure(let error): if (error as NSError).code != NSUserCancelledError { model.error = error.localizedDescription }
            }
        }
        .sheet(isPresented: $rustTools) { AnalysisPanel(analysis: model.analysis) }
        .sheet(isPresented: $github) { GitHubDashboard(workspace: model) }
        .sheet(item: $gitSelection) { GitPanel(workspace: model, selection: $0) }
        .sheet(isPresented: $servers) { if let project = model.project { ServerManager(project: project, workspace: model) { compactExplorer = false; servers = false } } }
        .sheet(isPresented: $console) { if let project = model.project { LocalConsole(workspace: model, project: project) } }
        .sheet(isPresented: $settings) { Preferences(workspace: model) }
        .sheet(isPresented: Binding(get: { searchMode != nil }, set: { if !$0 { searchMode = nil } })) {
            searchPanel
        }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { action in
            TextField("Name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Apply") {
                let value = name
                let affected: [[String]]
                switch action {
                case let .rename(path): affected = model.tabs.filter { $0.starts(with: path) }
                case let .create(_, folder): affected = folder ? [] : model.file.map { [$0] } ?? []
                }
                leaving(affected) {
                    switch action {
                    case let .create(parent, folder):
                        try await model.create(parent: parent, name: value, folder: folder)
                        compactExplorer = folder
                        if !folder { previewExplorer = false }
                    case let .rename(path):
                        try await model.change(path, newName: value)
                        if previewPath?.starts(with: path) == true { closePreview() }
                        selection = nil
                    }
                }
            }
        }
        .alert("Delete permanently?", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), presenting: deletion) { entry in
            Button("Delete", role: .destructive) {
                leaving(model.tabs.filter { $0.starts(with: entry.path) }) {
                    try await model.change(entry.path, newName: nil)
                    if previewPath?.starts(with: entry.path) == true { closePreview() }
                    selection = nil
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.folder ? "Delete \($0.name) and all its contents?" : "Delete \($0.name)?") }
        .alert("Reload from disk?", isPresented: $discarding) {
            Button("Reload", role: .destructive) { if let file = model.file { model.run { try await model.reload(file) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Unsaved edits to this file will be discarded.") }
        .alert("Close without saving?", isPresented: $closing) {
            Button("Discard Edits", role: .destructive) { model.run { try await model.close(discarding: true); selection = nil } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Unsaved edits in all open tabs will be lost. Copy any edits you want to keep first.") }
        .alert("Unsaved changes", isPresented: Binding(get: { pendingLeave != nil }, set: { if !$0 { pendingLeave = nil } }), presenting: pendingLeave) { request in
            Button("Save") { resolveLeave(request, discard: false) }
            Button("Discard Changes", role: .destructive) { resolveLeave(request, discard: true) }
            Button("Cancel", role: .cancel) { pendingLeave = nil }
        } message: { Text($0.paths.compactMap(\.last).joined(separator: ", ")) }
        .alert("Workspace error", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
    }

    private func projectWorkbench(_ project: String) -> some View {
        GeometryReader { geometry in
            let path = previewPath.flatMap { $0.first == project ? $0 : nil }
            let canSplit = width != .compact
            let overlayExplorer = path != nil && previewExplorer && geometry.size.width < 1000
            let full = path != nil && (previewFullscreen || !canSplit)
            let previewWidth = full ? geometry.size.width : geometry.size.width * 0.46
            HStack(spacing: 0) {
                if width == .compact {
                    if compactExplorer { explorer(project) } else { editor }
                } else {
                    if path == nil ? sidebar : previewExplorer && !overlayExplorer {
                        explorer(project).frame(width: min(380, max(180, explorerWidth + resizing)))
                        Divider().frame(width: 10).contentShape(Rectangle())
                            .gesture(DragGesture(coordinateSpace: .global)
                                .updating($resizing) { value, state, _ in state = value.translation.width }
                                .onEnded { explorerWidth = min(380, max(180, explorerWidth + $0.translation.width)) })
                            .accessibilityLabel("Explorer width")
                            .accessibilityAdjustableAction { direction in
                                explorerWidth = min(380, max(180, explorerWidth + (direction == .increment ? 20 : -20)))
                            }
                    }
                    editor
                        .accessibilityHidden(overlayExplorer)
                        .overlay {
                            if overlayExplorer { explorer(project) }
                        }
                }
            }
            .padding(.trailing, path == nil || full ? 0 : previewWidth)
            .accessibilityHidden(full)
            .overlay(alignment: .trailing) {
                if let path {
                    PreviewPane(workspace: model, path: path, splitAvailable: canSplit, fullscreen: full) {
                        previewFullscreen.toggle()
                        if previewFullscreen { dismissKeyboard() }
                    } close: { closePreview() }
                    .id(path)
                    .frame(width: previewWidth)
                    .overlay(alignment: .leading) {
                        if !full { Rectangle().fill(Color(uiColor: .separator)).frame(width: 1) }
                    }
                }
            }
        }
    }

    private func resolveLeave(_ request: LeaveRequest, discard: Bool) {
        pendingLeave = nil
        model.run {
            for path in request.paths {
                if discard { try await model.reload(path) }
                else { try await model.saveBuffer(path) }
            }
            try model.requireSaved(request.paths)
            try await request.action()
        }
    }

    private func prompt(_ action: Naming) {
        if case let .rename(path) = action { name = path.last ?? "" } else { name = "" }
        naming = action
    }

    private var library: some View {
        List {
            Section {
                Button("GitHub…") { github = true }
                Button("Clone Git Repository…") { gitSelection = GitSelection(project: nil) }
                Button("Open External Folder…") { importing = true }
                Button { prompt(.create([], true)) } label: { Label("New Project", systemImage: "folder.badge.plus") }
            } header: { Text("Workspace").font(.largeTitle.bold()).textCase(nil).foregroundStyle(.primary) }
            if !model.recent.isEmpty {
                Section("Recent projects") {
                    ForEach(model.recent, id: \.self) { project in projectButton(project) }
                }
            }
            if !model.externalNames.isEmpty {
                Section("External folders") { ForEach(model.externalNames.keys.sorted(), id: \.self) { projectButton($0) } }
            }
            Section("All projects") {
                if model.projects.isEmpty { Text("Create a project to start editing.").foregroundStyle(.secondary) }
                ForEach(model.projects) { entry in
                    HStack {
                        projectButton(entry.name)
                        Spacer()
                        Button {
                            managedProject = entry
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Manage \(entry.name)")
                        .confirmationDialog("Manage \(entry.name)", isPresented: Binding(
                            get: { managedProject?.id == entry.id },
                            set: { if !$0 && managedProject?.id == entry.id { managedProject = nil } }
                        )) {
                            Button("Git Repository") { gitSelection = GitSelection(project: entry.name) }
                            management(entry)
                            Button("Cancel", role: .cancel) {}
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityElement(children: .contain)
                }
            }
        }.refreshable { model.run { try await model.refreshProjects() } }
    }

    private func projectButton(_ project: String) -> some View {
        Button { model.run { try await model.open(project); compactExplorer = true } }
        label: { Label(model.externalNames[project] ?? project, systemImage: "folder") }
    }

    private func management(_ entry: Entry) -> some View {
        Group {
            Button("Rename") { prompt(.rename(entry.path)) }
            Button("Delete", role: .destructive) { deletion = entry }
        }
    }

    private func explorer(_ project: String) -> some View {
        let selected = selection.flatMap { $0.path.first == project ? $0 : nil }
        let parent = selected.map { $0.folder ? $0.path : Array($0.path.dropLast()) } ?? [project]
        return VStack(spacing: 0) {
            HStack(spacing: 2) {
                Text("EXPLORER").font(.caption.weight(.semibold)).tracking(1)
                    .lineLimit(1).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { prompt(.create(parent, false)) } label: {
                    Image(systemName: "doc.badge.plus").frame(width: 44, height: 44)
                }.accessibilityLabel("New File").accessibilityIdentifier("explorer.newFile")
                Button { prompt(.create(parent, true)) } label: {
                    Image(systemName: "folder.badge.plus").frame(width: 44, height: 44)
                }.accessibilityLabel("New Folder")
            }.padding(.horizontal, 8)
            HStack {
                Button { selection = nil } label: { Image(systemName: "house") }
                    .accessibilityLabel("Select project root")
                Text(selected?.name ?? model.externalNames[project] ?? project).font(.caption).lineLimit(1)
                Spacer()
                if let selected {
                    Button { prompt(.rename(selected.path)) } label: { Image(systemName: "pencil") }
                        .accessibilityLabel("Rename selected item")
                    Button(role: .destructive) { deletion = selected } label: { Image(systemName: "trash") }
                        .accessibilityLabel("Delete selected item")
                }
            }.padding(.horizontal).frame(minHeight: 40)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.visibleEntries) { entry in
                        Button {
                            if entry.folder {
                                model.run { try await model.expand(entry.path); selection = entry }
                            } else if PreviewKind.opensFromExplorer(entry.name) {
                                selection = entry
                                openPreview(entry.path)
                            } else {
                                switchFile(to: entry.path) {
                                    try await model.load(entry.path)
                                    selection = entry
                                    compactExplorer = false
                                    previewExplorer = false
                                }
                            }
                        } label: {
                            HStack {
                                Image(systemName: entry.folder ? (model.tree[entry.path] == nil ? "folder" : "folder.fill") : "doc.text")
                                    .foregroundStyle(.tint)
                                Text(entry.name).lineLimit(1)
                                Spacer()
                            }.padding(.leading, CGFloat(min(6, entry.path.count - 2)) * 10)
                                .padding(.horizontal).frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(entry.name)
                            .accessibilityValue(entry.folder ? (model.tree[entry.path] == nil ? "Collapsed folder" : "Expanded folder") : "")
                            .accessibilityAddTraits(selected?.path == entry.path ? .isSelected : [])
                            .background(selected?.path == entry.path ? Color.accentColor.opacity(0.14) : Color.clear)
                    }
                }
            }
        }.background(Color(uiColor: .secondarySystemBackground))
    }

    private func beginSearch(_ mode: String) {
        replacementTask?.cancel()
        replacementReview = nil
        query = ""
        replacement = ""
        hits = []
        searchError = nil
        searchMode = mode
    }
    private var searchPanel: some View {
        NavigationStack {
            VStack {
                if searchMode != "Local History" {
                    TextField(searchMode == "Go to Line" ? "Line number" : "Search", text: $query)
                        .textFieldStyle(.roundedBorder).padding(.horizontal)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(searchMode == "Go to Line" ? .go : .search)
                        .onSubmit { if searchMode == "Go to Line" { goToLine() } }
                }
                if searchMode == "Local History", let file = model.file {
                    if versions.isEmpty { Text("No earlier saved versions") }
                    List(versions, id: \.self) { url in
                        let millis = Double(url.lastPathComponent.split(separator: "-").last ?? "") ?? 0
                        Button(Date(timeIntervalSince1970: millis / 1000).formatted(date: .abbreviated, time: .standard)) {
                            model.run { try await model.restoreVersion(url, path: file); searchMode = nil }
                        }
                    }
                } else if searchMode == "Go to Line" {
                    Button("Go") { goToLine() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(Int(query) == nil)
                } else if searchMode == "Command Palette" {
                    let commands = ["Quick Open", "Project Search"] + (model.file == nil ? [] : ["Find in File", "Go to Line", "Save", "Toggle Comment", "Matching Delimiter"] + (model.buffers[model.file ?? []]?.large == true ? [] : ["Fold / Unfold", "Add Cursor", "Clear Extra Cursors"]))
                    List(commands.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }, id: \.self) { command in
                        Button(command) {
                            switch command {
                            case "Save": searchMode = nil; model.run { try await model.save() }
                            case "Add Cursor", "Clear Extra Cursors", "Toggle Comment", "Matching Delimiter", "Fold / Unfold":
                                searchMode = nil
                                editorCommand(command)
                            default: beginSearch(command)
                            }
                        }
                    }
                } else if searchMode == "Find in File" {
                    TextField("Replace with", text: $replacement).textFieldStyle(.roundedBorder).padding(.horizontal)
                    Button("Find Next") { findNext(replace: false) }.disabled(query.isEmpty)
                    Button("Replace Next") { findNext(replace: true) }.disabled(query.isEmpty)
                    Button("Replace All…") { reviewReplacement() }
                        .disabled(query.isEmpty || query.utf8.elementsEqual(replacement.utf8) || replacementTask != nil)
                    if replacementTask != nil { ProgressView("Finding literal matches…") }
                } else {
                    if searching { ProgressView() }
                    Text("Up to 200 results · 10,000 paths · saved files").font(.caption).foregroundStyle(.secondary)
                    List(hits) { hit in
                        Button {
                            searchMode = nil
                            if let filename = hit.path.last, PreviewKind.opensFromExplorer(filename) {
                                openPreview(hit.path)
                                return
                            }
                            switchFile(to: hit.path) {
                                try await model.load(hit.path)
                                previewExplorer = false
                                if let line = hit.line {
                                    let ns = model.text as NSString
                                    var offset = 0
                                    if line > 1 {
                                        for _ in 1..<line where offset < ns.length {
                                            offset = NSMaxRange(ns.lineRange(for: NSRange(location: offset, length: 0)))
                                        }
                                    }
                                    model.select(hit.path, range: NSRange(location: offset, length: 0))
                                }
                                compactExplorer = false
                            }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(hit.path.dropFirst().joined(separator: "/")).lineLimit(1)
                                if let line = hit.line { Text("\(line): \(hit.preview)").font(.caption).lineLimit(2) }
                            }
                        }
                    }
                }
                if let searchError { Text(searchError).foregroundStyle(.secondary).padding() }
                Spacer(minLength: 0)
            }
            .navigationTitle(searchMode ?? "Search")
            .toolbar { Button("Done") { searchMode = nil } }
            .confirmationDialog("Replace all matches in this file?", isPresented: Binding(
                get: { replacementReview != nil }, set: { if !$0 { replacementReview = nil } }
            ), titleVisibility: .visible, presenting: replacementReview) { review in
                Button("Replace \(review.change.count) Matches") {
                    guard model.file == review.path, model.text.utf8.elementsEqual(review.change.original.utf8) else {
                        searchError = "The source changed. Review the replacement again."
                        return
                    }
                    NotificationCenter.default.post(name: SourceEditor.command, object: review.change)
                    searchMode = nil
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text(verbatim: $0.path.dropFirst().joined(separator: "/")) }
            .onDisappear { replacementTask?.cancel(); replacementReview = nil }
            .task(id: (searchMode ?? "") + ":" + query) {
                guard let mode = searchMode, ["Quick Open", "Project Search"].contains(mode) else { return }
                searching = true
                do {
                    try await Task.sleep(nanoseconds: 250_000_000)
                    let result = try await model.search(query, content: mode == "Project Search")
                    try Task.checkCancellation()
                    hits = result
                    searchError = nil
                    searching = false
                } catch is CancellationError {
                } catch {
                    searchError = error.localizedDescription
                    searching = false
                }
            }
        }
    }
    private func editorCommand(_ command: String) {
        NotificationCenter.default.post(name: SourceEditor.command, object: command)
    }

    private func goToLine() {
        guard let path = model.file, let number = Int(query), number > 0 else { searchError = "Enter a positive line number."; return }
        let source = model.text as NSString
        var offset = 0
        var line = 1
        while line < number, offset < source.length {
            var end = 0, contents = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: offset, length: 0))
            guard end > contents else { break }
            offset = end
            line += 1
        }
        guard line == number else { searchError = "Line exceeds the file length."; return }
        editorCommand("Unfold")
        model.select(path, range: NSRange(location: offset, length: 0))
        compactExplorer = false
        searchMode = nil
    }

    private func findNext(replace: Bool) {
        guard let path = model.file, let buffer = model.buffers[path], !query.isEmpty else { return }
        let ns = buffer.text as NSString
        let start = min(ns.length, NSMaxRange(buffer.selection))
        var match = ns.range(of: query, options: [.literal], range: NSRange(location: start, length: ns.length - start))
        if match.location == NSNotFound { match = ns.range(of: query, options: [.literal]) }
        guard match.location != NSNotFound else { searchError = "No matches"; return }
        if replace {
            model.edit(path, text: ns.replacingCharacters(in: match, with: replacement))
            match.length = (replacement as NSString).length
        }
        model.select(path, range: match)
        searchMode = nil
    }

    private func reviewReplacement() {
        guard replacementTask == nil, let file = model.file, let buffer = model.buffers[file] else { return }
        let needle = query, value = replacement, source = buffer.text
        let worker = Task.detached(priority: .userInitiated) {
            try LiteralReplacement.prepare(in: source, matching: needle, with: value, byteLimit: ProjectDisk.limit)
        }
        searchError = nil
        replacementTask = Task {
            defer { replacementTask = nil }
            do {
                let change = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard searchMode == "Find in File", query == needle, replacement == value, model.file == file else { return }
                if let change { replacementReview = ReplacementReview(path: file, change: change) }
                else { searchError = "No matches" }
            } catch is CancellationError {
            } catch { searchError = error.localizedDescription }
        }
    }
    private func pane(_ path: [String], primary: Bool) -> some View {
        let buffer = model.buffers[path]
        let completion = buffer?.large == true
            ? (NSRange(location: 0, length: 0), [String]())
            : CodeLex.completions(buffer?.text ?? "", filename: path.last ?? "", selection: buffer?.selection ?? NSRange(location: 0, length: 0))
        return VStack(alignment: .leading, spacing: 0) {
            if !primary {
                HStack {
                    Text(path.dropFirst().joined(separator: "/")).font(.caption.monospaced()).lineLimit(1)
                    Spacer()
                    Button { setSplit(nil) } label: { Image(systemName: "xmark") }.accessibilityLabel("Close split")
                }.padding(8)
            }
            SourceEditor(symbols: symbols, text: buffer?.text ?? "",
                         selection: buffer?.selection ?? NSRange(location: 0, length: 0),
                         revision: buffer?.revision ?? 0,
                         onEdit: { model.nativeEdit(path, text: $0, range: $1, length: $2) },
                         onSelect: { model.select(path, range: $0, native: true) },
                         size: size, filename: path.last ?? "", theme: theme, primary: primary, notify: { model.error = $0 }).id(path)
            if primary && path.last?.hasSuffix(".rs") == true {
                AnalysisBar(analysis: model.analysis, canStart: buffer?.large == false) {
                    dismissKeyboard()
                    rustTools = true
                } setup: {
                    dismissKeyboard()
                    servers = true
                }
            }
            if !completion.1.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(completion.1, id: \.self) { word in
                            Button(word) {
                                guard let current = model.buffers[path] else { return }
                                let suggestion = CodeLex.completions(current.text, filename: path.last ?? "", selection: current.selection)
                                guard suggestion.1.contains(word) else { return }
                                let ns = current.text as NSString
                                model.edit(path, text: ns.replacingCharacters(in: suggestion.0, with: word))
                                model.select(path, range: NSRange(location: suggestion.0.location + (word as NSString).length, length: 0))
                            }.buttonStyle(.bordered)
                        }
                    }.padding(4)
                }
            }
        }
    }
    private var editor: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !model.tabs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(model.tabs, id: \.self) { path in
                            HStack(spacing: 5) {
                                Button {
                                    switchFile(to: path) { model.activate(path) }
                                } label: {
                                    Text((model.buffers[path]?.dirty == true ? "• " : "") + (path.last ?? "")).lineLimit(1)
                                }.accessibilityLabel("Open tab \(path.last ?? "")")
                                Button { closeTab(path) } label: {
                                    Image(systemName: "xmark").font(.caption)
                                }.accessibilityLabel("Close tab \(path.last ?? "")")
                            }.padding(8)
                            .background(model.file == path ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08))
                        }
                    }.padding(4)
                }
                Divider()
            }
            if let file = model.file {
                HStack {
                    Text(file.dropFirst().joined(separator: " / ")).font(.subheadline.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let filename = file.last, PreviewKind(filename: filename) != nil {
                        Button { openPreview(file) } label: {
                            Image(systemName: "eye").frame(minWidth: 32, minHeight: 44)
                        }.accessibilityLabel("Open Preview")
                    }
                    Button("Save") { model.run { try await model.save() } }.keyboardShortcut("s")
                    Menu {
                        Button("Undo") { editorCommand("Undo") }
                        Button("Redo") { editorCommand("Redo") }
                        Button("Find / Replace") { beginSearch("Find in File") }.keyboardShortcut("f")
                        Button("Go to Line") { beginSearch("Go to Line") }.keyboardShortcut("l")
                        Button("Add Cursor") { editorCommand("Add Cursor") }.disabled(model.buffers[file]?.large == true)
                        Button("Clear Extra Cursors") { editorCommand("Clear Extra Cursors") }
                        if file.last?.lowercased().hasSuffix(".json") == true {
                            Button("Format JSON") { editorCommand("Format JSON") }
                        }
                        Button("Matching Delimiter") { editorCommand("Matching Delimiter") }
                        Button("Toggle Comment") { editorCommand("Toggle Comment") }.keyboardShortcut("/")
                        Button("Fold / Unfold") { editorCommand("Fold / Unfold") }.disabled(model.buffers[file]?.large == true)
                        Button("Close Tab") { closeTab(file) }.keyboardShortcut("w")
                        Button("Restore Earlier Version") { model.run { versions = try await model.history(file); beginSearch("Local History") } }
                        Button("Reload from Disk") { discarding = true }
                        if model.autosaveEnabled && model.anyDirty { Button("Close Without Saving", role: .destructive) { closing = true } }
                        if width != .compact {
                            if model.secondary != nil { Button("Close Split") { setSplit(nil) } }
                            ForEach(model.tabs.filter { $0 != file }, id: \.self) { path in
                                Button("Split: \(path.last ?? "")") { setSplit(path) }
                            }
                        }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                    .accessibilityLabel("File options")
                }.padding()
                Divider()
                HStack(spacing: 0) {
                    pane(file, primary: true).frame(maxWidth: .infinity)
                    if width != .compact, let secondary = model.secondary, secondary != file {
                        Divider()
                        pane(secondary, primary: false).frame(maxWidth: .infinity)
                    }
                }
                Divider()
                HStack {
                    Text(model.anyDirty ? "Unsaved changes" : "Saved")
                    Spacer()
                    Text("UTF-8 · " + ((file.last ?? "") as NSString).pathExtension.uppercased())
                }.font(.caption.monospaced()).padding(8).background(.bar)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Select a file").font(.title3.bold())
                    if let project = model.project { Button("New File") { prompt(.create([project], false)) } }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
