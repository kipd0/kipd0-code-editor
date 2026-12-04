import SwiftUI

struct GitSelection: Identifiable {
    var project: String?
    var id: String { project.map { "project/" + $0 } ?? "clone" }
}

struct GitPanel: View {
    @ObservedObject var workspace: Workspace
    let selection: GitSelection
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.workbenchPalette) private var palette
    @State private var snapshot: GitSnapshot?
    @State private var projectName = ""
    @State private var login = GitLogin()
    @State private var branchName = ""
    @AppStorage("gitAuthor") private var author = ""
    @AppStorage("gitEmail") private var email = ""
    @State private var message = ""
    @State private var notice = ""
    @State private var transferring = false
    @State private var operation: Task<Void, Never>?
    @State private var patch: PatchPreview?
    private let git = GitService.shared

    struct PatchPreview: Identifiable {
        let id = UUID()
        let path: String
        let text: String
    }

    var body: some View {
        NavigationStack {
            Form {
                if let project = selection.project {
                    if let snapshot {
                        if snapshot.initialized {
                            Section {
                                WorkbenchScreenRow(title: project, detail: branchDescription(snapshot), symbol: "arrow.triangle.branch")
                                NavigationLink {
                                    GitHistoryView(workspace: workspace, project: project, branches: snapshot.branches,
                                                   trackingBranches: snapshot.trackingBranches)
                                } label: {
                                    WorkbenchScreenRow(title: "Commit History", symbol: "clock.arrow.circlepath")
                                }
                            }
                            .workbenchRow()
                            changes(snapshot)
                            branches(snapshot)
                            remote(snapshot)
                        } else {
                            Section {
                                WorkbenchScreenRow(title: project, detail: "No Git repository", symbol: "folder")
                                Button("Initialize Repository") { edit(.initialize, "Initialized repository.") }
                            }
                            .workbenchRow()
                        }
                    } else {
                        Button("Read Repository") { run { try await refresh(project) } }.workbenchRow()
                    }
                } else {
                    Section("Destination in Projects") { TextField("New project name", text: $projectName) }.workbenchRow()
                    connection
                    Button("Clone Repository") {
                        run(transfer: true) {
                            let root = try await workspace.gitProjectURL(projectName)
                            try await git.clone(login, to: root)
                            try await workspace.refreshProjects()
                            dismiss()
                        }
                    }
                    .disabled(projectName.isEmpty || login.url.isEmpty)
                    .workbenchRow()
                }
            }
            .workbenchList()
            .disabled(operation != nil)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if operation != nil || !notice.isEmpty {
                    WorkbenchOperationFooter(message: operation == nil ? notice : "Working…",
                                             inProgress: operation != nil, cancelTitle: "Cancel Transfer",
                                             cancel: transferring && operation != nil ? { operation?.cancel() } : nil)
                }
            }
            .navigationTitle(selection.project == nil ? "Clone Repository" : "Source Control")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(operation != nil) }
            }
        }
        .autocorrectionDisabled().textInputAutocapitalization(.never)
        .interactiveDismissDisabled(operation != nil)
        .onAppear {
            if let name = selection.project, snapshot == nil { run { try await refresh(name) } }
        }
        .sheet(item: $patch) { preview in
            NavigationStack {
                WorkbenchLogOutput(text: preview.text.isEmpty ? "No textual changes." : preview.text, wrap: false)
                    .workbenchList()
                    .navigationTitle(preview.path)
                    .toolbar { Button("Done") { patch = nil } }
            }
        }
    }

    private func branchDescription(_ state: GitSnapshot) -> String {
        if let branch = state.branches.first(where: { $0.flags == 1 }) { return branch.path }
        return state.branches.isEmpty ? "No commits" : "Current branch unavailable"
    }

    private func changes(_ state: GitSnapshot) -> some View {
        Group {
            Section("Changes") {
                if state.changes.isEmpty {
                    Label("Working tree clean", systemImage: "checkmark.circle")
                        .foregroundStyle(palette.success)
                }
                ForEach(state.changes) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: entry.path).font(.body.monospaced()).foregroundStyle(palette.primary)
                        if entry.flags & 4 != 0 {
                            Label("Unresolved conflict", systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(palette.warning)
                        } else {
                            if entry.flags & 2 != 0 { changeButtons(entry.path, staged: false) }
                            if entry.flags & 1 != 0 { changeButtons(entry.path, staged: true) }
                        }
                    }
                }
                Button("Refresh Status") { if let project = selection.project { run { try await refresh(project) } } }
            }
            .workbenchRow()
            Section("Commit staged files") {
                TextField("Author name", text: $author)
                TextField("Author email", text: $email).keyboardType(.emailAddress)
                TextField("Commit message", text: $message)
                Button("Commit") { edit(.commit(author, email, message), "Committed staged files.") }
                    .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              author.isEmpty || email.isEmpty || !state.changes.contains { $0.flags & 1 != 0 })
            }
            .workbenchRow()
        }
    }
    private func changeButtons(_ path: String, staged: Bool) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            Button {
                run {
                    guard let project = selection.project else { return }
                    let root = try await workspace.gitProjectURL(project)
                    let text = try await git.diff(root, path: path, staged: staged)
                    patch = PatchPreview(path: path, text: text)
                }
            } label: {
                Text(staged ? "Staged diff" : "Working diff").frame(minHeight: 44).contentShape(Rectangle())
            }
            Button {
                edit(.stage(path, !staged), staged ? "File unstaged." : "File staged.")
            } label: {
                Text(staged ? "Unstage" : "Stage").frame(minHeight: 44).contentShape(Rectangle())
            }
        }.buttonStyle(.borderless).font(.callout)
    }
    private func branches(_ state: GitSnapshot) -> some View {
        Section("Local branches") {
            ForEach(state.branches) { branch in
                if branch.flags == 1 { Label(branch.path, systemImage: "checkmark") }
                else { Button("Switch to " + branch.path) { edit(.branch(branch.path, false), "Switched branch.") } }
            }
            if state.branches.isEmpty { Text("Make the first commit to create a branch.") }
            TextField("New branch name", text: $branchName)
            Button("Create Branch at HEAD") { edit(.branch(branchName, true), "Created branch.") }
                .disabled(branchName.isEmpty || state.branches.isEmpty)
        }.workbenchRow()
    }
    private var connection: some View {
        Section("HTTPS connection") {
            TextField("Repository URL", text: $login.url).keyboardType(.URL)
                .onChange(of: login.url) { _ in login.password = "" }
            TextField("Username", text: $login.user)
            SecureField("Password or scoped token", text: $login.password)
            Button("Save Credential in Keychain") {
                run { try await git.credential(login, save: true); login.password = ""; notice = "Credential saved." }
            }.disabled(login.password.isEmpty || login.user.isEmpty)
            Button("Forget Saved Credential") {
                run { try await git.credential(login, save: false); login.password = ""; notice = "Credential removed." }
            }.disabled(login.user.isEmpty)
        }.workbenchRow()
    }
    @ViewBuilder private func remote(_ state: GitSnapshot) -> some View {
        connection
        Section("Origin · current branch") {
            Button("Set Origin URL") { edit(.origin(login.url), "Updated origin.") }
                .disabled(login.url.isEmpty || login.url == state.origin)
            Group {
                Button("Fetch Current Branch") { edit(.transfer(.fetch, login), "Fetch complete. See the origin branch in Commit History.") }
                Button("Pull · Fast-forward Only") { edit(.transfer(.pull, login), "Pull complete.") }
                Button("Push Current Branch") { edit(.transfer(.push, login), "Push complete.") }
            }.disabled(state.origin.isEmpty || state.origin != login.url || state.branches.isEmpty)
        }.workbenchRow()
    }

    @MainActor private func refresh(_ project: String) async throws {
        let root = try await workspace.gitProjectURL(project)
        let current = try await git.snapshot(root)
        if snapshot == nil || snapshot?.origin != current.origin { login.url = current.origin }
        snapshot = current
    }

    @MainActor private func edit(_ change: GitEdit, _ success: String) {
        guard let project = selection.project else { return }
        let transfer: Bool
        if case .transfer = change { transfer = true } else { transfer = false }
        run(transfer: transfer) {
            let root = try await workspace.gitProjectURL(project)
            try await git.apply(change, at: root)
            if case .commit = change { message = "" }
            try await refresh(project)
            notice = success
        }
    }

    @MainActor private func run(transfer: Bool = false, _ action: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        notice = ""
        transferring = transfer
        operation = Task {
            defer { operation = nil }
            do { try await action() }
            catch { notice = error.localizedDescription }
        }
    }
}

