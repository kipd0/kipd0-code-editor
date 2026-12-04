import SwiftUI

struct GitSelection: Identifiable {
    var project: String?
    var id: String { project.map { "project/" + $0 } ?? "clone" }
}

struct GitPanel: View {
    @ObservedObject var workspace: Workspace
    let selection: GitSelection
    @Environment(\.dismiss) private var dismiss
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
                            NavigationLink("Commit History") {
                                GitHistoryView(workspace: workspace, project: project, branches: snapshot.branches,
                                               trackingBranches: snapshot.trackingBranches)
                            }
                            changes(snapshot)
                            branches(snapshot)
                            remote(snapshot)
                        } else {
                            Button("Initialize Repository") { edit(.initialize, "Initialized repository.") }
                        }
                    } else {
                        Button("Read Repository") { run { try await refresh(project) } }
                    }
                } else {
                    Section("Destination in Projects") { TextField("New project name", text: $projectName) }
                    connection
                    Button("Clone Repository") {
                        run(transfer: true) {
                            let root = try await workspace.gitProjectURL(projectName)
                            try await git.clone(login, to: root)
                            try await workspace.refreshProjects()
                            dismiss()
                        }
                    }.disabled(projectName.isEmpty || login.url.isEmpty)
                }
            }
            .disabled(operation != nil)
            .safeAreaInset(edge: .bottom) {
                if operation != nil {
                    HStack {
                        ProgressView()
                        Text("Working…")
                        Spacer()
                        if transferring { Button("Cancel transfer") { operation?.cancel() } }
                    }
                        .padding().background(.bar)
                } else if !notice.isEmpty {
                    Text(notice).font(.callout).textSelection(.enabled).padding().background(.bar)
                }
            }
            .navigationTitle(selection.project ?? "Clone Repository")
            .navigationBarTitleDisplayMode(.inline)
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
                ScrollView([.horizontal, .vertical]) {
                    Text(verbatim: preview.text.isEmpty ? "No textual changes." : preview.text)
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled).padding()
                }
                .navigationTitle(preview.path).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { patch = nil } }
            }
        }
    }

    private func changes(_ state: GitSnapshot) -> some View {
        Group {
            Section("Changes") {
                if state.changes.isEmpty { Text("Working tree clean") }
                ForEach(state.changes) { entry in
                    VStack(alignment: .leading) {
                        Text(verbatim: entry.path).font(.body.monospaced())
                        if entry.flags & 4 != 0 { Text("Unresolved conflict") }
                        else {
                            if entry.flags & 2 != 0 { changeButtons(entry.path, staged: false) }
                            if entry.flags & 1 != 0 { changeButtons(entry.path, staged: true) }
                        }
                    }
                }
                Button("Refresh Status") { if let project = selection.project { run { try await refresh(project) } } }
            }
            Section("Commit staged files") {
                TextField("Author name", text: $author)
                TextField("Author email", text: $email).keyboardType(.emailAddress)
                TextField("Commit message", text: $message)
                Button("Commit") { edit(.commit(author, email, message), "Committed staged files.") }
                    .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              author.isEmpty || email.isEmpty || !state.changes.contains { $0.flags & 1 != 0 })
            }
        }
    }
    private func changeButtons(_ path: String, staged: Bool) -> some View {
        HStack {
            Button(staged ? "Staged diff" : "Working diff") {
                run {
                    guard let project = selection.project else { return }
                    let root = try await workspace.gitProjectURL(project)
                    let text = try await git.diff(root, path: path, staged: staged)
                    patch = PatchPreview(path: path, text: text)
                }
            }
            Spacer()
            Button(staged ? "Unstage" : "Stage") { edit(.stage(path, !staged), staged ? "File unstaged." : "File staged.") }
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
        }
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
        }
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
        }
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
            }
            ForEach(commits) { commit in
                NavigationLink {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(verbatim: commit.id).font(.caption.monospaced())
                            Text(verbatim: commit.author)
                            Text(commit.date.formatted(date: .abbreviated, time: .shortened))
                            Divider()
                            Text(verbatim: commit.message.isEmpty ? "No commit message" : commit.message)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled).padding()
                    }
                    .navigationTitle("Commit").navigationBarTitleDisplayMode(.inline)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: commit.subject).font(.headline).lineLimit(2)
                        Text(verbatim: "\(commit.id.prefix(12)) · \(commit.author)").lineLimit(1)
                        Text(commit.date.formatted(date: .abbreviated, time: .shortened))
                    }
                    .foregroundStyle(.primary)
                }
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
        .navigationTitle("Commit History").navigationBarTitleDisplayMode(.inline)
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
