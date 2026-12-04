import SwiftUI

struct GitHubDiscussionsScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository
    let kind: GitHubDiscussionKind

    var body: some View {
        List {
            NavigationLink {
                GitHubPagedList(title: kind.title, fetch: { try await api.discussions(repo, kind: kind, page: $0) }) { item in
                    NavigationLink {
                        GitHubDiscussionScreen(api: api, repo: repo, kind: kind, initial: item)
                    } label: {
                        WorkbenchScreenRow(title: api.display("#\(item.number) \(item.title)"),
                                           detail: api.display(item.merged == true ? "Merged" : item.state),
                                           symbol: kind == .pull ? "arrow.triangle.branch" : "exclamationmark.circle")
                    }
                }
            } label: {
                WorkbenchScreenRow(title: "Browse \(kind.title)", symbol: "list.bullet")
            }
            .workbenchRow()
            if !repo.archived {
                NavigationLink {
                    GitHubComposeScreen(api: api, repo: repo, kind: kind)
                } label: {
                    WorkbenchScreenRow(title: "New \(kind.singular)", symbol: "square.and.pencil")
                }
                .workbenchRow()
            }
        }
        .workbenchList()
        .navigationTitle(kind.title)
    }
}

private struct GitHubDiscussionScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository
    let kind: GitHubDiscussionKind
    let initial: GitHubDiscussion
    @StateObject private var operation = GitHubOperation()
    @State private var refreshed: GitHubDiscussion?
    @State private var comment = ""
    @State private var confirm = false

    private var item: GitHubDiscussion { refreshed ?? initial }
    private var open: Bool { item.state == "open" }
    private var stateAction: String { open ? "Close \(kind.singular)" : "Reopen \(kind.singular)" }

    var body: some View {
        Form {
            Section {
                Text(verbatim: api.display(item.title)).font(.headline)
                Text(verbatim: api.display(item.merged == true ? "Merged" : item.state))
                if item.draft == true { Text("Draft") }
                if let user = item.user { LabeledContent("Author", value: api.display(user.login)) }
                if let body = item.body, !body.isEmpty { Text(verbatim: api.display(body)).textSelection(.enabled) }
                if let url = GitHubAPI.url(host: "github.com", path: Array(repo.path.dropFirst()) +
                                           [kind == .pull ? "pull" : "issues", String(item.number)]) {
                    Link("Open on GitHub", destination: url)
                }
                NavigationLink("Comments") {
                    GitHubPagedList(title: "Comments", fetch: { try await api.comments(repo, number: item.number, page: $0) }) { entry in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: api.display(entry.user?.login ?? "Unknown author")).font(.headline)
                            Text(verbatim: api.display(entry.body ?? "")).textSelection(.enabled)
                        }
                    }
                }
            }.workbenchRow()
            if !repo.archived { collaborationActions }
        }
        .workbenchList()
        .navigationTitle("#\(item.number)")
        .toolbar { Button("Refresh") { load() }.disabled(operation.busy) }
        .modifier(GitHubActivity(operation: operation))
        .task { if refreshed == nil { load() } }
        .confirmationDialog(stateAction, isPresented: $confirm, titleVisibility: .visible) {
            Button(stateAction, role: open ? .destructive : nil) {
                let shouldOpen = !open
                operation.run(write: true) {
                    try await api.setDiscussion(repo, kind: kind, number: item.number, open: shouldOpen)
                    operation.message = "GitHub accepted the change. Refresh for the current state."
                    // Refresh separately so a failed read cannot be mistaken for a rejected write.
                    if let updated = try? await api.discussion(repo, kind: kind, number: item.number) {
                        refreshed = updated
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(api.display(repo.fullName)) #\(item.number)")
        }
    }

    private func load() {
        operation.run { refreshed = try await api.discussion(repo, kind: kind, number: initial.number) }
    }

    private var collaborationActions: some View {
        Section {
            TextField("New comment", text: $comment, axis: .vertical).lineLimit(2...8)
            Button("Post Comment") {
                operation.run(write: true) {
                    try await api.comment(repo, number: item.number, body: comment)
                    comment = ""
                    operation.message = "Comment posted."
                }
            }.disabled(comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if kind == .issue || (refreshed != nil && item.merged == false) {
                Button(stateAction, role: open ? .destructive : nil) { confirm = true }
            }
        }.workbenchRow()
    }
}

struct GitHubReleasesScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository

    var body: some View {
        List {
            NavigationLink {
                GitHubPagedList(title: "Releases", fetch: { try await api.releases(repo, page: $0) }) { release in
                    NavigationLink {
                        GitHubReleaseScreen(api: api, repo: repo, release: release)
                    } label: {
                        WorkbenchScreenRow(title: api.display(release.name ?? release.tagName),
                                           detail: api.display(release.tagName), symbol: "tag")
                    }
                }
            } label: {
                WorkbenchScreenRow(title: "Browse Releases", symbol: "tag")
            }
            .workbenchRow()
            if !repo.archived {
                NavigationLink {
                    GitHubComposeScreen(api: api, repo: repo, kind: nil)
                } label: { WorkbenchScreenRow(title: "Draft Release", symbol: "square.and.pencil") }
                .workbenchRow()
            }
        }
        .workbenchList()
        .navigationTitle("Releases")
    }
}

private struct GitHubReleaseScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository
    let release: GitHubRelease

    var body: some View {
        List {
            Section {
                LabeledContent("Tag", value: api.display(release.tagName))
                if release.draft { Text("Draft") }
                if release.prerelease { Text("Prerelease") }
                if let body = release.body, !body.isEmpty { Text(verbatim: api.display(body)).textSelection(.enabled) }
                if let url = GitHubAPI.url(host: "github.com", path: Array(repo.path.dropFirst()) + ["releases"]) {
                    Link("Open Releases on GitHub", destination: url)
                }
            }.workbenchRow()
            if !release.assets.isEmpty {
                Section("Assets") {
                    ForEach(release.assets) { asset in
                        LabeledContent(api.display(asset.name), value: ByteCountFormatter.string(fromByteCount: asset.size, countStyle: .file))
                    }
                }.workbenchRow()
            }
        }
        .workbenchList()
        .navigationTitle(api.display(release.name ?? release.tagName))
    }
}