private struct GitHistoryView: View {
    let workspace: Workspace
    let project: String
    let branches: [GitEntry]
    let trackingBranches: [GitEntry]
    @Environment(\.workbenchPalette) private var palette

    private struct Request: Equatable {
        var id = UUID()
        var target = GitHistoryTarget.head
        var offset = 0
        var tip = ""
    }

    @State private var request = Request()
    @State private var commits: [GitCommit] = []
    @State private var more = false
    @State private var loading = true
    @State private var failure: String?

    var body: some View {
        let current = request
        List {
            Picker("Branch", selection: Binding(get: { request.target }, set: { reload($0) })) {
                Text("Current HEAD").tag(GitHistoryTarget.head)
                ForEach(branches) { Text(verbatim: $0.path).tag(GitHistoryTarget.local($0.path)) }
                ForEach(trackingBranches) { branch in
                    Text("\(branch.path) (fetched)").tag(GitHistoryTarget.tracking(branch.path))
                }
            }.workbenchRow()
            ForEach(commits) { commit in
                NavigationLink {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(verbatim: commit.id).font(.caption.monospaced()).foregroundStyle(palette.accent)
                            Text(verbatim: commit.author).font(.headline)
                            Text(commit.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(palette.secondary)
                            Rectangle().fill(palette.separator).frame(height: 1)
                            Text(verbatim: commit.message.isEmpty ? "No commit message" : commit.message)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled).padding()
                    }
                    .workbenchList()
                    .navigationTitle("Commit")
                } label: {
                    let date = commit.date.formatted(date: .abbreviated, time: .shortened)
                    WorkbenchScreenRow(title: commit.subject,
                                       detail: "\(commit.id.prefix(12)) · \(commit.author) · \(date)",
                                       symbol: "arrow.triangle.branch")
                }
                .workbenchRow()
            }
            if loading {
                ProgressView("Reading local commits…")
            } else if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("Retry") { load(request.target, offset: request.offset, tip: request.tip) }
            } else if commits.isEmpty {
                Text("No commits yet.").foregroundStyle(.secondary)
            } else if more {
                if commits.count < Int(WG_HISTORY_LIMIT), let tip = commits.first?.id {
                    Button("Load More Commits") { load(request.target, offset: commits.count, tip: tip) }
                } else {
                    Text("Showing the first \(Int(WG_HISTORY_LIMIT)) commits.").foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.plain)
        .workbenchList()
        .navigationTitle("Commit History")
        .toolbar { Button("Refresh") { reload(request.target) }.disabled(loading) }
        .task(id: current) { await read(current) }
    }

    private func reload(_ target: GitHistoryTarget) {
        commits = []
        more = false
        load(target, offset: 0, tip: "")
    }

    private func load(_ target: GitHistoryTarget, offset: Int, tip: String) {
        failure = nil
        loading = true
        request = Request(target: target, offset: offset, tip: tip)
    }

    @MainActor private func read(_ current: Request) async {
        guard loading, request == current else { return }
        do {
            let root = try await workspace.gitProjectURL(project)
            let page = try await GitService.shared.history(root, target: current.target, tip: current.tip, offset: current.offset)
            guard !Task.isCancelled, request == current else { return }
            commits.append(contentsOf: page.commits)
            more = page.more
        } catch {
            guard !Task.isCancelled, request == current else { return }
            failure = error.localizedDescription
        }
        loading = false
    }
}
