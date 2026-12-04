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
        let dispatch = try GitHubDispatch(ref: " topic/fixture ", json: #"{"message":"hello","run":true,"count":2}"#)
        precondition(dispatch.ref == "topic/fixture" && dispatch.inputs.count == 3)
        for invalid in ["[]", #"{"a":{"nested":1}}"#, #"{"a":null}"#] {
            precondition((try? GitHubDispatch(ref: "main", json: invalid)) == nil)
        }
        let withSecret = try? api.request(["fixture"], method: "POST", body: ["body": sample])
        precondition(withSecret == nil)
        let artifact = GitHubArtifact(id: 11, name: "../example/../../sample", sizeInBytes: 12, expired: false, expiresAt: nil)
        precondition(!artifact.filename.hasPrefix(".") && !artifact.filename.contains("/"))
        precondition((try? GitHubArtifact.checkZIP(Data("html".utf8))) == nil)
        let zip = Data([0x50, 0x4b, 3, 4])
        let validated = try GitHubArtifact.checkZIP(zip)
        precondition(validated == zip)
        let row: GitHubDiscussion = try GitHubAPI.decode(Data(#"{"number":1,"title":"pr","state":"open","pull_request":{}}"#.utf8))
        precondition(row.pullRequest != nil)
        if let base = CommandLine.arguments.dropFirst().first {
            try await transport(URL(string: base)!, token: sample)
        }
        print("GitHub request, repository, redirect and credential checks passed")
    }

    private static func transport(_ base: URL, token: String) async throws {
        func send(_ path: String, limit: Int = 1024) async throws -> (Data, HTTPURLResponse) {
            var request = URLRequest(url: base.appendingPathComponent(path))
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            if path == "dispatch" { request.httpMethod = "POST" }
            return try await GitHubAPI.transfer(request, limit: limit)
        }
        let (body, _) = try await send("authorized")
        precondition(body == Data("ok".utf8))
        let (_, accepted) = try await send("dispatch")
        precondition(accepted.statusCode == 204)
        var initial = URLRequest(url: base.appendingPathComponent("redirect"))
        initial.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let artifact = try await GitHubAPI.downloadResponse(initial, limit: 1024) { location in
            let url = URL(string: location)
            return url?.host == base.host && url?.port == base.port ? url : nil
        }
        precondition(artifact == Data([0x50, 0x4b, 3, 4]))
        do {
            _ = try await send("denied")
            preconditionFailure("Expected access denial")
        } catch let error as GitHubError {
            precondition(error.status == 401 && !error.message.contains(token))
        }
        do {
            _ = try await send("oversize", limit: 8)
            preconditionFailure("Expected size rejection")
        } catch let error as GitHubError {
            precondition(error.message.contains("download limit"), error.message)
        }
        print("Loopback transport passed authorized GET, dispatch 204, redirect isolation, download, 401 and size limit")
    }
}
