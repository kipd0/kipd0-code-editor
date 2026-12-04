import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct GitHubContract {
    static func main() async throws {
        let sample = "ghp_synthetic_fixture"
        let api = try GitHubAPI(token: sample)
        let request = try api.request(["repos", "my-org", "example", "actions"], query: [.init(name: "ref", value: "topic/#1")])
        precondition(request.url?.host == "api.github.com")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + sample)
        precondition(request.url?.absoluteString.contains(sample) == false)
        precondition(api.display("value: " + sample + " and github_pat_example") == "value: [redacted] and [redacted]")

        for path in [[".."], ["owner/repo"], ["owner\\repo"], [""]] {
            precondition(GitHubAPI.url(host: "api.github.com", path: path) == nil)
        }
        for url in [
            "http://example.blob.core.windows.net/a", "https://example.blob.core.windows.net.attacker.invalid/a",
            "https://example.actions.githubusercontent.com@attacker.invalid/a",
            "https://user@example.blob.core.windows.net/a", "https://example.blob.core.windows.net:8080/a",
            "https://github.com/a", "/relative"
        ] {
            precondition(GitHubAPI.downloadURL(url) == nil)
        }
        precondition(GitHubAPI.downloadURL("https://example.blob.core.windows.net/a?sig=fixture") != nil)
        precondition(GitHubAPI.downloadURL("https://pipelines.actions.githubusercontent.com/log") != nil)

        let fixture = Data(#"{"id":1,"full_name":"owner/project","name":"project","private":true,"default_branch":"main","archived":false}"#.utf8)
        let repo: GitHubRepository = try GitHubAPI.decode(fixture)
        precondition(repo.private && repo.defaultBranch == "main")
        precondition(repo.cloneURL?.absoluteString == "https://github.com/owner/project.git")
        let denied = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil,
                                     headerFields: ["X-RateLimit-Remaining": "0"])!
        precondition(GitHubError.response(denied, authenticated: true).message.contains("rate limiting"))
        let forbidden = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
        precondition(GitHubError.response(forbidden, authenticated: true).message.contains("permissions"))
        print("GitHub request, repository, redirect and credential checks passed")
    }
}
