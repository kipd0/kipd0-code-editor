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

private enum WorkbenchActivity: String, CaseIterable {
    case explorer = "Explorer", search = "Search", git = "Source Control"
    case development = "Development Tools", github = "GitHub", settings = "Settings"

    var icon: String {
        switch self {
        case .explorer: return "doc.on.doc"
        case .search: return "magnifyingglass"
        case .git: return "point.topleft.down.curvedto.point.bottomright.up"
        case .development: return "terminal"
        case .github: return "chevron.left.forwardslash.chevron.right"
        case .settings: return "gearshape"
        }
    }
}

private enum WorkbenchDockTab: String, CaseIterable {
    case problems = "Problems", terminal = "Terminal", build = "Build Output", sync = "Sync"
}

private enum ToolbarSearchMode: String {
    case files = "Search project files", commands = "Filter commands"
}

private enum WorkbenchCommand: String, CaseIterable {
    case quickOpen, projectSearch, toggleZen, find, goToLine, save
    case comment, delimiter, fold, addCursor, clearCursors

    var title: String {
        switch self {
        case .quickOpen: return "Quick Open"
        case .projectSearch: return "Project Search"
        case .toggleZen: return "Toggle Zen Mode"
        case .find: return "Find in File"
        case .goToLine: return "Go to Line"
        case .save: return "Save"
        case .comment: return "Toggle Comment"
        case .delimiter: return "Matching Delimiter"
        case .fold: return "Fold / Unfold"
        case .addCursor: return "Add Cursor"
        case .clearCursors: return "Clear Extra Cursors"
        }
    }
}

private struct ToolbarSearchAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct SearchDismissArea: Shape {
    let field: CGRect

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addRect(field)
        return path
    }
}

private struct ToolbarSearchField: UIViewRepresentable {
    @Binding var query: String
    let mode: ToolbarSearchMode?
    let palette: WorkbenchPalette
    let activate: () -> Void
    let dismiss: () -> Void
    let move: (Int) -> Void
    let submit: () -> Void

    final class Field: UITextField {
        var move: ((Int) -> Void)?
        var dismiss: (() -> Void)?

        override var keyCommands: [UIKeyCommand]? {
            let commands = [
                UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(up)),
                UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(down)),
                UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))
            ]
            commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
            return commands
        }

        @objc private func up() { if markedTextRange == nil { move?(-1) } }
        @objc private func down() { if markedTextRange == nil { move?(1) } }
        @objc private func escape() { dismiss?() }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: ToolbarSearchField
        init(_ parent: ToolbarSearchField) { self.parent = parent }

        @objc func changed(_ field: UITextField) { parent.query = field.text ?? "" }
        func textFieldDidBeginEditing(_ textField: UITextField) { parent.activate() }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if textField.markedTextRange == nil { parent.submit() }
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.font = .preferredFont(forTextStyle: .subheadline)
        field.adjustsFontForContentSizeCategory = true
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .go
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        let coordinator = context.coordinator
        let previousMode = coordinator.parent.mode
        coordinator.parent = self
        if field.text != query && field.markedTextRange == nil { field.text = query }
        let placeholder = (mode ?? .files).rawValue
        field.attributedPlaceholder = NSAttributedString(string: placeholder,
            attributes: [.foregroundColor: palette.uiColor(\.secondary)])
        field.accessibilityLabel = placeholder
        field.textColor = palette.uiColor(\.primary)
        field.tintColor = palette.uiColor(\.accent)
        field.move = move
        field.dismiss = dismiss
        if previousMode != mode || (mode != nil && field.window == nil) {
            DispatchQueue.main.async { [weak field, weak coordinator] in
                guard let field, let coordinator, coordinator.parent.mode == mode else { return }
                if mode != nil { field.becomeFirstResponder() }
                else { field.resignFirstResponder() }
            }
        }
    }
}

