import Foundation

struct GitHubWorkflow: Decodable, Identifiable {
    let id: Int64
    let name: String
    let path: String
    let state: String
}

struct GitHubRun: Decodable, Identifiable {
    let id: Int64
    let displayTitle: String
    let runNumber: Int
    let runAttempt: Int
    let headBranch: String?
    let headSha: String
    let event: String
    let status: String
    let conclusion: String?
    let createdAt: String
}

struct GitHubJob: Decodable, Identifiable {
    struct Step: Decodable, Identifiable {
        let number: Int
        let name: String
        let status: String
        let conclusion: String?
        var id: Int { number }
    }

    let id: Int64
    let name: String
    let status: String
    let conclusion: String?
    let steps: [Step]?
}

struct GitHubArtifact: Decodable, Identifiable {
    let id: Int64
    let name: String
    let sizeInBytes: Int
    let expired: Bool
    let expiresAt: String?

    static let limit = 64 * 1024 * 1024

    var filename: String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        let cleaned = name.unicodeScalars.prefix(96).map { allowed.contains($0) ? String($0) : "_" }.joined()
        let stem = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return (stem.isEmpty ? "artifact-\(id)" : stem) + ".zip"
    }

    static func checkZIP(_ data: Data) throws -> Data {
        guard data.starts(with: [0x50, 0x4b, 3, 4]) || data.starts(with: [0x50, 0x4b, 5, 6]) else {
            throw GitHubError(message: "GitHub did not return a ZIP archive.")
        }
        return data
    }
}

struct GitHubDispatch {
    let ref: String
    let inputs: [String: Any]

    init(ref: String, json: String) throws {
        self.ref = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !self.ref.isEmpty, self.ref.utf8.count <= 255,
              self.ref.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw GitHubError(message: "Enter a branch or tag on GitHub.")
        }
        let text = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { inputs = [:]; return }
        guard text.utf8.count <= 65_535,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let values = object as? [String: Any],
              values.count <= 25,
              values.values.allSatisfy({ $0 is String || $0 is NSNumber }) else {
            throw GitHubError(message: "Enter a JSON object with up to 25 named string, number or boolean inputs.")
        }
        inputs = values
    }

    var body: [String: Any] { ["ref": ref, "inputs": inputs] }
}

private struct WorkflowList: Decodable { let workflows: [GitHubWorkflow] }
private struct RunList: Decodable { let workflowRuns: [GitHubRun] }
private struct JobList: Decodable { let jobs: [GitHubJob] }
private struct ArtifactList: Decodable { let artifacts: [GitHubArtifact] }

extension GitHubAPI {
    func workflows(_ repo: GitHubRepository, page: Int) async throws -> GitHubPage<GitHubWorkflow> {
        try await pageOf(repo.path + ["actions", "workflows"], page: page) {
            let result: WorkflowList = try Self.decode($0)
            return result.workflows
        }
    }

    func runs(_ repo: GitHubRepository, workflow: GitHubWorkflow?, page: Int) async throws -> GitHubPage<GitHubRun> {
        let path = repo.path + ["actions"] + (workflow.map { ["workflows", String($0.id)] } ?? [])
        return try await pageOf(path + ["runs"], page: page) {
            let result: RunList = try Self.decode($0)
            return result.workflowRuns
        }
    }

    func run(_ repo: GitHubRepository, id: Int64) async throws -> GitHubRun {
        try await get(repo.path + ["actions", "runs", String(id)])
    }

    func jobs(_ repo: GitHubRepository, run: GitHubRun, page: Int) async throws -> GitHubPage<GitHubJob> {
        try await pageOf(repo.path + ["actions", "runs", String(run.id), "attempts", String(run.runAttempt), "jobs"],
                         page: page) {
            let result: JobList = try Self.decode($0)
            return result.jobs
        }
    }

    func artifacts(_ repo: GitHubRepository, run: GitHubRun, page: Int) async throws -> GitHubPage<GitHubArtifact> {
        try await pageOf(repo.path + ["actions", "runs", String(run.id), "artifacts"], page: page) {
            let result: ArtifactList = try Self.decode($0)
            return result.artifacts
        }
    }

    func dispatch(_ repo: GitHubRepository, workflow: GitHubWorkflow, dispatch: GitHubDispatch) async throws {
        do {
            try await change(repo.path + ["actions", "workflows", String(workflow.id), "dispatches"], body: dispatch.body)
        } catch let error as GitHubError where error.status == 422 {
            throw GitHubError(message: "Dispatch rejected. Check workflow_dispatch on the default branch, the target branch or tag, and required inputs.")
        }
    }

    enum RunAction: String {
        case cancel, rerun, rerunFailed = "rerun-failed-jobs"

        var title: String {
            switch self {
            case .cancel: return "Cancel run"
            case .rerun: return "Rerun all jobs"
            case .rerunFailed: return "Rerun failed jobs"
            }
        }
    }

    func manageRun(_ repo: GitHubRepository, run: GitHubRun, action: RunAction) async throws {
        try await change(repo.path + ["actions", "runs", String(run.id), action.rawValue])
    }

    func jobLog(_ repo: GitHubRepository, job: GitHubJob) async throws -> String {
        let data = try await download(repo.path + ["actions", "jobs", String(job.id), "logs"], limit: 4 * 1024 * 1024)
        let text = display(String(decoding: data, as: UTF8.self))
        let tail = String(decoding: text.utf8.suffix(256 * 1024), as: UTF8.self)
        return tail.utf8.count < text.utf8.count ? "[Earlier output omitted]\n" + tail : tail
    }

    func artifactZIP(_ repo: GitHubRepository, artifact: GitHubArtifact) async throws -> Data {
        guard !artifact.expired else { throw GitHubError(message: "This artifact has expired.") }
        guard artifact.sizeInBytes <= GitHubArtifact.limit else {
            throw GitHubError(message: "This artifact exceeds the 64 MiB export limit.")
        }
        let bytes = try await download(repo.path + ["actions", "artifacts", String(artifact.id), "zip"], limit: GitHubArtifact.limit)
        return try GitHubArtifact.checkZIP(bytes)
    }
}
