import SwiftUI
import UniformTypeIdentifiers

private enum SyncRequest {
    case detect, readJob(BuildRecord, Bool), cancelJob(BuildRecord), jobArtifact(BuildRecord, String)
    case command(SyncPlan, Set<String>, BuildAction, String, BuildSettings), artifact(String)
    case preview, apply(SyncPlan, Set<String>), recover(SyncPlan), resetHistory

    var syncStatus: String? {
        switch self {
        case .preview: return "Checking sync"
        case .apply, .command: return "Applying sync"
        case .recover: return "Recovering sync"
        case .resetHistory: return "Resetting sync history"
        default: return nil
        }
    }
}

private enum SyncOutcome {
    case message(String), jobLog(BuildRecord, Data, Bool)
    case built(BuildRecord, Set<String>, BuildSettings), artifact(String, Data)
    case preview(SyncPlan, UInt64), applied(SyncResult), recovered, historyReset
}

private struct SyncConfirmation {
    let request: SyncRequest
    let button: String
    let message: String
}

struct RemoteWorkspaceLocation {
    let project: String
    let server: Server
    let folder: String

    static func folderKey(_ server: Server) -> String { "sync.v1." + server.id.uuidString + ".folder" }

    static func defaultFolder(_ projectName: String, server: Server) -> String {
        let label = "kipd0-" + projectName
        return SyncPolicy.validName(label) ? label : "kipd0-" + server.id.uuidString
    }

    static func buildKey(_ project: String, server: Server) -> String {
        "build.v1." + project + "." + server.credential.account
    }

    var configuredBuildDirectory: String {
        let key = Self.buildKey(project, server: server)
        let defaults = UserDefaults.standard
        let selected = defaults.string(forKey: key + ".selected") ?? "Default"
        let profiles = try? JSONDecoder().decode([String: BuildSettings].self,
                                                  from: defaults.data(forKey: key + ".profile") ?? Data())
        let directory = profiles?[selected]?.directory ?? ""
        return SyncPolicy.validPath(directory) ? directory : ""
    }

    var configuredAbsolutePath: String? {
        guard server.root.hasPrefix("/"), SyncPolicy.validName(folder), !folder.hasPrefix(".") else { return nil }
        let prefix = server.root.hasSuffix("/") ? server.root : server.root + "/"
        return (try? LSPRoot(prefix + folder))?.url.path
    }

    private func resolvedKey(hostKey: String) -> String? {
        let identity = [project, server.credential.account, server.root, folder, hostKey]
        return (try? JSONEncoder().encode(identity)).map { "sync.resolved.v1." + syncDigest($0) }
    }

    var previouslyResolved: String? {
        guard let pin = try? server.trust.read(), pin.count == 32,
              let key = resolvedKey(hostKey: pin.map({ String(format: "%02x", $0) }).joined()),
              let path = UserDefaults.standard.string(forKey: key) else { return nil }
        return (try? LSPRoot(path))?.url.path
    }

    func rememberResolved(_ path: String, hostKey: String) {
        guard (try? LSPRoot(path)) != nil, let key = resolvedKey(hostKey: hostKey) else { return }
        UserDefaults.standard.set(path, forKey: key)
    }
}