struct WorkbenchView: View {
    @StateObject private var model = Workspace()
    @Environment(\.workbenchPalette) private var palette
    @AppStorage("codingSymbols") private var symbols = "{ ( [ : ="
    @AppStorage("fontSize") private var size = 15.0
    @State private var searchMode: String?
    @State private var query = ""
    @State private var replacement = ""
    @State private var toolbarSearchMode: ToolbarSearchMode?
    @State private var toolbarQuery = ""
    @State private var fileMatches: [SearchHit] = []
    @State private var fileSearchPending = false
    @State private var fileSearchError: String?
    @State private var selectedMatch = 0
    @AppStorage("workbench.pinnedCommands") private var pinnedCommands = ""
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
    @StateObject private var terminals = WorkbenchTerminals()
    @AppStorage(WorkbenchLayout.dockRatioKey) private var dockRatio = Double(WorkbenchLayout.defaultDockRatio)
    @AppStorage(WorkbenchLayout.dockPlacementKey) private var dockPlacement = PanePlacement.bottom
    @AppStorage(WorkbenchLayout.sideDockRatioKey) private var sideDockRatio = Double(WorkbenchLayout.defaultSideDockRatio)
    @AppStorage(WorkbenchLayout.splitPlacementKey) private var splitPlacement = PanePlacement.right
    @AppStorage(WorkbenchLayout.sideSplitRatioKey) private var sideSplitRatio = Double(WorkbenchLayout.defaultSplitRatio)
    @AppStorage(WorkbenchLayout.bottomSplitRatioKey) private var bottomSplitRatio = Double(WorkbenchLayout.defaultSplitRatio)
    @GestureState private var splitDrag: CGFloat = 0
    @State private var terminalFullscreen = false
    @AppStorage("workbench.dockTab") private var dockTab = WorkbenchDockTab.terminal
    @AppStorage("workbench.dockVisibility") private var dockVisibility = ""
    @GestureState private var dockDrag: CGFloat = 0
    @State private var configuredServers: [Server] = []
    @State private var selectedServer: Server?
    @State private var remotePanelID = UUID()
    @State private var buildLocations: [BuildLocation] = []
    @State private var syncStatus: String?
    @State private var settings = false
    @State private var openServersAfterSettings = false
    @AppStorage("workbench.zenMode") private var zenMode = false
    @ScaledMetric(relativeTo: .caption2) private var statusHeight: CGFloat = 26
    @AppStorage(WorkbenchLayout.navigatorWidthKey) private var explorerWidth = Double(WorkbenchLayout.defaultNavigatorWidth)
    @AppStorage("workbench.sidebar") private var sidebar = true
    @State private var navigator: WorkbenchActivity = .explorer
    @State private var gitInitialized: Bool?
    @State private var gitBranch: String?
    @State private var gitChanges: [GitEntry] = []
    @State private var gitMarkers: [String: Int32] = [:]
    @State private var gitRefresh = 0
    @State private var gitError: String?
    @State private var cursor: Cursor?
    @State private var focusedEditor: [String]?
    @State private var editingSource: [String]?
    @State private var visibleSplit: PanePlacement?
    @State private var editorActions: [[String]: SourceEditor.ActionState] = [:]
    @State private var rustSetup = false
    @State private var manageAfterRustSetup = false
    private struct Cursor: Equatable {
        let path: [String]
        let line: Int
        let column: Int
    }
    @GestureState private var resizing: CGFloat = 0
    @State private var previewPath: [String]?
    @State private var previewFullscreen = false
    @State private var previewExplorer = false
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
        leaving(model.secondary.flatMap { $0 == path ? nil : [$0] } ?? []) {
            model.secondary = path
            if path != nil { compactExplorer = false }
        }
    }
    private func closeTab(_ path: [String]) {
        leaving([path]) { try await model.closeTab(path) }
    }

    private func openPreview(_ path: [String]) {
        previewPath = path
        previewExplorer = false
        compactExplorer = false
        dismissKeyboard()
    }

    private func closePreview() {
        previewPath = nil
        previewFullscreen = false
        previewExplorer = false
    }

    private func toggleExplorer(wide: Bool, forceDrawer: Bool = false) {
        if forceDrawer {
            navigator = .explorer
            compactExplorer.toggle()
            return
        }
        if navigator != .explorer {
            navigator = .explorer
            if wide { sidebar = true } else { compactExplorer = true }
        } else if previewPath != nil {
            previewFullscreen = false
            previewExplorer.toggle()
        } else if wide {
            sidebar.toggle()
        } else {
            compactExplorer.toggle()
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            VStack(spacing: 0) {
                if model.project == nil || (!zenMode && !terminalFullscreen) {
                    toolbar(width: width).disabled(model.busy)
                    divider
                } else if toolbarSearchMode != nil {
                    toolbarSearch
                        .frame(maxWidth: 380)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .background(palette.toolbar)
                    divider
                }
                if let project = model.project {
                    projectWorkbench(project).accessibilityHidden(toolbarSearchMode != nil)
                    if !zenMode && !terminalFullscreen { statusBar }
                } else {
                    library.disabled(model.busy)
                }
            }
        }
        .overlayPreferenceValue(ToolbarSearchAnchor.self) { anchor in
            if toolbarSearchMode != nil, let anchor {
                GeometryReader { proxy in
                    toolbarResults(at: proxy[anchor], size: proxy.size)
                }
            }
        }
        .task(id: toolbarSearchMode == .files ? toolbarQuery : nil) {
            guard toolbarSearchMode == .files else { return }
            let query = toolbarQuery
            do {
                try await Task.sleep(nanoseconds: 180_000_000)
                let matches = try await model.search(query, content: false)
                try Task.checkCancellation()
                guard toolbarSearchMode == .files, toolbarQuery == query else { return }
                fileMatches = matches
                fileSearchPending = false
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                fileSearchError = error.localizedDescription
                fileSearchPending = false
            }
        }
        .onChange(of: toolbarQuery) { _ in
            selectedMatch = 0
            fileMatches = []
            fileSearchError = nil
            fileSearchPending = toolbarSearchMode == .files
        }
        .background { palette.editor.ignoresSafeArea() }
        .foregroundStyle(palette.primary)
        .task { model.run { try await model.start() } }
        .onChange(of: model.project) { project in
            terminalFullscreen = false
            closeToolbarSearch()
            rustSetup = false
            terminals.activate(project)
            if let project {
                let data = UserDefaults.standard.data(forKey: WorkbenchServerProfiles.key(project)) ?? Data()
                updateServerProfiles(WorkbenchServerProfiles.decode(data), project: project)
            } else {
                configuredServers = []
                updateServer(nil)
            }
            closePreview()
            navigator = .explorer
            gitInitialized = nil
            gitBranch = nil
            gitChanges = []
            gitMarkers = [:]
            gitError = nil
            cursor = nil
            focusedEditor = nil
            editingSource = nil
            editorActions = [:]
        }
        .task(id: model.project.map { "\($0)/\(gitRefresh)" }) { await refreshGit() }
        .onReceive(model.workingTreeChanges) { gitRefresh += 1 }
        .onChange(of: phase) { phase in
            if phase == .active {
                model.analysis.enterForeground()
                gitRefresh += 1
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
        .onChange(of: model.file) { _ in
            focusedEditor = nil
            editingSource = nil
        }
        .onChange(of: model.tabs) { tabs in editorActions = editorActions.filter { tabs.contains($0.key) } }
        .sheet(isPresented: $rustTools) {
            AnalysisPanel(analysis: model.analysis, reconnectServer: selectedServer)
        }
        .sheet(isPresented: $rustSetup, onDismiss: {
            if manageAfterRustSetup {
                manageAfterRustSetup = false
                servers = model.project != nil
            }
        }) { rustSetupSheet }
        .sheet(isPresented: $github) { GitHubDashboard(workspace: model) }
        .sheet(item: $gitSelection) { GitPanel(workspace: model, selection: $0) }
        .sheet(isPresented: $servers) {
            if let project = model.project {
                ServerManager(project: project, workspace: model, canOpenTerminal: terminals.canOpen,
                              openTerminal: { server, secret in
                    terminals.activate(project)
                    terminals.open(server, secret: secret)
                    revealDock(.terminal)
                    servers = false
                }) {
                    revealEditor()
                    servers = false
                }
            }
        }
        .sheet(isPresented: $settings, onDismiss: {
            if openServersAfterSettings {
                openServersAfterSettings = false
                servers = model.project != nil
            }
        }) {
            Preferences(workspace: model, openConnections: { openServersAfterSettings = true })
        }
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

    private var divider: some View {
        Rectangle().fill(palette.separator).frame(height: 1).accessibilityHidden(true)
    }

    private func chromeIcon(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.secondary)
        .accessibilityLabel(title)
        .help(title)
    }

    private func toolbar(width: CGFloat) -> some View {
        let wide = width >= 620
        let detailed = width >= 850
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                if let project = model.project {
                    chromeIcon("Toggle explorer", "sidebar.left") {
                        toggleExplorer(wide: wide, forceDrawer: splitNeedsNavigatorDrawer(width: width))
                    }
                        .keyboardShortcut("b")
                    if detailed {
                        Text("kipd0").font(.headline).fixedSize()
                        Text("/").foregroundStyle(palette.secondary).padding(.horizontal, 8)
                    }
                    Button {
                        leaving(model.tabs) { try await model.close(); selection = nil }
                    } label: {
                        HStack(spacing: 6) {
                            Text(model.externalNames[project] ?? project).font(.subheadline.weight(.semibold))
                                .lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.secondary)
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Projects")
                    .accessibilityValue(model.externalNames[project] ?? project)
                    .help("Switch project")
                    .frame(maxWidth: detailed ? 175 : wide ? 120 : nil, alignment: .leading)
                    .layoutPriority(1)
                    Spacer(minLength: 6)
                    if wide {
                        toolbarSearch.frame(minWidth: 160, maxWidth: 300)
                        Spacer(minLength: 6)
                    }
                    if model.busy { ProgressView().controlSize(.small).padding(.horizontal, 5) }
                    if wide { connectionControl }
                    else { compactDevelopmentButton }
                    chromeIcon("Command Palette", "command") { beginSearch("Command Palette") }
                        .keyboardShortcut("p", modifiers: [.command, .shift])
                    splitAndPreviewMenu(width: width)
                    workspaceMenu(wide: wide)
                } else {
                    Text("kipd0").font(.headline).padding(.leading, 16)
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                    chromeIcon("Settings", "gearshape") { settings = true }
                }
            }
            if model.project != nil && !wide { toolbarSearch.padding(.horizontal, 12) }
        }
        .padding(.trailing, 4)
        .frame(minHeight: 48)
        .background { palette.toolbar.ignoresSafeArea(edges: .top) }
    }

    private var connectionControl: some View {
        Menu {
            serverChoices
            if configuredServers.isEmpty {
                Text("Add a profile in Development Tools → Servers.")
            }
        } label: {
            let label = selectedServer?.label
            let connected = selectedServer != nil && terminals.connectedServer == selectedServer
            HStack(spacing: 6) {
                Image(systemName: connected ? "circle.fill" : "circle")
                    .font(.system(size: 7, weight: .semibold))
                    .foregroundStyle(connected ? palette.success : palette.secondary)
                Text(label ?? "Servers").font(.caption).lineLimit(1)
            }
            .padding(.horizontal, 8).frame(minWidth: 44, maxWidth: 105, minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityLabel("Workspace server")
            .accessibilityValue((label ?? "No server selected") + (connected ? ", SSH terminal connected" : ""))
        }
        .foregroundStyle(palette.secondary)
    }

    @ViewBuilder
    private var serverChoices: some View {
        if !configuredServers.isEmpty {
            Section("Workspace SSH server") {
                ForEach(configuredServers) { server in
                    Button {
                        selectServer(server)
                    } label: {
                        Label(server.label, systemImage: selectedServer == server ? "checkmark.circle.fill" : "server.rack")
                    }
                }
            }
        }
    }

    private var compactDevelopmentButton: some View {
        chromeIcon("Development Tools", "terminal") {
            if dockIsOpen(wide: false) && !compactExplorer && !previewExplorer { hideDock() }
            else { revealDock(dockTab) }
        }
            .accessibilityValue(dockIsOpen(wide: false) ? "Shown" : "Hidden")
    }

    private func workspaceMenu(wide: Bool) -> some View {
        Menu {
            Button("Project Search") { beginSearch("Project Search") }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            if !wide {
                Button("Source Control") { showSourceControl(wide: false) }
                Button("GitHub") { github = true }
                Button("Settings") { settings = true }
            }
            Button("Rust language tools") { rustTools = true }
            Button("Enter Zen Mode") { zenMode = true }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44).contentShape(Rectangle()).foregroundStyle(palette.secondary)
        }
        .accessibilityLabel("Workspace tools")
    }

    private func splitAndPreviewMenu(width: CGFloat) -> some View {
        Menu {
            if let file = model.file, let name = file.last, PreviewKind(filename: name) != nil {
                Button("Open Preview") { openPreview(file) }
            }
            if previewPath != nil { Button("Close Preview", action: closePreview) }
            splitActions(available: width >= 620 && previewPath == nil)
        } label: {
            Image(systemName: "rectangle.split.2x1").font(.system(size: 17))
                .frame(width: 44, height: 44).contentShape(Rectangle()).foregroundStyle(palette.secondary)
        }
        .accessibilityLabel("Split and preview")
        .help("Split and preview")
        .disabled(previewPath == nil && model.tabs.count < 2 &&
                  model.file?.last.flatMap { PreviewKind(filename: $0) } == nil)
    }

    private func showSourceControl(wide: Bool) {
        navigator = .git
        if previewPath != nil { previewExplorer = true }
        else if wide { sidebar = true }
        else { compactExplorer = true }
        gitRefresh += 1
    }

    private func activityRail(wide: Bool, navigatorDrawer: Bool, dockOpen: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(WorkbenchActivity.allCases, id: \.self) { activity in
                let navigatorVisible = navigatorDrawer ? compactExplorer : (previewPath == nil ? sidebar : previewExplorer)
                let selected = (navigator == activity && navigatorVisible) ||
                    (dockOpen && activity == .development)
                Button {
                    switch activity {
                    case .explorer: toggleExplorer(wide: wide, forceDrawer: navigatorDrawer)
                    case .search: beginSearch("Project Search")
                    case .git: showSourceControl(wide: wide && !navigatorDrawer)
                    case .development:
                        if dockOpen { hideDock() } else { revealDock(dockTab) }
                    case .github: github = true
                    case .settings: settings = true
                    }
                } label: {
                    Image(systemName: activity.icon)
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 37, height: 36)
                        .foregroundStyle(selected ? palette.primary : palette.secondary)
                        .background(selected ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .frame(width: WorkbenchLayout.railWidth, height: 44)
                        .contentShape(Rectangle())
                        .overlay(alignment: .leading) {
                            if selected { RoundedRectangle(cornerRadius: 1).fill(palette.accent).frame(width: 3, height: 36) }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(activity.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(activity.rawValue)
            }
        }
        .padding(.vertical, 6)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func splitNeedsNavigatorDrawer(width: CGFloat) -> Bool {
        guard !zenMode, previewPath == nil, width >= 620 else { return false }
        let navigatorWidth = WorkbenchLayout.navigatorWidth(explorerWidth + resizing, availableWidth: width)
        let withoutRail = width - WorkbenchLayout.railWidth
        let sideDock = dockPlacement == .right && dockIsOpen(wide: true) &&
            WorkbenchLayout.sideDockWidth(sideDockRatio, availableWidth: withoutRail - WorkbenchLayout.resizeHandle) > 0
        var minimum = WorkbenchLayout.editorMinimum
        if model.secondary != nil && splitPlacement == .right {
            minimum = 2 * WorkbenchLayout.splitPaneWidth + WorkbenchLayout.resizeHandle
        }
        if sideDock { minimum += WorkbenchLayout.sideDockMinimum + WorkbenchLayout.resizeHandle }
        return (sideDock || model.secondary != nil) && withoutRail - navigatorWidth < minimum
    }

    private func projectWorkbench(_ project: String) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let wide = width >= 620
            let rail = wide && !zenMode && !terminalFullscreen
            let path = (zenMode ? nil : previewPath).flatMap { $0.first == project ? $0 : nil }
            let navigatorWidth = WorkbenchLayout.navigatorWidth(explorerWidth + resizing, availableWidth: width)
            let needsDrawer = splitNeedsNavigatorDrawer(width: width)
            let inline = rail && sidebar && path == nil && navigatorWidth > 0 && !needsDrawer
            let drawer = !terminalFullscreen && !zenMode && (path == nil ? (!wide || needsDrawer) && compactExplorer : previewExplorer)
            let workspaceWidth = width - (rail ? WorkbenchLayout.railWidth : 0) - (inline ? navigatorWidth : 0)
            let dockRequested = !zenMode && dockIsOpen(wide: wide) && !drawer
            let handle = WorkbenchLayout.resizeHandle
            let sideWidth = WorkbenchLayout.sideDockWidth(sideDockRatio, availableWidth: workspaceWidth - handle)
            let bottomHeight = WorkbenchLayout.dockHeight(dockRatio, availableHeight: height - handle)
            let placement: PanePlacement? = terminalFullscreen ? nil : (wide && dockPlacement == .right && sideWidth > 0 && height >= 220
                ? .right : wide && bottomHeight >= 132 ? .bottom : nil)
            let editorWidthWithDock = workspaceWidth - (placement == .right ? sideWidth + handle : 0)
            let dockOpen = terminalFullscreen || (dockRequested && !(wide && placement == nil && editingSource != nil) &&
                (path == nil || dockVisibility == "shown" || (!previewFullscreen && editorWidthWithDock >= 752)))
            let dockAvailable = (placement == .right ? workspaceWidth : height) - handle
            let preferredExtent = placement == .right ? sideWidth : bottomHeight
            let extent = placement.map {
                dockExtent(preferredExtent - dockDrag, available: dockAvailable, placement: $0)
            } ?? 0
            let side = dockOpen && placement == .right
            let bottom = dockOpen && placement == .bottom
            let editorWidth = side ? workspaceWidth - extent - handle : workspaceWidth
            let editorHeight = bottom ? height - extent - handle : height
            let canSplitPreview = editorWidth >= 752
            let fullPreview = path != nil && (previewFullscreen || !canSplitPreview)
            let previewWidth = fullPreview ? editorWidth : editorWidth * 0.46
            let overlayDock = dockOpen && placement == nil
            HStack(spacing: 0) {
                if rail {
                    ScrollView(showsIndicators: false) {
                        activityRail(wide: wide, navigatorDrawer: needsDrawer, dockOpen: dockOpen)
                    }
                        .disabled(model.busy)
                        .frame(width: WorkbenchLayout.railWidth)
                        .background(palette.activity)
                    if inline {
                        navigatorContent(project)
                            .disabled(model.busy)
                            .frame(width: navigatorWidth)
                            .overlay(alignment: .trailing) { explorerDivider(width: width) }
                            .zIndex(1)
                    }
                }
                editor(wide: wide, width: editorWidth, height: editorHeight, previewing: path != nil)
                    .disabled(model.busy)
                    .padding(.trailing, path == nil || fullPreview ? 0 : previewWidth)
                    .accessibilityHidden(drawer || fullPreview || overlayDock)
                    .overlay(alignment: .trailing) {
                        if let path {
                            PreviewPane(workspace: model, path: path, splitAvailable: canSplitPreview, fullscreen: fullPreview) {
                                previewFullscreen.toggle()
                                if previewFullscreen { dismissKeyboard() }
                            } close: { closePreview() }
                            .id(path)
                            .frame(width: previewWidth)
                            .overlay(alignment: .leading) {
                                if !fullPreview { Rectangle().fill(palette.separator).frame(width: 1) }
                            }
                            .accessibilityHidden(drawer || overlayDock)
                        }
                    }
                    .padding(.trailing, side ? extent + handle : 0)
                    .padding(.bottom, bottom ? extent + handle : 0)
                    .overlay(alignment: side ? .trailing : .bottom) {
                        developmentDock(project, visible: dockOpen, width: side ? extent : workspaceWidth, wide: wide)
                            .frame(width: side ? extent : workspaceWidth, height: bottom ? extent : height)
                            .clipped()
                            .modifier(PaneVisibility(visible: dockOpen))
                    }
                    .overlay(alignment: side ? .trailing : .bottom) {
                        if dockOpen, let placement {
                            paneHandle(placement, label: side ? "Panel width" : "Panel height", drag: $dockDrag) { delta in
                                let fraction = dockExtent(preferredExtent + delta, available: dockAvailable,
                                                          placement: placement) / dockAvailable
                                if placement == .right { sideDockRatio = fraction }
                                else { dockRatio = fraction }
                            }
                            .padding(.trailing, side ? extent : 0)
                            .padding(.bottom, bottom ? extent : 0)
                        }
                    }
                    .overlay(alignment: .leading) {
                        if drawer {
                            palette.editor.opacity(0.58).onTapGesture { compactExplorer = false; previewExplorer = false }
                                .accessibilityHidden(true)
                            navigatorContent(project)
                                .disabled(model.busy)
                                .frame(width: wide ? min(width * 0.42, 330) : width)
                                .overlay(alignment: .trailing) {
                                    Rectangle().fill(palette.separator).frame(width: 1)
                                }
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            WorkbenchServerProfiles(project: project, update: { profiles in
                updateServerProfiles(profiles, project: project)
            }).id(project)
        }
    }

    private func updateServerProfiles(_ profiles: [Server], project: String) {
        guard model.project == project else { return }
        terminals.activate(project)
        terminals.reconcile(profiles)
        if configuredServers != profiles { configuredServers = profiles }
        let preferred = UserDefaults.standard.string(forKey: serverSelectionKey(project))
        if let preferred {
            updateServer(profiles.first { $0.id.uuidString == preferred })
        } else {
            updateServer(profiles.first)
        }
    }

    private func serverSelectionKey(_ project: String) -> String {
        "workbench.server." + project
    }

    private func selectServer(_ server: Server) {
        guard let project = model.project, configuredServers.contains(server) else { return }
        UserDefaults.standard.set(server.id.uuidString, forKey: serverSelectionKey(project))
        updateServer(server)
    }

    private func updateServer(_ server: Server?) {
        guard selectedServer != server else { return }
        remotePanelID = UUID()
        selectedServer = server
        buildLocations = []
        syncStatus = nil
    }

    private func dockIsOpen(wide: Bool) -> Bool {
        dockVisibility == "shown" || (dockVisibility.isEmpty && wide)
    }

    private func revealDock(_ tab: WorkbenchDockTab) {
        if tab != .terminal { terminalFullscreen = false }
        if dockTab != tab || editingSource != nil { dismissKeyboard() }
        dockTab = tab
        dockVisibility = "shown"
        compactExplorer = false
        previewExplorer = false
    }

    private func hideDock() {
        terminalFullscreen = false
        dismissKeyboard()
        dockVisibility = "hidden"
    }

    private func revealEditor() {
        compactExplorer = false
        previewExplorer = false
        if previewPath != nil { closePreview() }
        hideDock()
    }

    private func selectDockTab(_ tab: WorkbenchDockTab) {
        if tab != .terminal { terminalFullscreen = false }
        if dockTab != tab { dismissKeyboard() }
        dockTab = tab
    }

    private func developmentDock(_ project: String, visible: Bool, width: CGFloat, wide: Bool) -> some View {
        let inlineTerminalControls = width >= 615 && dockTab == .terminal
        return VStack(spacing: 0) {
            dockHeader(inlineTerminalControls: inlineTerminalControls, wide: wide)
            divider
            ZStack {
                if dockTab == .terminal && visible {
                    TerminalDock(workspace: model, project: project, terminals: terminals, servers: configuredServers,
                                 showsControls: !inlineTerminalControls) { servers = true }
                }
                if dockTab == .problems && visible {
                    AnalysisPanel(analysis: model.analysis, embedded: true, buildLocations: buildLocations,
                                  openBuildLocation: openBuildLocation, showEditor: revealEditor,
                                  setupAnalysis: openRustSetup, reconnectServer: selectedServer)
                }
                remotePanels(project, visible: visible)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.terminal)
    }

    private func dockHeader(inlineTerminalControls: Bool, wide: Bool) -> some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(WorkbenchDockTab.allCases, id: \.self) { tab in
                            Button { selectDockTab(tab) } label: {
                                Text(tab.rawValue.uppercased())
                                    .font(.caption2.weight(dockTab == tab ? .bold : .medium))
                                    .foregroundStyle(dockTab == tab ? palette.primary : palette.secondary)
                                    .padding(.horizontal, 11)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                    .overlay(alignment: .bottom) {
                                        if dockTab == tab { Rectangle().fill(palette.accent).frame(height: 2) }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(tab.rawValue)
                            .accessibilityAddTraits(dockTab == tab ? .isSelected : [])
                            .id(tab)
                        }
                    }
                }
                .onAppear { proxy.scrollTo(dockTab) }
                .onChange(of: dockTab) { proxy.scrollTo($0) }
            }
            if inlineTerminalControls {
                TerminalDockControls(terminals: terminals, servers: configuredServers) { servers = true }
                    .frame(maxWidth: 260)
            }
            Menu {
                serverChoices
                Button("Manage Servers…") { servers = true }
            } label: {
                Image(systemName: "server.rack")
                    .frame(width: 44, height: 44).contentShape(Rectangle()).foregroundStyle(palette.secondary)
            }
            .accessibilityLabel("Servers")
            .help("Select or manage servers")
            if wide && !terminalFullscreen {
                Menu {
                    Button { dockPlacement = .right } label: {
                        Label("Dock on Right", systemImage: dockPlacement == .right ? "checkmark" : "rectangle.righthalf.inset.filled")
                    }
                    Button { dockPlacement = .bottom } label: {
                        Label("Dock at Bottom", systemImage: dockPlacement == .bottom ? "checkmark" : "rectangle.bottomthird.inset.filled")
                    }
                } label: {
                    Image(systemName: "arrow.left.arrow.right.square")
                        .frame(width: 44, height: 44).contentShape(Rectangle()).foregroundStyle(palette.secondary)
                }
                .accessibilityLabel("Dock placement")
                .help("Move the development dock")
            }
            if terminalFullscreen {
                chromeIcon("Exit Fullscreen Terminal", "arrow.down.right.and.arrow.up.left") {
                    terminalFullscreen = false
                }
            } else {
                if dockTab == .terminal {
                    chromeIcon("Fullscreen Terminal", "arrow.up.left.and.arrow.down.right") {
                        closeToolbarSearch()
                        terminalFullscreen = true
                    }
                }
                chromeIcon("Hide Panel", "xmark", action: hideDock)
            }
        }.background(palette.terminal)
    }

    private func paneHandle(_ placement: PanePlacement, label: String, drag: GestureState<CGFloat>,
                            commit: @escaping (CGFloat) -> Void) -> some View {
        let side = placement == .right
        let thickness = WorkbenchLayout.resizeHandle
        return palette.editor
            .overlay {
                Rectangle().fill(palette.separator)
                    .frame(width: side ? 1 : nil, height: side ? nil : 1)
            }
            .overlay {
                Capsule().fill(palette.secondary)
                    .frame(width: side ? 3 : 40, height: side ? 40 : 3)
            }
            .frame(width: side ? thickness : nil, height: side ? nil : thickness)
            .contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace: .global)
                .updating(drag) { value, state, _ in state = side ? value.translation.width : value.translation.height }
                .onEnded { commit(side ? -$0.translation.width : -$0.translation.height) })
            .accessibilityLabel(label)
            .accessibilityHint("Adjust the size of the pane")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: commit(24)
                case .decrement: commit(-24)
                @unknown default: break
                }
            }
    }

    private func dockExtent(_ extent: CGFloat, available: CGFloat, placement: PanePlacement) -> CGFloat {
        guard available > 0 else { return 0 }
        if placement == .right { return WorkbenchLayout.sideDockWidth(extent / available, availableWidth: available) }
        return WorkbenchLayout.dockHeight(extent / available, availableHeight: available)
    }

    @ViewBuilder
    private func remotePanels(_ project: String, visible: Bool) -> some View {
        if let server = selectedServer {
            let id = remotePanelID
            ZStack {
                SyncPanel(workspace: model, project: project, server: server, secret: .constant(""),
                          builds: true, embedded: true,
                          onSyncStatus: { state in
                    guard model.project == project, remotePanelID == id else { return }
                    syncStatus = state
                }, onBuildLocations: { locations in
                    guard model.project == project, remotePanelID == id else { return }
                    buildLocations = locations
                }, openBuildLocation: openBuildLocation, showEditor: revealEditor)
                .modifier(PaneVisibility(visible: visible && dockTab == .build))
                SyncPanel(workspace: model, project: project, server: server, secret: .constant(""),
                          embedded: true, onSyncStatus: { state in
                    guard model.project == project, remotePanelID == id else { return }
                    syncStatus = state
                })
                .modifier(PaneVisibility(visible: visible && dockTab == .sync))
            }
            .id(id)
        } else if visible && (dockTab == .build || dockTab == .sync) {
            VStack(spacing: 4) {
                Text("Choose an SSH server for this workspace.").foregroundStyle(palette.secondary)
                Menu("Choose Server…") {
                    serverChoices
                    Button("Manage Servers…") { servers = true }
                }.frame(minHeight: 44)
            }.font(.subheadline)
        }
    }

    private func openBuildLocation(_ location: BuildLocation) {
        guard let project = model.project, SyncPolicy.validPath(location.path) else { return }
        let path = [project] + location.path.components(separatedBy: "/")
        switchFile(to: path) {
            try await model.load(path)
            let range = try location.selection(in: model.text as NSString)
            editorCommand("Unfold")
            model.select(path, range: range)
            selection = nil
            revealEditor()
        }
    }

    private func explorerDivider(width: CGFloat) -> some View {
        Rectangle().fill(palette.separator).frame(width: 1)
            .frame(width: 14, alignment: .trailing)
            .contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace: .global)
                .updating($resizing) { value, state, _ in state = value.translation.width }
                .onEnded { explorerWidth = WorkbenchLayout.navigatorWidth(explorerWidth + $0.translation.width, availableWidth: width) })
            .accessibilityLabel("Explorer width")
            .accessibilityAdjustableAction { direction in
                if direction == .increment || direction == .decrement {
                    explorerWidth = WorkbenchLayout.navigatorWidth(
                        explorerWidth + (direction == .increment ? 20 : -20), availableWidth: width)
                }
            }
    }

    private func navigatorContent(_ project: String) -> some View {
        Group {
            if navigator == .git { sourceControl(project) } else { explorer(project) }
        }
        .background(palette.explorer)
    }

    private func sourceControl(_ project: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("SOURCE CONTROL").font(.caption.weight(.semibold)).tracking(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                chromeIcon("Refresh Git status", "arrow.clockwise") { gitRefresh += 1 }
            }.padding(.leading, 12)
            divider
            if model.externalNames[project] != nil {
                Text("Git requires a local project.").padding(12)
            } else {
                if let gitError { Text(gitError).padding(12) }
                else if let gitInitialized, gitChanges.isEmpty {
                    Text(gitInitialized ? "Working tree clean" : "No Git repository").font(.caption).padding(12)
                }
                if let gitBranch {
                    Label(gitBranch, systemImage: WorkbenchActivity.git.icon).padding(12)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(gitChanges) { change in
                            HStack {
                                Text(change.path).lineLimit(2).truncationMode(.middle)
                                Spacer(minLength: 0)
                                Text(gitMarker(change.flags)).foregroundStyle(palette.warning)
                            }.font(.caption).padding(.vertical, 7)
                        }
                    }.padding(.horizontal, 12)
                }
                Button("Manage Repository…") {
                    // The existing Git manager can check out branches only after the editor closes.
                    leaving(model.tabs) {
                        try await model.close()
                        selection = nil
                        gitSelection = GitSelection(project: project)
                    }
                }.frame(minHeight: 44).padding(.horizontal, 12)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(palette.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func refreshGit() async {
        guard let project = model.project, model.externalNames[project] == nil else { return }
        do {
            try await Task.sleep(nanoseconds: 300_000_000)
            let root = try await model.gitProjectURL(project)
            try Task.checkCancellation()
            let snapshot = try await GitService.shared.snapshot(root)
            try Task.checkCancellation()
            guard model.project == project else { return }
            gitInitialized = snapshot.initialized
            gitBranch = snapshot.branches.first { $0.flags == 1 }?.path
            gitChanges = snapshot.changes
            gitMarkers = Dictionary(snapshot.changes.map { ($0.path, $0.flags) }, uniquingKeysWith: { $0 | $1 })
            gitError = nil
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, model.project == project else { return }
            gitBranch = nil
            gitChanges = []
            gitMarkers = [:]
            gitInitialized = nil
            gitError = "Git status is unavailable."
        }
    }

    private var statusBar: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    if let gitBranch {
                        Label(gitBranch, systemImage: WorkbenchActivity.git.icon).lineLimit(1)
                    }
                    if let syncStatus {
                        Label(syncStatus, systemImage: "arrow.triangle.2.circlepath")
                    }
                    if !buildLocations.isEmpty {
                        Label(String(buildLocations.count), systemImage: "hammer")
                            .accessibilityLabel("\(buildLocations.count) build diagnostic locations")
                    }
                    Spacer(minLength: 0)
                    WorkbenchAnalysisStatus(analysis: model.analysis)
                    if let file = model.file, let buffer = model.buffers[file] {
                        if let cursor, cursor.path == file, !buffer.large {
                            Text("Ln \(cursor.line), Col \(cursor.column)")
                                .accessibilityLabel("Line \(cursor.line), column \(cursor.column)")
                        }
                        Text("UTF-8")
                        Text(language(file.last ?? "").name)
                        Text(model.anyDirty ? "Unsaved changes" : "Saved")
                            .foregroundStyle(model.anyDirty ? palette.warning : palette.primary)
                    } else {
                        Text(model.externalNames[model.project ?? ""] == nil ? "Local workspace" : "External workspace")
                    }
                }
                .font(.caption2.monospaced())
                .padding(.horizontal, 12)
                .frame(minWidth: geometry.size.width, minHeight: statusHeight)
            }
        }
        .frame(height: statusHeight)
        .background { palette.status.ignoresSafeArea(edges: .bottom) }
        .foregroundStyle(palette.primary)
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
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        libraryHeading.fixedSize()
                        Spacer(minLength: 16)
                        newProjectButton.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        libraryHeading
                        newProjectButton
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 184), spacing: 8)], alignment: .leading, spacing: 8) {
                    libraryAction("Open External Folder…", symbol: "folder") { importing = true }
                    libraryAction("Clone Git Repository…", symbol: "arrow.down.to.line") { gitSelection = GitSelection(project: nil) }
                    libraryAction("GitHub…", symbol: "network") { github = true }
                }
            }
            .listRowInsets(EdgeInsets(top: 20, leading: 16, bottom: 16, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(palette.editor)
            if !model.recent.isEmpty {
                Section {
                    ForEach(model.recent, id: \.self) { project in
                        if model.externalNames[project] != nil { externalProjectRow(project).workbenchRow() }
                        else { projectButton(project).workbenchRow() }
                    }
                } header: {
                    librarySection("Recent projects")
                }
            }
            if !model.externalNames.isEmpty {
                Section {
                    ForEach(model.externalNames.keys.sorted(), id: \.self) { externalProjectRow($0).workbenchRow() }
                } header: {
                    librarySection("External folders")
                }
            }
            Section {
                if model.projects.isEmpty {
                    Text("No local projects")
                        .foregroundStyle(palette.secondary)
                        .frame(minHeight: 44, alignment: .leading)
                        .workbenchRow()
                }
                ForEach(model.projects) { entry in
                    HStack(spacing: 4) {
                        projectButton(entry.name, showsChevron: false)
                        Button {
                            managedProject = entry
                        } label: {
                            Image(systemName: "ellipsis")
                                .foregroundStyle(palette.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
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
                    .accessibilityElement(children: .contain)
                    .workbenchRow()
                }
            } header: {
                librarySection("All projects")
            }
        }
        .listStyle(.plain)
        .refreshable { model.run { try await model.refreshProjects() } }
        .workbenchList()
        .frame(maxWidth: 840)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.editor)
    }

    private var libraryHeading: some View {
        Text("Projects")
            .font(.title2.weight(.semibold))
            .foregroundStyle(palette.primary)
            .accessibilityAddTraits(.isHeader)
    }

    private var newProjectButton: some View {
        Button { prompt(.create([], true)) } label: {
            Label("New Project", systemImage: "plus")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.onRun)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(palette.run, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .hoverEffect(.highlight)
    }

    private func libraryAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                Text(title).font(.subheadline)
            } icon: {
                Image(systemName: symbol)
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(palette.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(palette.toolbar, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .hoverEffect(.highlight)
    }

    private func librarySection(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.secondary)
            .textCase(.uppercase)
            .tracking(1)
            .accessibilityAddTraits(.isHeader)
    }

    private func projectButton(_ project: String, showsChevron: Bool = true) -> some View {
        let externalName = model.externalNames[project]
        return Button { model.run { try await model.open(project); compactExplorer = true } } label: {
            HStack(spacing: 10) {
                Image(systemName: externalName == nil ? "folder" : "externaldrive")
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                Text(externalName ?? project)
                    .foregroundStyle(palette.primary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(externalName ?? project)
        .accessibilityHint(externalName == nil ? "Opens project" : "Opens external folder")
    }

    private func externalProjectRow(_ project: String) -> some View {
        HStack(spacing: 4) {
            projectButton(project, showsChevron: false)
            Menu {
                Button("Remove from Projects") {
                    model.run { try await model.removeExternal(project) }
                }
                Text("The folder and its files will stay on your device.")
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(palette.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Manage \(model.externalNames[project] ?? project)")
            .disabled(model.busy)
        }
        .accessibilityElement(children: .contain)
    }

    private func management(_ entry: Entry) -> some View {
        Group {
            Button("Rename") { prompt(.rename(entry.path)) }
            Button("Delete", role: .destructive) { deletion = entry }
        }
    }

    private func gitMarker(_ flags: Int32) -> String {
        if flags & 4 != 0 { return "!" }
        if flags & 1 != 0 && flags & 2 != 0 { return "S+M" }
        return flags & 1 != 0 ? "S" : "M"
    }

    private func language(_ filename: String) -> (name: String, icon: String, tint: Color) {
        switch (filename as NSString).pathExtension.lowercased() {
        case "rs": return ("Rust", "diamond.fill", palette.warning)
        case "swift": return ("Swift", "swift", palette.warning)
        case "java": return ("Java", "cup.and.saucer", palette.warning)
        case "py": return ("Python", "chevron.left.forwardslash.chevron.right", palette.accent)
        case "js", "jsx": return ("JavaScript", "curlybraces", palette.warning)
        case "ts", "tsx": return ("TypeScript", "curlybraces", palette.accent)
        case "html", "htm": return ("HTML", "chevron.left.forwardslash.chevron.right", palette.warning)
        case "css": return ("CSS", "number", palette.accent)
        case "json": return ("JSON", "curlybraces", palette.warning)
        case "md", "markdown": return ("Markdown", "text.alignleft", palette.accent)
        case "toml", "yaml", "yml", "lock": return ("Configuration", "gearshape", palette.secondary)
        case "c", "h": return ("C", "chevron.left.forwardslash.chevron.right", palette.accent)
        case "cpp", "hpp", "cc": return ("C++", "chevron.left.forwardslash.chevron.right", palette.accent)
        case "sh", "bash", "zsh": return ("Shell", "terminal", palette.success)
        case "kt", "kts": return ("Kotlin", "chevron.left.forwardslash.chevron.right", palette.accent)
        case "sql": return ("SQL", "cylinder", palette.accent)
        case "pdf", "png", "jpg", "jpeg", "svg", "gif", "webp": return ("Preview", "photo", palette.accent)
        default: return ("Plain Text", "doc.text", palette.secondary)
        }
    }

    private func explorer(_ project: String) -> some View {
        let selected = selection.flatMap { $0.path.first == project ? $0 : nil }
        let parent = selected.map { $0.folder ? $0.path : Array($0.path.dropLast()) } ?? [project]
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("EXPLORER").font(.caption.weight(.semibold)).tracking(1)
                    .lineLimit(1).minimumScaleFactor(0.72).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                chromeIcon("New File", "plus") { prompt(.create(parent, false)) }
                    .accessibilityIdentifier("explorer.newFile")
                Menu {
                    Button("New Folder") { prompt(.create(parent, true)) }
                    Button("Select Project Root") { selection = nil }
                    if let selected { management(selected) }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }.accessibilityLabel("Explorer options")
            }.padding(.leading, 13)
                .foregroundStyle(palette.secondary)
            HStack(spacing: 0) {
                Button { selection = nil } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                        Text((model.externalNames[project] ?? project).uppercased())
                            .font(.caption.weight(.semibold)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.leading, 13)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Select project root")
                chromeIcon("New Folder", "folder.badge.plus") { prompt(.create(parent, true)) }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.visibleEntries) { entry in
                        let highlighted = (selected?.path ?? previewPath ?? model.file) == entry.path
                        let marker = gitMarkers[entry.path.dropFirst().joined(separator: "/")]
                        let kind = language(entry.name)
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
                            HStack(spacing: 7) {
                                if entry.folder {
                                    Image(systemName: model.tree[entry.path] == nil ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 8, weight: .semibold)).frame(width: 8)
                                        .foregroundStyle(palette.secondary)
                                } else {
                                    Color.clear.frame(width: 8, height: 1).accessibilityHidden(true)
                                }
                                Image(systemName: entry.folder ? "folder.fill" : kind.icon)
                                    .font(.caption)
                                    .foregroundStyle(entry.folder ? palette.warning : kind.tint)
                                    .frame(width: 15)
                                Text(entry.name).font(.subheadline).lineLimit(1)
                                Spacer(minLength: 0)
                                if let marker {
                                    Text(gitMarker(marker)).font(.caption2.monospaced()).foregroundStyle(palette.warning)
                                }
                            }
                            .padding(.leading, CGFloat(min(5, entry.path.count - 2)) * 10)
                            .padding(.horizontal, 8)
                            .frame(minHeight: 32)
                            .background(highlighted ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 4))
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(entry.name)
                        .accessibilityValue(entry.folder ? (model.tree[entry.path] == nil ? "Collapsed folder" : "Expanded folder") :
                            marker.map { "Git status " + gitMarker($0) } ?? "")
                        .accessibilityAddTraits(highlighted ? .isSelected : [])
                        .contextMenu { management(entry) }
                    }
                }.padding(.horizontal, 4)
            }
        }.background(palette.explorer)
    }

    private var toolbarSearch: some View {
        HStack(spacing: 8) {
            Button { openToolbarSearch(.files) } label: {
                Image(systemName: toolbarSearchMode == .commands ? "command" : "magnifyingglass")
                    .foregroundStyle(palette.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Quick Open")
            .keyboardShortcut("p")
            ToolbarSearchField(query: $toolbarQuery, mode: toolbarSearchMode, palette: palette,
                               activate: {
                                   if toolbarSearchMode == nil { openToolbarSearch(.files) }
                               }, dismiss: closeToolbarSearch, move: moveSearchSelection, submit: submitSearch)
                .frame(height: 44)
            if toolbarSearchMode != nil {
                chromeIcon("Dismiss search", "xmark", action: closeToolbarSearch)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 6).fill(palette.editor).padding(.vertical, 5)
        }
        .anchorPreference(key: ToolbarSearchAnchor.self, value: .bounds) { $0 }
    }

    private var pinnedIDs: [String] { pinnedCommands.split(separator: ",").map(String.init) }

    private var matchingCommands: [WorkbenchCommand] {
        let commands = WorkbenchCommand.allCases.filter { command in
            switch command {
            case .quickOpen, .projectSearch, .toggleZen: return true
            case .fold, .addCursor, .clearCursors: return model.file.flatMap { model.buffers[$0]?.large } == false
            default: return model.file != nil
            }
        }.filter { toolbarQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(toolbarQuery) }
        let pins = pinnedIDs
        return pins.compactMap { WorkbenchCommand(rawValue: $0) }.filter { commands.contains($0) }
            + commands.filter { !pins.contains($0.rawValue) }
    }

    private func togglePin(_ command: WorkbenchCommand) {
        var ids = pinnedIDs
        if let index = ids.firstIndex(of: command.rawValue) { ids.remove(at: index) }
        else { ids.append(command.rawValue) }
        pinnedCommands = ids.joined(separator: ",")
        selectedMatch = matchingCommands.firstIndex(of: command) ?? 0
    }

    private func toolbarResults(at field: CGRect, size: CGSize) -> some View {
        let width = max(0, min(max(field.width, 290), size.width - 16))
        let left = max(8, min(field.minX, size.width - width - 8))
        let top = field.maxY + 3
        let count = toolbarSearchMode == .commands ? matchingCommands.count : fileMatches.count
        let height = CGFloat(max(1, min(count, 6))) * 44 + 8
        return ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(SearchDismissArea(field: field), eoFill: true)
                .onTapGesture(perform: closeToolbarSearch)
                .accessibilityHidden(true)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        if toolbarSearchMode == .commands {
                            let commands = matchingCommands
                            ForEach(Array(commands.enumerated()), id: \.element) { index, command in
                                let pinned = pinnedIDs.contains(command.rawValue)
                                let pinTitle = pinned ? "Unpin command" : "Pin command"
                                searchResult(command.title, index: index, pinned: pinned) { run(command) }
                                    .contextMenu { Button(pinTitle) { togglePin(command) } }
                                    .accessibilityAction(named: Text(pinTitle)) { togglePin(command) }
                                    .id(index)
                            }
                            if commands.isEmpty { searchMessage("No matching commands") }
                        } else {
                            ForEach(Array(fileMatches.enumerated()), id: \.element.id) { index, hit in
                                let relative = hit.path.dropFirst().joined(separator: "/")
                                searchResult(hit.preview, detail: relative, index: index) { openSearchFile(hit.path) }
                                    .accessibilityIdentifier("quickOpen.result." + relative)
                                    .id(index)
                            }
                            if fileMatches.isEmpty {
                                searchMessage(fileSearchError ?? (fileSearchPending ? "Searching…" : "No matching files"))
                            }
                        }
                    }.padding(4)
                }
                .onChange(of: selectedMatch) { proxy.scrollTo($0) }
                .onChange(of: toolbarQuery) { _ in proxy.scrollTo(0, anchor: .top) }
            }
            .frame(width: width)
            .frame(height: max(0, min(height, size.height - top - 8)))
            .background(palette.toolbar, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(palette.separator).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.24), radius: 8, y: 4)
            .offset(x: left, y: top)
        }
    }

    private func searchMessage(_ message: String) -> some View {
        Text(message).font(.subheadline).foregroundStyle(palette.secondary)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 10)
    }

    private func searchResult(_ title: String, detail: String? = nil, index: Int, pinned: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline).foregroundStyle(palette.primary).lineLimit(1)
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(palette.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                if pinned { Image(systemName: "pin.fill").foregroundStyle(palette.accent).accessibilityHidden(true) }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .background(index == selectedMatch ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(index == selectedMatch ? .isSelected : [])
        .accessibilityValue(pinned ? "Pinned" : "")
    }

    private func openToolbarSearch(_ mode: ToolbarSearchMode) {
        toolbarQuery = ""
        fileMatches = []
        selectedMatch = 0
        fileSearchError = nil
        fileSearchPending = mode == .files
        toolbarSearchMode = mode
    }

    private func closeToolbarSearch() {
        toolbarSearchMode = nil
        toolbarQuery = ""
    }

    private func moveSearchSelection(_ offset: Int) {
        let count = toolbarSearchMode == .commands ? matchingCommands.count : fileMatches.count
        if count > 0 { selectedMatch = min(max(0, selectedMatch + offset), count - 1) }
    }

    private func submitSearch() {
        if toolbarSearchMode == .commands {
            let commands = matchingCommands
            if commands.indices.contains(selectedMatch) { run(commands[selectedMatch]) }
        } else if fileMatches.indices.contains(selectedMatch) {
            openSearchFile(fileMatches[selectedMatch].path)
        }
    }

    private func openSearchFile(_ path: [String]) {
        closeToolbarSearch()
        if let filename = path.last, PreviewKind.opensFromExplorer(filename) { openPreview(path); return }
        switchFile(to: path) {
            try await model.load(path)
            compactExplorer = false
            previewExplorer = false
        }
    }

    private func run(_ command: WorkbenchCommand) {
        if command == .quickOpen { openToolbarSearch(.files); return }
        closeToolbarSearch()
        switch command {
        case .quickOpen: break
        case .save: model.run { try await model.save() }
        case .toggleZen: zenMode.toggle()
        case .find, .goToLine, .projectSearch: beginSearch(command.title)
        case .comment:
            let path = visibleSplit != nil && focusedEditor == model.secondary ? focusedEditor : model.file
            focusedCommand(command.title, for: path)
        default: editorCommand(command.title)
        }
    }

    private func beginSearch(_ mode: String) {
        if mode == "Quick Open" { openToolbarSearch(.files); return }
        if mode == "Command Palette" { openToolbarSearch(.commands); return }
        closeToolbarSearch()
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
            .workbenchList()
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
                guard searchMode == "Project Search" else { return }
                searching = true
                do {
                    try await Task.sleep(nanoseconds: 250_000_000)
                    let result = try await model.search(query, content: true)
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
    private func openRustSetup() {
        dismissKeyboard()
        rustSetup = true
    }

    private var rustSetupSheet: some View {
        NavigationStack {
            Group {
                if let server = selectedServer {
                    AnalysisSetup(server: server, secret: "", workspace: model, analysis: model.analysis,
                                  configureServer: openServerConfigurationFromRust) {
                        revealEditor()
                        rustSetup = false
                    }
                    .id(server.id)
                } else {
                    List {
                        Section("Choose a server for Rust analysis") {
                            ForEach(configuredServers) { server in
                                Button(server.label) { selectServer(server) }.disabled(server.shell == "PowerShell")
                            }
                            Button("Manage Servers…", action: openServerConfigurationFromRust)
                        }
                    }
                    .workbenchList()
                    .navigationTitle("Remote Rust analysis")
                }
            }
            .toolbar { Button("Done") { rustSetup = false } }
        }
    }

    private func openServerConfigurationFromRust() {
        manageAfterRustSetup = true
        rustSetup = false
    }

    private func focusedCommand(_ command: String, for path: [String]?) {
        guard let path = path ?? model.file else { return }
        NotificationCenter.default.post(name: SourceEditor.command, object: command, userInfo: ["path": path])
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
                    if focusedEditor == path {
                        Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(palette.accent)
                            .accessibilityLabel("Active editor")
                    }
                }.padding(8)
            }
            SourceEditor(symbols: symbols, text: buffer?.text ?? "",
                         selection: buffer?.selection ?? NSRange(location: 0, length: 0),
                         revision: buffer?.revision ?? 0,
                         onEdit: { model.nativeEdit(path, text: $0, range: $1, length: $2) },
                         onSelect: { model.select(path, range: $0, native: true) },
                         size: size, filename: path.last ?? "", primary: primary, notify: { model.error = $0 },
                         onCursor: { line, column in
                             guard primary, model.file == path else { return }
                             let location = Cursor(path: path, line: line, column: column)
                             if cursor != location { cursor = location }
                         }, path: path, onEditing: { editing in
                             if editing {
                                 focusedEditor = path
                                 editingSource = path
                             } else if editingSource == path {
                                 editingSource = nil
                             }
                         }, onActions: { actions in
                             if editorActions[path] != actions { editorActions[path] = actions }
                         }).id(path)
            if primary && path.last?.hasSuffix(".rs") == true {
                AnalysisBar(analysis: model.analysis, canStart: buffer?.large == false, server: selectedServer) {
                    dismissKeyboard()
                    rustTools = true
                } setup: { openRustSetup() }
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
    @ViewBuilder
    private func splitActions(available: Bool) -> some View {
        if model.secondary != nil {
            Button("Close Split") { setSplit(nil) }
            if available {
                Section("Split placement") {
                    Button { splitPlacement = .right } label: {
                        Label("Place Split on Right", systemImage: splitPlacement == .right ? "checkmark" : "rectangle.split.2x1")
                    }
                    Button { splitPlacement = .bottom } label: {
                        Label("Place Split Below", systemImage: splitPlacement == .bottom ? "checkmark" : "rectangle.split.1x2")
                    }
                }
            }
        }
        if available, let file = model.file {
            ForEach(model.tabs.filter { $0 != file }, id: \.self) { path in
                Button("Split: \(path.last ?? "")") { setSplit(path) }
            }
        }
    }

    private var tabs: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(model.tabs, id: \.self) { path in
                        let active = model.file == path
                        let kind = language(path.last ?? "")
                        let dirty = model.buffers[path]?.dirty == true
                        HStack(spacing: 0) {
                            Button {
                                switchFile(to: path) {
                                    model.activate(path)
                                    selection = nil
                                    compactExplorer = false
                                    previewExplorer = false
                                }
                            } label: {
                                Label(path.last ?? "", systemImage: kind.icon)
                                    .font(.subheadline)
                                    .foregroundStyle(active ? palette.primary : palette.secondary)
                                    .labelStyle(TabLabelStyle(iconColor: kind.tint))
                                    .lineLimit(1).frame(minHeight: 44).contentShape(Rectangle())
                                    .padding(.leading, 12)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open tab \(path.last ?? "")")
                            .accessibilityValue(dirty ? "Unsaved changes" : "")
                            .accessibilityAddTraits(active ? .isSelected : [])
                            Button { closeTab(path) } label: {
                                Image(systemName: dirty ? "circle.fill" : "xmark")
                                    .font(.system(size: dirty ? 7 : 10, weight: .semibold))
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(active ? palette.primary : palette.secondary)
                                .accessibilityLabel("Close tab \(path.last ?? "")")
                        }
                        .background(active ? palette.editor : palette.toolbar)
                        .overlay(alignment: .top) {
                            if active { Rectangle().fill(palette.accent).frame(height: 2) }
                        }
                        .overlay(alignment: .trailing) { Rectangle().fill(palette.separator).frame(width: 1) }
                        .id(path)
                    }
                }
            }
            .onChange(of: model.file) { path in
                if let path { scroll.scrollTo(path) }
            }
        }
        .background(palette.toolbar)
    }

    private func breadcrumb(_ file: [String]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                ForEach(Array(file.dropFirst().enumerated()), id: \.offset) { component in
                    if component.offset > 0 {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                    }
                    Text(component.element).lineLimit(1).fixedSize()
                }
            }
            Text(file.dropFirst().joined(separator: " › "))
                .lineLimit(1).truncationMode(.middle)
        }
        .font(.caption)
        .foregroundStyle(palette.secondary)
        .accessibilityLabel(file.dropFirst().joined(separator: "/"))
    }

    private func fileOptions(_ file: [String]) -> some View {
        Menu {
            Button("Find / Replace") { beginSearch("Find in File") }.keyboardShortcut("f")
            Button("Go to Line") { beginSearch("Go to Line") }.keyboardShortcut("l")
            Button("Add Cursor") { editorCommand("Add Cursor") }.disabled(model.buffers[file]?.large == true)
            Button("Clear Extra Cursors") { editorCommand("Clear Extra Cursors") }
            if file.last?.lowercased().hasSuffix(".json") == true {
                Button("Format JSON") { editorCommand("Format JSON") }
            }
            Button("Matching Delimiter") { editorCommand("Matching Delimiter") }
            Button("Fold / Unfold") { editorCommand("Fold / Unfold") }.disabled(model.buffers[file]?.large == true)
            Button("Close Tab") { closeTab(file) }.keyboardShortcut("w")
            Button("Restore Earlier Version") {
                model.run { versions = try await model.history(file); beginSearch("Local History") }
            }
            Button("Reload from Disk") { discarding = true }
            if model.autosaveEnabled && model.anyDirty {
                Button("Close Without Saving", role: .destructive) { closing = true }
            }
            if zenMode {
                Button("Quick Open") { beginSearch("Quick Open") }.keyboardShortcut("p")
                Button("Project Search") { beginSearch("Project Search") }.keyboardShortcut("f", modifiers: [.command, .shift])
                Button("Toggle Explorer") { zenMode = false; sidebar = true; compactExplorer = true }.keyboardShortcut("b")
            } else {
                Button("Enter Zen Mode") { zenMode = true }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44)
                .contentShape(Rectangle()).foregroundStyle(palette.secondary)
        }
        .accessibilityLabel("File options")
    }

    private var exitZen: some View {
        chromeIcon("Exit Zen Mode", "arrow.down.right.and.arrow.up.left") { zenMode = false }
    }

    private func editingControls(file: [String], active: [String], actions: SourceEditor.ActionState?,
                                 width: CGFloat) -> some View {
        HStack(spacing: 0) {
            if zenMode {
                chromeIcon("Command Palette", "command") { beginSearch("Command Palette") }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                splitAndPreviewMenu(width: width)
            }
            chromeIcon("Undo", "arrow.uturn.backward") { focusedCommand("Undo", for: active) }
                .disabled(actions?.canUndo != true)
                .opacity(actions?.canUndo == true ? 1 : 0.45)
            chromeIcon("Redo", "arrow.uturn.forward") { focusedCommand("Redo", for: active) }
                .disabled(actions?.canRedo != true)
                .opacity(actions?.canRedo == true ? 1 : 0.45)
            chromeIcon("Toggle Comment", "text.line.first.and.arrowtriangle.forward") {
                focusedCommand("Toggle Comment", for: active)
            }
            .disabled(actions?.canComment == false)
            .keyboardShortcut("/")
            Button { model.run { try await model.save() } } label: {
                Text("Save").font(.subheadline).frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.accent)
            .keyboardShortcut("s")
            if !zenMode, let filename = file.last, PreviewKind(filename: filename) != nil {
                chromeIcon("Open Preview", "eye") { openPreview(file) }
            }
            fileOptions(file)
        }.fixedSize(horizontal: true, vertical: false)
    }

    private func editor(wide: Bool, width: CGFloat, height: CGFloat, previewing: Bool) -> some View {
        let chromeHeight: CGFloat = !zenMode && !model.tabs.isEmpty ? 90 : 45
        let placement = wide && !previewing && model.secondary != nil
            ? WorkbenchLayout.splitPlacement(splitPlacement, width: width, height: height - chromeHeight) : nil
        return VStack(alignment: .leading, spacing: 0) {
            if !zenMode && !model.tabs.isEmpty { tabs; divider }
            if let file = model.file {
                let active = placement != nil && focusedEditor == model.secondary ? (model.secondary ?? file) : file
                let actions = editorActions[active]
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        if zenMode { exitZen }
                        breadcrumb(active)
                        Spacer(minLength: 4)
                        editingControls(file: file, active: active, actions: actions, width: width)
                    }.padding(.leading, 12)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 4) {
                            if zenMode { exitZen }
                            breadcrumb(active)
                            Spacer(minLength: 0)
                        }.padding(.leading, 12)
                        ScrollView(.horizontal, showsIndicators: false) {
                            editingControls(file: file, active: active, actions: actions, width: width)
                        }
                    }
                }
                divider
                GeometryReader { geometry in
                    let axis = placement ?? .right
                    let available = (axis == .right ? geometry.size.width : geometry.size.height)
                        - WorkbenchLayout.resizeHandle
                    let preference = axis == .right ? sideSplitRatio : bottomSplitRatio
                    let preferred = WorkbenchLayout.splitExtent(preference, available: available, placement: axis)
                    let extent = WorkbenchLayout.splitExtent(available > 0 ? (preferred - splitDrag) / available : 0,
                                                            available: available, placement: axis)
                    EditorPaneLayout(placement: placement, extent: extent) {
                        pane(file, primary: true).clipped()
                        if let secondary = model.secondary, secondary != file {
                            pane(secondary, primary: false)
                                .clipped()
                                .modifier(PaneVisibility(visible: placement != nil))
                        }
                        if let placement {
                            paneHandle(placement, label: placement == .right ? "Split width" : "Split height", drag: $splitDrag) { delta in
                                let ratio = WorkbenchLayout.splitExtent((preferred + delta) / available,
                                                                        available: available, placement: placement) / available
                                if placement == .right { sideSplitRatio = ratio }
                                else { bottomSplitRatio = ratio }
                            }
                        }
                    }
                }
            } else {
                if zenMode {
                    exitZen
                    divider
                }
                VStack(spacing: 12) {
                    Image(systemName: "doc.text").font(.largeTitle).foregroundStyle(palette.secondary)
                    Text("Select a file").font(.title3.weight(.semibold))
                    if let project = model.project { Button("New File") { prompt(.create([project], false)) } }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.editor)
        .onAppear { visibleSplit = placement }
        .onChange(of: placement) {
            visibleSplit = $0
            if $0 == nil, let editingSource, editingSource == model.secondary { dismissKeyboard() }
        }
    }
}

