import SwiftUI

@MainActor
final class GitHubOperation: ObservableObject {
    @Published private(set) var busy = false
    @Published var message = ""
    private var task: Task<Void, Never>?
    private var writing = false

    func run(write: Bool = false, _ action: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        busy = true
        writing = write
        message = ""
        task = Task {
            defer { task = nil; busy = false }
            do { try await action() }
            catch {
                if Task.isCancelled {
                    message = writing ? "Request canceled. Check GitHub before trying the action again." : "Canceled."
                } else {
                    message = error.localizedDescription
                }
            }
        }
    }

    func cancel() { task?.cancel() }
}

struct GitHubActivity: ViewModifier {
    @ObservedObject var operation: GitHubOperation

    func body(content: Content) -> some View {
        content.disabled(operation.busy)
            .safeAreaInset(edge: .bottom) {
                if operation.busy || !operation.message.isEmpty {
                    HStack {
                        if operation.busy {
                            ProgressView()
                            Text("Contacting GitHub…")
                            Spacer()
                            Button("Cancel request") { operation.cancel() }
                        } else {
                            Text(verbatim: operation.message).textSelection(.enabled)
                            Spacer()
                        }
                    }
                    .font(.callout)
                    .padding()
                    .background(.bar)
                }
            }
            .onDisappear { operation.cancel() }
    }
}

struct GitHubPagedList<Item: Identifiable, Row: View>: View {
    let title: String
    let fetch: (Int) async throws -> GitHubPage<Item>
    @ViewBuilder let row: (Item) -> Row
    @StateObject private var operation = GitHubOperation()
    @State private var items: [Item] = []
    @State private var next: Int? = 1
    @State private var loaded = false

    var body: some View {
        List {
            ForEach(items, content: row)
            if loaded && items.isEmpty && next == nil { Text("No items").foregroundStyle(.secondary) }
            if let next, next > 1 {
                Button("Load next page") { load(next) }
            }
        }
        .navigationTitle(title)
        .modifier(GitHubActivity(operation: operation))
        .toolbar { Button("Refresh") { load(1) }.disabled(operation.busy) }
        .task { if !loaded { load(1) } }
    }

    private func load(_ page: Int) {
        operation.run {
            let result = try await fetch(page)
            try Task.checkCancellation()
            var seen = Set(page == 1 ? [] : items.map(\.id))
            let unique = result.items.filter { seen.insert($0.id).inserted }
            items = page == 1 ? unique : items + unique
            next = result.next
            loaded = true
        }
    }
}

