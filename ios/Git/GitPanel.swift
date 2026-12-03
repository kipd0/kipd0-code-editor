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
                Button("Pull · Fast-forward Only") { edit(.sync(false, login), "Pull complete.") }
                Button("Push Current Branch") { edit(.sync(true, login), "Push complete.") }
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
        if case .sync = change { transfer = true } else { transfer = false }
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