// Changing axis keeps the same native text views mounted, including a temporarily hidden split.
private struct EditorPaneLayout: Layout {
    let placement: PanePlacement?
    let extent: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let first = subviews.first else { return }
        guard let placement, subviews.count == 3, extent > 0 else {
            first.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
            for subview in subviews.dropFirst() {
                subview.place(at: bounds.origin, anchor: .topLeading, proposal: .zero)
            }
            return
        }
        let handle = WorkbenchLayout.resizeHandle
        let side = placement == .right
        let primary = side ? bounds.width - extent - handle : bounds.height - extent - handle
        let primarySize = ProposedViewSize(width: side ? primary : bounds.width, height: side ? bounds.height : primary)
        let secondarySize = ProposedViewSize(width: side ? extent : bounds.width, height: side ? bounds.height : extent)
        let handleSize = ProposedViewSize(width: side ? handle : bounds.width, height: side ? bounds.height : handle)
        first.place(at: bounds.origin, anchor: .topLeading, proposal: primarySize)
        subviews[1].place(at: CGPoint(x: side ? bounds.minX + primary + handle : bounds.minX,
                                     y: side ? bounds.minY : bounds.minY + primary + handle),
                          anchor: .topLeading, proposal: secondarySize)
        subviews[2].place(at: CGPoint(x: side ? bounds.minX + primary : bounds.minX,
                                     y: side ? bounds.minY : bounds.minY + primary),
                          anchor: .topLeading, proposal: handleSize)
    }
}