private struct GitHubComposeScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository
    let kind: GitHubDiscussionKind?
    @StateObject private var operation = GitHubOperation()
    @State private var title = ""
    @State private var bodyText = ""
    @State private var head = ""
    @State private var base = ""
    @State private var tag = ""
    @State private var submitted = false

    private var action: String { kind.map { "Create \($0.singular)" } ?? "Save Draft Release" }

    var body: some View {
        Form {
            if !submitted {
                Section {
                    TextField("Title", text: $title)
                    if kind == .pull {
                        TextField("Base branch", text: $base)
                        TextField("Head branch or owner:branch", text: $head)
                    }
                    if kind == nil { TextField("Tag", text: $tag) }
                    TextField("Description (optional)", text: $bodyText, axis: .vertical).lineLimit(3...10)
                }.workbenchRow()
                Button(action) { submit() }.disabled(!valid).workbenchRow()
            }
        }
        .workbenchList()
        .navigationTitle(action)
        .modifier(GitHubActivity(operation: operation))
        .onAppear { if base.isEmpty { base = api.display(repo.defaultBranch) } }
    }

    private var valid: Bool {
        let required: [String]
        switch kind {
        case .pull: required = [title, head, base]
        case .issue: required = [title]
        case nil: required = [title, tag]
        }
        return required.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func submit() {
        operation.run(write: true) {
            if let kind {
                try await api.createDiscussion(repo, kind: kind, title: title, body: bodyText, base: base, head: head)
            } else {
                try await api.draftRelease(repo, tag: tag, title: title, body: bodyText)
            }
            submitted = true
            title = ""
            bodyText = ""
            operation.message = kind.map { "GitHub created the \($0.singular)." } ?? "GitHub saved the draft release."
        }
    }
}