struct GitHubDashboard: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @StateObject private var operation = GitHubOperation()
    @State private var connection: Connection?
    @State private var stored = false
    @State private var tokenInput = ""
    @State private var remember = true
    @State private var lookup = ""
    @State private var selected: GitHubRepository?
    @State private var showingRepository = false
    private let keychain = DeviceKeychainItem(service: "org.kipd0.Workbench.github", account: "api.github.com")

    private struct Connection {
        let api: GitHubAPI
        let user: GitHubUser
        let token: String
    }

    var body: some View {
        NavigationStack {
            Form {
                if let connection {
                    Section {
                        Text("Connected as \(connection.api.display(connection.user.login))")
                        NavigationLink("Browse repositories") {
                            GitHubPagedList(title: "Repositories", fetch: { try await connection.api.repositories(page: $0) }) { repo in
                                NavigationLink {
                                    repository(repo, connection: connection)
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(verbatim: connection.api.display(repo.fullName))
                                        Text(repo.private ? "Private" : "Public").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        TextField("owner/name", text: $lookup)
                        Button("Open Repository") {
                            operation.run {
                                let repo = try await connection.api.repository(named: lookup)
                                try Task.checkCancellation()
                                selected = repo
                                showingRepository = true
                            }
                        }.disabled(lookup.isEmpty)
                    }
                    Section {
                        Button(stored ? "Sign Out and Remove Saved Token" : "Sign Out", role: .destructive) {
                            clearConnection()
                        }
                        if stored { revokeLink }
                    }
                } else {
                    Section {
                        if stored {
                            Button("Use Saved Token") {
                                operation.run {
                                    guard let data = try keychain.read() else {
                                        stored = false
                                        throw GitHubError(message: "There is no saved GitHub token.")
                                    }
                                    try await connect(String(decoding: data, as: UTF8.self), save: false, usingSaved: true)
                                }
                            }
                            Button("Remove Saved Token", role: .destructive) { clearConnection() }
                        }
                        SecureField("GitHub token", text: $tokenInput)
                        Toggle("Remember on this device", isOn: $remember)
                        Button("Connect") {
                            let token = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            tokenInput = ""
                            operation.run { try await connect(token, save: remember, usingSaved: false) }
                        }.disabled(tokenInput.isEmpty)
                    } header: {
                        Text("Personal access token")
                    } footer: {
                        Text("GitHub is optional. Local projects, editing and local Git work without a connection.")
                    }
                    Section { revokeLink }
                }
            }
            .navigationTitle("GitHub")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(operation.busy) }
            }
            .modifier(GitHubActivity(operation: operation))
            .navigationDestination(isPresented: $showingRepository) {
                if let selected, let connection { repository(selected, connection: connection) }
            }
            .task {
                do { stored = try keychain.read() != nil }
                catch { operation.message = error.localizedDescription }
            }
        }
        .autocorrectionDisabled().textInputAutocapitalization(.never)
        .onDisappear { tokenInput = "" }
    }

    private var revokeLink: some View {
        Link("Manage or revoke tokens on GitHub", destination: URL(string: "https://github.com/settings/personal-access-tokens")!)
    }

    private func connect(_ token: String, save: Bool, usingSaved: Bool) async throws {
        let api = try GitHubAPI(token: token)
        let user = try await api.viewer()
        try Task.checkCancellation()
        if save {
            try keychain.store(Data(token.utf8))
            stored = true
        } else if stored && !usingSaved {
            try keychain.remove()
            stored = false
        }
        connection = Connection(api: api, user: user, token: token)
    }

    private func clearConnection() {
        operation.run {
            try keychain.remove()
            stored = false
            connection = nil
            tokenInput = ""
            lookup = ""
            selected = nil
        }
    }

    private func repository(_ repo: GitHubRepository, connection: Connection) -> some View {
        GitHubRepositoryScreen(api: connection.api, repo: repo) { name in
            guard let url = repo.cloneURL else { throw GitHubError(message: "Invalid GitHub clone URL.") }
            guard connection.api.display(name) == name else {
                throw GitHubError(message: "Remove the access token from the project name.")
            }
            let destination = try await workspace.gitProjectURL(name)
            let login = GitLogin(url: url.absoluteString, user: connection.user.login, password: connection.token)
            try await GitService.shared.clone(login, to: destination)
            try await workspace.refreshProjects()
        }
    }
}

private struct GitHubRepositoryScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository
    let clone: (String) async throws -> Void
    @StateObject private var operation = GitHubOperation()
    @State private var projectName = ""

    var body: some View {
        Form {
            Section {
                Text(repo.private ? "Private repository" : "Public repository")
                if repo.archived { Text("Archived").foregroundStyle(.secondary) }
                if let url = GitHubAPI.url(host: "github.com", path: Array(repo.path.dropFirst())) {
                    Link("Open on GitHub", destination: url)
                }
            }
            Section {
                NavigationLink("Actions") { GitHubActionsScreen(api: api, repo: repo) }
                NavigationLink("Pull Requests") { GitHubDiscussionsScreen(api: api, repo: repo, kind: .pull) }
                NavigationLink("Issues") { GitHubDiscussionsScreen(api: api, repo: repo, kind: .issue) }
                NavigationLink("Releases") { GitHubReleasesScreen(api: api, repo: repo) }
            }
            Section("Clone to Projects") {
                TextField("New project name", text: $projectName)
                Button("Clone Repository") {
                    operation.run {
                        try await clone(projectName)
                        operation.message = "Clone complete. Open it from Projects."
                    }
                }.disabled(projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .navigationTitle(api.display(repo.fullName))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(GitHubActivity(operation: operation))
        .onAppear { if projectName.isEmpty { projectName = api.display(repo.name) } }
    }
}