@MainActor
struct SyncPanel: View {
    @ObservedObject var workspace: Workspace
    let project: String
    let server: Server
    @Binding private var secret: String
    @AppStorage private var folder: String
    @AppStorage private var exclude: String
    @AppStorage private var include: String
    @AppStorage private var persistentJobs: Bool
    @State private var displayedJob: UUID?
    @State private var jobTail = Data()
    @State private var verifyUnchanged = false
    @State private var plan: SyncPlan?
    @State private var choices = Set<String>()
    @State private var task: Task<Void, Never>?
    @State private var operationID: UUID?
    @State private var status = ""
    @State private var confirmation: SyncConfirmation?
    @State private var confirmingReset = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.workbenchPalette) private var palette

    let builds: Bool
    let embedded: Bool
    let showEditor: () -> Void
    private let onSyncStatus: (String?) -> Void
    private let onBuildLocations: ([BuildLocation]) -> Void
    private let openBuildLocation: ((BuildLocation) -> Void)?
    private let historyKey: String
    @AppStorage private var profileData: Data
    private var profiles: [String: BuildSettings] {
        (try? JSONDecoder().decode([String: BuildSettings].self, from: profileData)) ?? ["Default": BuildSettings()]
    }
    private func saveProfile(_ profile: BuildSettings, named name: String) {
        var updated = profiles
        updated[name] = profile
        do { profileData = try JSONEncoder().encode(updated) }
        catch { status = error.localizedDescription }
    }
    @AppStorage private var selectedProfile: String
    @State private var newProfile = ""
    private var settings: BuildSettings { profiles[selectedProfile] ?? BuildSettings() }
    private var profileFields: Binding<BuildSettings> {
        Binding(get: { settings }, set: { saveProfile($0, named: selectedProfile) })
    }
    @AppStorage private var history: Data
    @State private var action = BuildAction.build
    @State private var output = BuildOutput()
    @State private var log = ""
    @State private var locations = [BuildLocation]()
    @State private var executing = false
    @State private var exporting = false
    @State private var exportFile: ExportFile?
    @State private var filename = ""

    init(workspace: Workspace, project: String, server: Server, secret: Binding<String>,
         builds: Bool = false, embedded: Bool = false,
         onSyncStatus: @escaping (String?) -> Void = { _ in },
         onBuildLocations: @escaping ([BuildLocation]) -> Void = { _ in },
         openBuildLocation: ((BuildLocation) -> Void)? = nil,
         showEditor: @escaping () -> Void = {}) {
        self.builds = builds
        self.embedded = embedded
        self.onSyncStatus = onSyncStatus
        self.onBuildLocations = onBuildLocations
        self.openBuildLocation = openBuildLocation
        self.showEditor = showEditor
        let keyPrefix = RemoteWorkspaceLocation.buildKey(project, server: server)
        historyKey = keyPrefix + ".history"
        _persistentJobs = AppStorage(wrappedValue: false, keyPrefix + (builds ? ".jobHelper" : ".syncHelper"))
        _profileData = AppStorage(wrappedValue: Data(), keyPrefix + ".profile")
        _selectedProfile = AppStorage(wrappedValue: "Default", keyPrefix + ".selected")
        _history = AppStorage(wrappedValue: Data(), keyPrefix + ".history")
        self.workspace = workspace
        self.project = project
        self.server = server
        _secret = secret
        let key = "sync.v1." + server.id.uuidString
        _folder = AppStorage(wrappedValue: RemoteWorkspaceLocation.defaultFolder(workspace.externalNames[project] ?? project,
                                                                                 server: server),
                             RemoteWorkspaceLocation.folderKey(server))
        _exclude = AppStorage(wrappedValue: "", key + ".exclude")
        _include = AppStorage(wrappedValue: "", key + ".include")
    }

    var body: some View {
        Group {
            if embedded {
                VStack(spacing: 0) {
                    dockHeader
                    palette.separator.frame(height: 1)
                    fields
                }
                .background(palette.terminal)
            } else {
                NavigationStack {
                    fields.navigationTitle(builds ? "Remote Builds" : "Batch Sync")
                        .toolbar { Button("Done") { dismiss() } }
                }
            }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .task(id: executing) {
            guard executing else { return }
            while !Task.isCancelled {
                if let latest = output.display() { log = latest }
                do { try await Task.sleep(nanoseconds: 200_000_000) } catch { break }
            }
        }
        .onChange(of: persistentJobs) { _ in invalidate() }
        .onChange(of: folder) { _ in invalidate() }
        .onChange(of: include) { _ in invalidate() }
        .onChange(of: exclude) { _ in invalidate() }
        .onChange(of: verifyUnchanged) { _ in invalidate() }
        .onDisappear {
            operationID = nil
            task?.cancel()
        }
        .onChange(of: phase) { if $0 == .background { task?.cancel() } }
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: .data, defaultFilename: filename) { result in
            if case .failure(let error) = result { status = error.localizedDescription }
            exportFile = nil
        }
        .confirmationDialog("Reset sync history?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset Sync History", role: .destructive) { start(.resetHistory) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Forget the saved sync history for \(server.user)@\(server.host):\(server.port) · \(server.root) / \(folder). No project files or build history will be changed. The next preview is a first sync: differing existing files require review, and remote-only files are preserved.")
        }
        .alert(builds ? "Sync and execute on server?" : "Apply reviewed changes?",
               isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
               presenting: confirmation) { reviewed in
            Button("Cancel", role: .cancel) {}
            Button(reviewed.button) { start(reviewed.request) }
        } message: { reviewed in
            Text(reviewed.message)
        }
    }

    private var dockHeader: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                Label(server.label, systemImage: "server.rack")
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 120, alignment: .leading)
                    .accessibilityLabel("SSH server \(server.label)")
                if builds {
                    Picker("Action", selection: $action) {
                        ForEach(BuildAction.allCases, id: \.self) { action in
                            Text(action == .build ? "Sync & Build" : action.rawValue).tag(action)
                        }
                    }.labelsHidden().disabled(task != nil)
                }
                operationControls
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
        }
    }

    private var fields: some View {
        Form {
            if embedded {
                if !status.isEmpty { Text(status).textSelection(.enabled) }
                if let plan { review(plan) }
                if builds {
                    commandOutput
                    DisclosureGroup("Build profile · \(selectedProfile)") { profileFieldsView }
                    buildArtifacts
                    buildHistory
                }
            }
            Section(embedded ? "Workspace" : "Saved project files") {
                Text(workspace.externalNames[project] ?? project)
                if workspace.anyDirty && !embedded {
                    Button("Save All Locally") { workspace.run { try await workspace.save() } }
                }
                if let error = workspace.error { Text(error).foregroundStyle(palette.error) }
            }
            Section {
                Text("\(server.user)@\(server.host):\(server.port) · \(server.root)")
                TextField("Dedicated subfolder", text: $folder).disabled(task != nil)
            } header: { Text("Remote workspace") } footer: {
                Text("Choose a private project folder under the SFTP root. Sync creates it when the first file is uploaded.")
            }
            if server.shell != "PowerShell" {
                Section("Optional server helper") {
                    Toggle(builds ? "Persistent jobs and server-side hashes" : "Use server-side hashes", isOn: $persistentJobs)
                    Button("Check helper capabilities") { start(.detect) }
                    if persistentJobs && builds {
                        Text("Builds use a private copy of reviewed sources. Read logs and retrieve declared outputs from Recent commands.")
                    }
                }.disabled(task != nil)
            }
            DisclosureGroup("Exclusions and verification") {
                Text("Default skips include hidden items, credentials, and \(SyncPolicy.generated.joined(separator: ", ")).")
                TextField("Additional exclude patterns, one per line", text: $exclude, axis: .vertical)
                TextField("Include hidden or generated sources, one pattern per line", text: $include, axis: .vertical)
                if builds {
                    Text(persistentJobs && server.shell != "PowerShell" ? "Builds verify SHA-256 on the server." : "Builds verify all included source files over SFTP.")
                } else {
                    Toggle("Also hash locally unchanged remote files", isOn: $verifyUnchanged)
                    Text(persistentJobs && server.shell != "PowerShell" ? "Full verification compares SHA-256 values computed on the server." : "Normal previews leave unchanged local files alone. Full verification reads their remote contents over SFTP.")
                        .font(.footnote)
                }
            }
            .disabled(task != nil)
            if !embedded {
                Section {
                    operationControls
                    if !status.isEmpty { Text(status).textSelection(.enabled) }
                }
            }
            Section {
                Button("Reset Sync History…", role: .destructive) { confirmingReset = true }
                    .disabled(task != nil || workspace.busy)
            } footer: {
                Text("Forget only the saved sync baseline for this project, server and remote folder. Local and remote files are not deleted. Recover interrupted transfers first.")
            }
            if !embedded {
                if let plan { review(plan) }
                if builds {
                    Section("Build profile") { profileFieldsView }
                    commandOutput
                    buildArtifacts
                    buildHistory
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(embedded ? palette.terminal : palette.explorer)
    }

    @ViewBuilder private var operationControls: some View {
        if task != nil {
            ProgressView()
            Button(role: .cancel) { task?.cancel() } label: {
                Text(executing ? "Disconnect (exit may be unknown)" : "Cancel Operation")
                    .frame(minHeight: embedded ? 44 : nil)
                    .contentShape(Rectangle())
            }
        } else if embedded && workspace.anyDirty {
            Button { workspace.run { try await workspace.save() } } label: {
                Text("Save All Locally").frame(minHeight: 44).contentShape(Rectangle())
            }.disabled(workspace.busy)
        } else {
            Button { start(.preview) } label: {
                Text("Preview Sync").frame(minHeight: embedded ? 44 : nil).contentShape(Rectangle())
            }.disabled(workspace.anyDirty || workspace.busy)
        }
    }

    private var canCreateProfile: Bool {
        let name = newProfile.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name.count <= 64 && profiles[name] == nil
    }

    private var profileFieldsView: some View {
        Group {
            Picker("Profile", selection: $selectedProfile) {
                ForEach(profiles.keys.sorted(), id: \.self) { Text($0) }
            }
            HStack {
                TextField("New profile name", text: $newProfile)
                Button("Create") {
                    let name = newProfile.trimmingCharacters(in: .whitespacesAndNewlines)
                    saveProfile(BuildSettings(), named: name)
                    selectedProfile = name
                    newProfile = ""
                }.disabled(!canCreateProfile)
            }
            if !embedded {
                Picker("Action", selection: $action) {
                    ForEach(BuildAction.allCases, id: \.self) { Text($0.rawValue) }
                }
            }
            TextField("Working directory (blank for project root)", text: profileFields.directory)
            TextField("Build command", text: profileFields.build, axis: .vertical)
            TextField("Test command", text: profileFields.test, axis: .vertical)
            TextField("Run command", text: profileFields.run, axis: .vertical)
            TextField("Environment references · NAME=SERVER_VARIABLE per line", text: profileFields.environment, axis: .vertical)
            Picker("Diagnostics", selection: profileFields.parser) {
                ForEach(["Rust", "Java", "Off"], id: \.self) { Text($0) }
            }
            TextField("Artifact paths from project root, one per line", text: profileFields.artifacts, axis: .vertical)
        }.disabled(task != nil)
    }

    @ViewBuilder private var commandOutput: some View {
        if executing || !log.isEmpty {
            Section("Command output · latest 64 KiB") {
                if executing {
                    Button("Interrupt foreground command (Ctrl+C)") { output.interrupt() }
                }
                Text(log).font(.caption.monospaced()).textSelection(.enabled)
                    .listRowBackground(palette.terminal)
                ForEach(locations, id: \.self) { location in
                    Button("\(location.path):\(location.line)") { open(location) }
                }
            }
        }
    }

    @ViewBuilder private var buildArtifacts: some View {
        let paths = Array(Set(settings.artifacts.split(whereSeparator: \.isNewline).map(String.init))).sorted()
        if !paths.isEmpty {
            Section("Retrieve from current remote workspace") {
                ForEach(paths, id: \.self) { path in
                    Button("Export " + path) { start(.artifact(path)) }.disabled(task != nil || !SyncPolicy.validPath(path))
                }
            }
        }
    }

    @ViewBuilder private var buildHistory: some View {
        if let records = try? JSONDecoder().decode([BuildRecord].self, from: history), !records.isEmpty {
            Section("Recent commands") {
                ForEach(records) { record in
                    VStack(alignment: .leading) {
                        Text(record.profile + " · " + record.action + " · " + record.result)
                        Text(record.started.formatted() + (record.duration.map { String(format: " · %.1f s", $0) } ?? ""))
                        if record.helperScope != nil && server.shell != "PowerShell" {
                            Text("Job " + record.jobID).font(.caption.monospaced()).textSelection(.enabled)
                            Button("Read next log · byte " + String(record.logOffset ?? 0)) { start(.readJob(record, false)) }
                            Button("Read log from start") { start(.readJob(record, true)) }
                            Button("Cancel remote job", role: .destructive) { start(.cancelJob(record)) }
                            ForEach(record.artifactPaths ?? [], id: \.self) { path in
                                Button("Export job artifact · " + path) { start(.jobArtifact(record, path)) }
                            }
                        }
                        Text(record.root + " · " + record.snapshot).font(.caption).textSelection(.enabled)
                    }.buttonStyle(.borderless).disabled(task != nil)
                }
            }
        }
    }

    private func open(_ location: BuildLocation) {
        if let openBuildLocation { openBuildLocation(location); return }
        workspace.run {
            let path = [project] + location.path.components(separatedBy: "/")
            try await workspace.load(path)
            let range = try location.selection(in: workspace.text as NSString)
            NotificationCenter.default.post(name: SourceEditor.command, object: "Unfold")
            workspace.select(path, range: range)
            showEditor()
        }
    }

    @ViewBuilder private func review(_ plan: SyncPlan) -> some View {
        Section("Preview · " + plan.destination) {
            if let tx = plan.pending {
                Text("Interrupted transfer · " + tx.path)
                DisclosureGroup("Recovery paths") {
                    Text(tx.previous).textSelection(.enabled)
                    Text(tx.stage).textSelection(.enabled)
                    Text("These paths are relative to the remote workspace. Recovery checks both versions before publishing or cleaning up.").font(.footnote)
                }
                Button("Recover Interrupted Transfer") { start(.recover(plan)) }
            } else {
                Text(summary(plan))
                Button(builds ? "Sync & " + action.rawValue + "…" : "Apply Reviewed Sync…") { confirm(plan) }
                    .disabled(workspace.anyDirty || workspace.busy || (builds && (settings.profile(action).command.isEmpty ||
                        plan.rows.contains { $0.masksSource || $0.action == .blocked || ($0.needsChoice && !choices.contains($0.path)) })))
            }
        }.disabled(task != nil)
        if plan.pending == nil {
            ForEach([SyncAction.upload, .conflict, .deletion, .blocked, .remoteOnly, .excluded, .identical, .unchanged, .forgotten], id: \.self) { action in
                let rows = plan.rows.filter { $0.action == action }
                if !rows.isEmpty {
                    DisclosureGroup("\(action.rawValue) · \(rows.count)") {
                        ForEach(rows) { row in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.path).font(.body.monospaced())
                                if !row.note.isEmpty { Text(row.note).font(.caption) }
                                if row.needsChoice {
                                    Text("Baseline \(abbreviation(row.baseline)) · Local \(abbreviation(row.local)) · Remote \(abbreviation(row.remote))")
                                        .font(.caption)
                                    Toggle(row.local == nil ? "Delete reviewed remote file" : "Use saved local version",
                                           isOn: Binding(get: { choices.contains(row.path) }, set: { selected in
                                        if selected { choices.insert(row.path) } else { choices.remove(row.path) }
                                    }))
                                }
                            }
                        }
                    }.disabled(task != nil)
                }
            }
        }
    }

    private func abbreviation(_ hash: String?) -> String { hash.map { String($0.prefix(10)) } ?? "absent" }

    private func summary(_ plan: SyncPlan) -> String {
        let selected = plan.rows.filter { $0.action == .upload || ($0.needsChoice && choices.contains($0.path)) }
        let uploads = selected.filter { $0.local != nil }
        let preserved = plan.rows.filter { $0.needsChoice && !choices.contains($0.path) }.count
        return "\(uploads.count) uploads (\(uploads.reduce(0) { $0 + $1.bytes }) bytes), \(selected.count - uploads.count) deletions. \(preserved) reviewed paths kept on the server."
    }

    private func confirm(_ plan: SyncPlan) {
        let description = summary(plan) + "\n" + plan.destination
        if builds {
            let action = action, settings = settings
            confirmation = SyncConfirmation(
                request: .command(plan, choices, action, selectedProfile, settings),
                button: action.rawValue, message: description + "\n" + settings.profile(action).command)
        } else {
            confirmation = SyncConfirmation(request: .apply(plan, choices), button: "Apply", message: description)
        }
    }

    private func invalidate() {
        task?.cancel()
        plan = nil
        confirmation = nil
        choices.removeAll()
        status = ""
        onSyncStatus(nil)
    }

    private func start(_ request: SyncRequest) {
        guard task == nil, workspace.project == project else { return }
        let folder = folder, exclude = exclude, include = include, verify = builds || verifyUnchanged
        let server = server, password = secret, project = project
        let id = UUID()
        let historyKey = historyKey
        let useHelper = persistentJobs && server.shell != "PowerShell"
        let stream = BuildOutput()
        if case .command = request {
            displayedJob = nil
            output = stream
            log = ""
            locations = []
            onBuildLocations([])
        }
        operationID = id
        plan = nil
        choices.removeAll()
        status = "Connecting to \(server.host)…"
        if let syncStatus = request.syncStatus { onSyncStatus(syncStatus) }
        task = Task { @MainActor in
            defer { executing = false; operationID = nil; task = nil }
            do {
                let policy = try SyncPolicy(exclude: exclude, include: include, verifyUnchanged: verify)
                let job = SSHJob()
                if case .detect = request {
                    status = try await job.run(server, secret: password) { try PersistentJobClient(client: $0).detect() }
                    return
                }
                let requiresSaved: Bool
                switch request {
                case .readJob, .cancelJob, .jobArtifact: requiresSaved = false
                default: requiresSaved = true
                }
                let root = try await workspace.syncProjectURL(project, requiresSaved: requiresSaved)
                let result = try await job.run(server, secret: password) { client -> SyncOutcome in
                    let scoped = root.startAccessingSecurityScopedResource()
                    defer { if scoped { root.stopAccessingSecurityScopedResource() } }
                    let files = try SyncFiles(root: root, client: client, profileRoot: server.root, folder: folder,
                                              checkCancellation: job.checkCancellation)
                    defer {
                        if server.shell != "PowerShell", (try? files.kind("")) == .directory {
                            RemoteWorkspaceLocation(project: project, server: server, folder: folder)
                                .rememberResolved(files.destination, hostKey: files.hostKey)
                        }
                    }
                    let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("ProjectSync-v1", isDirectory: true)
                    let store = try SyncStore(directory: directory, workspace: [project, files.localID],
                                              endpoint: [server.id.uuidString, server.host.lowercased(), String(server.port),
                                                         server.user, files.hostKey, files.destination])
                    var lastUpdate = -Double.infinity
                    let engine = SyncEngine(files: files, store: store, policy: policy) { message in
                        let now = ProcessInfo.processInfo.systemUptime
                        guard now - lastUpdate >= 0.15 else { return }
                        lastUpdate = now
                        Task { @MainActor in if operationID == id { status = message } }
                    }
                    let helper = PersistentJobClient(client: client)
                    switch request {
                    case .readJob(let record, _), .cancelJob(let record), .jobArtifact(let record, _):
                        guard server.shell != "PowerShell", record.helperScope == store.scope else {
                            throw SyncFailure("Select the original project, verified server and remote folder for this job.")
                        }
                    default:
                        if useHelper {
                            _ = try helper.detect()
                            files.helper = helper
                        }
                    }
                    switch request {
                    case .detect: return .message(try helper.detect())
                    case .cancelJob(let record):
                        let reply = try helper.call(["op": "cancel", "id": record.jobID])
                        return .message(reply.state == "running" ? "Cancellation requested. Read the log to confirm the result." : "Job state · " + (reply.state ?? "unknown"))
                    case .jobArtifact(let record, let path):
                        return .artifact(path, try helper.artifact(record, path: path))
                    case .readJob(let record, let restart):
                        let (updated, bytes) = try helper.readLog(record, restart: restart, check: job.checkCancellation)
                        try updated.save(key: historyKey)
                        return .jobLog(updated, bytes, restart)
                    case let .artifact(path):
                        guard SyncPolicy.validPath(path) else { throw SyncFailure("Invalid artifact path.") }
                        let buffer = SSHBuffers()
                        try buffer.files(client, server: server, path: [folder] + path.components(separatedBy: "/"), op: Int32(WS_GET))
                        guard try files.hash(path) == syncDigest(buffer.bytes) else {
                            throw SyncFailure("Artifact changed during download. Retry after the remote writer finishes.")
                        }
                        return .artifact(path, buffer.bytes)
                    case let .command(plan, choices, action, profileName, settings):
                        let record = try settings.execute(action, profileName: profileName, plan: plan, choices: choices,
                                                          engine: engine, client: client, windows: server.shell == "PowerShell",
                                                          output: stream, historyKey: historyKey) {
                            Task { @MainActor in
                                guard operationID == id else { return }
                                executing = true
                                status = action.rawValue + " running…"
                                onSyncStatus("Build snapshot verified")
                            }
                        }
                        return .built(record, Set(plan.rows.filter { $0.local != nil }.map(\.path)), settings)
                    case .preview: return .preview(try engine.preview(), files.payload.read)
                    case let .apply(plan, choices): return .applied(try engine.apply(plan, choices: choices))
                    case .recover(let plan): try engine.recover(plan); return .recovered
                    case .resetHistory: try engine.resetHistory(); return .historyReset
                    }
                }
                try Task.checkCancellation()
                guard operationID == id else { return }
                switch result {
                case .message(let message): status = message
                case .jobLog(let record, let bytes, let restart):
                    if displayedJob != record.id || restart { jobTail = Data() }
                    displayedJob = record.id
                    jobTail.append(bytes)
                    jobTail = Data(jobTail.suffix(65536))
                    log = String(decoding: jobTail, as: UTF8.self)
                    locations = record.jobLocations ?? []
                    onBuildLocations(locations)
                    status = record.result + " · read through byte " + String(record.logOffset ?? 0)

                case let .artifact(path, bytes):
                    filename = path.components(separatedBy: "/").last ?? "artifact"
                    exportFile = ExportFile(bytes)
                    exporting = true
                    status = "Downloaded \(bytes.count) bytes."
                case let .built(record, sources, settings):
                    if let latest = stream.display() { log = latest }
                    locations = BuildLocation.parse(log, root: record.root, directory: settings.directory, parser: settings.parser).filter { sources.contains($0.path) }
                    onBuildLocations(locations)
                    status = record.action + " · " + record.result
                    onSyncStatus("Last build snapshot verified")
                case let .preview(reviewed, read):
                    plan = reviewed
                    status = reviewed.pending == nil ? "Preview read \(read) remote file bytes. Conflicts and deletions default to keeping the server version." : "Recovery required."
                    onSyncStatus(reviewed.pending == nil ? "Review sync" : "Sync recovery required")
                case .applied(let result):
                    status = "Verified \(result.uploaded) uploads (\(result.bytes) bytes) and \(result.deleted) deletions. Kept \(result.kept) unselected conflicts or deletions."
                    onSyncStatus(result.kept == 0 ? "Last sync completed" : "Last sync kept conflicts or deletions")
                case .recovered:
                    status = "Interrupted transfer reconciled. Preview again to continue."
                    onSyncStatus("Sync recovered · preview again")
                case .historyReset:
                    status = "Sync history reset for this remote workspace. No project files were changed. Preview again before syncing."
                    onSyncStatus(nil)
                }
            } catch is HostChallenge {
                guard operationID == id else { return }
                status = "Host verification required. Return to the server profile and use Test Connection to verify the fingerprint, then retry."
                if request.syncStatus != nil, folder == self.folder { onSyncStatus("Verify SSH host") }
            } catch {
                guard operationID == id else { return }
                status = Task.isCancelled ? "Connection cancelled. Check the server for unfinished work before retrying." : error.localizedDescription
                if request.syncStatus != nil, folder == self.folder {
                    onSyncStatus(Task.isCancelled ? "Sync cancelled" : "Sync needs review")
                }
            }
        }
    }
}
