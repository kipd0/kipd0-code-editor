import Foundation

enum GitHubDiscussionKind: String {
    case issue = "issues"
    case pull = "pulls"

    var title: String { self == .issue ? "Issues" : "Pull Requests" }
    var singular: String { self == .issue ? "issue" : "pull request" }
}

struct GitHubDiscussion: Decodable, Identifiable {
    let number: Int
    let title: String
    let state: String
    let body: String?
    let user: GitHubUser?
    let pullRequest: PullReference?
    let merged: Bool?
    let draft: Bool?
    var id: Int { number }

    struct PullReference: Decodable {}
}

struct GitHubComment: Decodable, Identifiable {
    let id: Int64
    let body: String?
    let user: GitHubUser?
}

struct GitHubRelease: Decodable, Identifiable {
    struct Asset: Decodable, Identifiable {
        let id: Int64
        let name: String
        let size: Int64
    }

    let id: Int64
    let tagName: String
    let name: String?
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
}

extension GitHubAPI {
    func discussions(_ repo: GitHubRepository, kind: GitHubDiscussionKind,
                     page: Int) async throws -> GitHubPage<GitHubDiscussion> {
        let result: GitHubPage<GitHubDiscussion> = try await list(repo.path + [kind.rawValue], page: page,
                                                                query: [.init(name: "state", value: "all")])
        // The issues endpoint includes pull requests. Preserve the API page cursor after filtering.
        return GitHubPage(items: result.items.filter { kind == .pull || $0.pullRequest == nil }, next: result.next)
    }

    func discussion(_ repo: GitHubRepository, kind: GitHubDiscussionKind, number: Int) async throws -> GitHubDiscussion {
        try await get(repo.path + [kind.rawValue, String(number)])
    }

    func comments(_ repo: GitHubRepository, number: Int, page: Int) async throws -> GitHubPage<GitHubComment> {
        try await list(repo.path + ["issues", String(number), "comments"], page: page)
    }

    func comment(_ repo: GitHubRepository, number: Int, body: String) async throws {
        try await change(repo.path + ["issues", String(number), "comments"], body: ["body": body])
    }

    func setDiscussion(_ repo: GitHubRepository, kind: GitHubDiscussionKind, number: Int, open: Bool) async throws {
        try await change(repo.path + [kind.rawValue, String(number)], method: "PATCH", body: ["state": open ? "open" : "closed"])
    }

    func createDiscussion(_ repo: GitHubRepository, kind: GitHubDiscussionKind,
                          title: String, body: String, base: String, head: String) async throws {
        var payload = ["title": title, "body": body]
        if kind == .pull {
            payload["base"] = base
            payload["head"] = head
        }
        try await change(repo.path + [kind.rawValue], body: payload)
    }

    func releases(_ repo: GitHubRepository, page: Int) async throws -> GitHubPage<GitHubRelease> {
        try await list(repo.path + ["releases"], page: page)
    }

    func draftRelease(_ repo: GitHubRepository, tag: String, title: String, body: String) async throws {
        try await change(repo.path + ["releases"], body: ["tag_name": tag, "name": title, "body": body, "draft": true])
    }
}
