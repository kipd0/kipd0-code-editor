import SwiftUI

private enum SyncRequest {
    case preview, apply(SyncPlan, Set<String>), recover(SyncPlan)
}

private enum SyncOutcome {
    case preview(SyncPlan, UInt64), applied(SyncResult), recovered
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
    @State private var verifyUnchanged = false
    @State private var plan: SyncPlan?
    @State private var choices = Set<String>()
    @State private var task: Task<Void, Never>?
    @State private var operationID: UUID?
    @State private var status = ""
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    init(workspace: Workspace, project: String, server: Server, secret: Binding<String>) {
        self.workspace = workspace
        self.project = project
        self.server = server
        _secret = secret
        let key = "sync.v1." + server.id.uuidString
        let label = "kipd0-" + (workspace.externalNames[project] ?? project)
        _folder = AppStorage(wrappedValue: SyncPolicy.validName(label) ? label : "kipd0-" + server.id.uuidString, key + ".folder")
        _exclude = AppStorage(wrappedValue: "", key + ".exclude")
        _include = AppStorage(wrappedValue: "", key + ".include")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Saved project files") {
                    Text(workspace.externalNames[project] ?? project)
                    if workspace.anyDirty {
                        Button("Save All Locally") { workspace.run { try await workspace.save() } }
                        if let error = workspace.error { Text(error).foregroundStyle(.red) }
                    }
                }
                Section {
                    Text("\(server.user)@\(server.host):\(server.port) · \(server.root)")
                    TextField("Dedicated subfolder", text: $folder).disabled(task != nil)
                } header: { Text("Remote workspace") } footer: {
                    Text("Choose a private project folder under the SFTP root. Sync creates it when the first file is uploaded.")
                }
                DisclosureGroup("Exclusions and verification") {
                    Text("Default skips include hidden items, credentials, and \(SyncPolicy.generated.joined(separator: ", ")).")
                    TextField("Additional exclude patterns, one per line", text: $exclude, axis: .vertical)
                    TextField("Include hidden or generated sources, one pattern per line", text: $include, axis: .vertical)
                    Toggle("Also hash locally unchanged remote files", isOn: $verifyUnchanged)
                    Text("Normal previews leave unchanged local files alone. Full verification reads their remote contents over SFTP.")
                        .font(.footnote)
                }
                .disabled(task != nil)
                Section {
                    Button("Preview Sync") { start(.preview) }
                        .disabled(task != nil || workspace.anyDirty || workspace.busy)
                    if task != nil {
                        ProgressView()
                        Button("Cancel Operation", role: .cancel) { task?.cancel() }
                    }
                    if !status.isEmpty { Text(status).textSelection(.enabled) }
                }
                if let plan { review(plan) }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle("Batch Sync")
            .toolbar { Button("Done") { dismiss() } }
            .onChange(of: folder) { _ in invalidate() }
            .onChange(of: include) { _ in invalidate() }
            .onChange(of: exclude) { _ in invalidate() }
            .onChange(of: verifyUnchanged) { _ in invalidate() }
            .onDisappear { task?.cancel() }
            .onChange(of: phase) { if $0 == .background { task?.cancel() } }
            .alert("Apply reviewed changes?", isPresented: $confirming) {
                Button("Cancel", role: .cancel) {}
                Button("Apply") { if let plan { start(.apply(plan, choices)) } }
            } message: {
                if let plan { Text(summary(plan) + "\n" + plan.destination) }
            }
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
                Button("Apply Reviewed Sync…") { confirming = true }
                    .disabled(workspace.anyDirty || workspace.busy)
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

    private func invalidate() {
        task?.cancel()
        plan = nil
        choices.removeAll()
        status = ""
    }

    private func start(_ request: SyncRequest) {
        guard task == nil, workspace.project == project else { return }
        let folder = folder, exclude = exclude, include = include, verify = verifyUnchanged
        let server = server, password = secret, project = project
        let id = UUID()
        operationID = id
        plan = nil
        choices.removeAll()
        status = "Connecting to \(server.host)…"
        task = Task { @MainActor in
            defer { operationID = nil; task = nil }
            do {
                let policy = try SyncPolicy(exclude: exclude, include: include, verifyUnchanged: verify)
                let root = try await workspace.syncProjectURL(project)
                let job = SSHJob()
                let result = try await job.run(server, secret: password) { client -> SyncOutcome in
                    let scoped = root.startAccessingSecurityScopedResource()
                    defer { if scoped { root.stopAccessingSecurityScopedResource() } }
                    let files = try SyncFiles(root: root, client: client, profileRoot: server.root, folder: folder,
                                              checkCancellation: job.checkCancellation)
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
                    switch request {
                    case .preview: return .preview(try engine.preview(), files.payload.read)
                    case let .apply(plan, choices): return .applied(try engine.apply(plan, choices: choices))
                    case .recover(let plan): try engine.recover(plan); return .recovered
                    }
                }
                try Task.checkCancellation()
                switch result {
                case let .preview(reviewed, read):
                    plan = reviewed
                    status = reviewed.pending == nil ? "Preview read \(read) remote file bytes. Conflicts and deletions default to keeping the server version." : "Recovery required."
                case .applied(let result):
                    status = "Verified \(result.uploaded) uploads (\(result.bytes) bytes) and \(result.deleted) deletions. Kept \(result.kept) unselected conflicts or deletions."
                case .recovered: status = "Interrupted transfer reconciled. Preview again to continue."
                }
            } catch is HostChallenge {
                status = "Host verification required. Return to the server profile and use Test Connection to verify the fingerprint, then retry."
            } catch {
                status = Task.isCancelled ? "Cancelled. Reconnect and preview to recover and continue." : error.localizedDescription
            }
        }
    }
}