private struct TabLabelStyle: LabelStyle {
    let iconColor: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(iconColor)
            configuration.title
        }
    }
}

private struct PaneVisibility: ViewModifier {
    let visible: Bool

    func body(content: Content) -> some View {
        content.opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
    }
}

private struct WorkbenchServerProfiles: View {
    @AppStorage private var data: Data
    let update: ([Server]) -> Void

    init(project: String, update: @escaping ([Server]) -> Void) {
        _data = AppStorage(wrappedValue: Data(), Self.key(project))
        self.update = update
    }

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onAppear { update(Self.decode(data)) }
            .onChange(of: data) { update(Self.decode($0)) }
    }

    static func key(_ project: String) -> String { "servers.v1." + project }

    static func decode(_ data: Data) -> [Server] {
        (try? JSONDecoder().decode([Server].self, from: data)) ?? []
    }
}

private struct WorkbenchAnalysisStatus: View {
    @ObservedObject var analysis: RustAnalysis
    @Environment(\.workbenchPalette) private var palette

    var body: some View {
        if let items = analysis.diagnosticItems {
            let errors = items.filter { $0.severity == .error }.count
            let warnings = items.filter { $0.severity == .warning }.count
            Label(String(errors), systemImage: "xmark.circle").foregroundStyle(errors > 0 ? palette.error : palette.secondary)
                .accessibilityLabel("\(errors) Rust errors")
            Label(String(warnings), systemImage: "exclamationmark.triangle")
                .foregroundStyle(warnings > 0 ? palette.warning : palette.secondary)
                .accessibilityLabel("\(warnings) Rust warnings")
        }
        if analysis.active {
            Label(analysis.ready ? "Rust Analyzer" : "Starting Rust Analyzer",
                  systemImage: analysis.ready ? "circle.fill" : "circle")
                .foregroundStyle(analysis.ready ? palette.success : palette.secondary)
                .accessibilityValue(analysis.ready ? "Connected" : "Connecting")
        }
    }
}
