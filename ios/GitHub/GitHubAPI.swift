import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct GitHubError: LocalizedError {
    let message: String
    let status: Int?
    var errorDescription: String? { message }

    static func response(_ response: HTTPURLResponse, authenticated: Bool) -> Self {
        let message: String
        switch response.statusCode {
        case 401: message = "GitHub rejected the token. Check whether it expired or was revoked."
        case 429,
             403 where response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" ||
                       response.value(forHTTPHeaderField: "Retry-After") != nil:
            message = "GitHub is rate limiting this connection. Wait before retrying."
        case 403 where response.value(forHTTPHeaderField: "X-GitHub-SSO") != nil:
            message = "Authorize the token for the organization’s single sign-on."
        case 403 where !authenticated: message = "The download link was refused or expired. Refresh and try again."
        case 403: message = "GitHub denied access. Check token permissions, organization approval and repository access."
        case 404 where !authenticated:
            message = "This download is unavailable or expired. Refresh and try again."
        case 410: message = "This GitHub resource is unavailable or expired."
        case 404: message = "GitHub could not find this item or the token lacks access. Check the selected repository and permissions."
        case 409: message = "GitHub cannot perform this action in the current state. Refresh first."
        case 422: message = "GitHub rejected one or more fields or cannot perform this action in the current state."
        case 300..<400: message = "GitHub returned an unsupported redirect. Refresh the repository or download and try again."
        default: message = "GitHub returned HTTP \(response.statusCode)."
        }
        return Self(message: message, status: response.statusCode)
    }

    init(message: String, status: Int? = nil) { self.message = message; self.status = status }
}

struct GitHubUser: Decodable {
    let login: String
}

struct GitHubRepository: Decodable, Identifiable {
    let id: Int64
    let fullName: String
    let name: String
    let `private`: Bool
    let defaultBranch: String
    let archived: Bool

    var path: [String] { ["repos"] + fullName.split(separator: "/", omittingEmptySubsequences: false).map(String.init) }
    var cloneURL: URL? {
        guard path.count == 3 else { return nil }
        return GitHubAPI.url(host: "github.com", path: [path[1], path[2] + ".git"])
    }
}

struct GitHubPage<Item> {
    let items: [Item]
    let next: Int?
}

struct GitHubAPI {
    static let pageSize = 30
    private static let responseLimit = 8 * 1024 * 1024
    private let token: String

    init(token: String) throws {
        let bytes = token.utf8
        guard (1...512).contains(bytes.count), bytes.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
        }) else { throw GitHubError(message: "Enter a GitHub personal access token.") }
        self.token = token
    }

    static func url(host: String, path: [String], query: [URLQueryItem] = []) -> URL? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        var encoded: [String] = []
        for part in path {
            guard !part.isEmpty, part != ".", part != "..",
                  !part.contains("/"), !part.contains("\\"),
                  let safe = part.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            encoded.append(safe)
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.percentEncodedPath = "/" + encoded.joined(separator: "/")
        if !query.isEmpty { components.queryItems = query }
        return components.url
    }

    func request(_ path: [String], query: [URLQueryItem] = [], method: String = "GET",
                 body: [String: Any]? = nil) throws -> URLRequest {
        guard path.allSatisfy({ display($0) == $0 }),
              let url = Self.url(host: "api.github.com", path: path, query: query) else {
            throw GitHubError(message: "Invalid GitHub path.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let body {
            let data = try JSONSerialization.data(withJSONObject: body)
            let text = String(decoding: data, as: UTF8.self)
            guard display(text) == text else {
                throw GitHubError(message: "Remove the access token from the GitHub request fields.")
            }
            request.httpBody = data
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    func viewer() async throws -> GitHubUser { try await get(["user"]) }

    func repositories(page: Int) async throws -> GitHubPage<GitHubRepository> {
        try await list(["user", "repos"], page: page, query: [
            .init(name: "sort", value: "updated"), .init(name: "visibility", value: "all")
        ])
    }

    func repository(named name: String) async throws -> GitHubRepository {
        let parts = name.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw GitHubError(message: "Enter the repository as owner/name.") }
        return try await get(["repos"] + parts.map(String.init))
    }

    func get<T: Decodable>(_ path: [String]) async throws -> T {
        let (data, _) = try await Self.transfer(request(path), limit: Self.responseLimit)
        return try Self.decode(data)
    }

    func list<T: Decodable>(_ path: [String], page: Int,
                            query: [URLQueryItem] = []) async throws -> GitHubPage<T> {
        try await pageOf(path, page: page, query: query) { try Self.decode($0) }
    }

    func pageOf<T>(_ path: [String], page: Int, query: [URLQueryItem] = [],
                   unpack: (Data) throws -> [T]) async throws -> GitHubPage<T> {
        let params = query + [.init(name: "per_page", value: String(Self.pageSize)), .init(name: "page", value: String(page))]
        let (data, response) = try await Self.transfer(request(path, query: params), limit: Self.responseLimit)
        let items = try unpack(data)
        // Follow page numbers on our own endpoint, never a URL supplied in Link.
        let hasNext = response.value(forHTTPHeaderField: "Link")?.contains("rel=\"next\"") == true
        return GitHubPage(items: items, next: hasNext ? page + 1 : nil)
    }

    static func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(T.self, from: data) }
        catch { throw GitHubError(message: "GitHub returned a response this version could not read.") }
    }

    func change(_ path: [String], method: String = "POST", body: [String: Any]? = nil) async throws {
        _ = try await Self.transfer(request(path, method: method, body: body), limit: Self.responseLimit)
    }

    func download(_ path: [String], limit: Int) async throws -> Data {
        try await Self.downloadResponse(request(path), limit: limit, resolveRedirect: Self.downloadURL)
    }

    static func downloadResponse(_ initial: URLRequest, limit: Int,
                                 resolveRedirect: (String) -> URL?) async throws -> Data {
        var request = initial
        for _ in 0..<4 {
            let (data, response) = try await transfer(request, limit: limit, allowDownloadRedirect: true)
            guard [302, 307].contains(response.statusCode) else { return data }
            guard let location = response.value(forHTTPHeaderField: "Location"),
                  let url = resolveRedirect(location) else {
                throw GitHubError(message: "GitHub returned an unsupported download URL.")
            }
            // Start a fresh request without the API token, cookies or referrer.
            request = URLRequest(url: url)
        }
        throw GitHubError(message: "GitHub returned too many download redirects.")
    }

    static func downloadURL(_ location: String) -> URL? {
        guard let parts = URLComponents(string: location), let host = parts.host?.lowercased(),
              parts.scheme == "https", parts.user == nil, parts.password == nil, parts.port == nil,
              parts.fragment == nil,
              host.hasSuffix(".blob.core.windows.net") || host.hasSuffix(".actions.githubusercontent.com") else { return nil }
        return parts.url
    }

    func display(_ text: String) -> String {
        text.replacingOccurrences(of: token, with: "[redacted]")
            .replacingOccurrences(of: #"\b(?:gh[pousr]_|github_pat_)[A-Za-z0-9_]+"#, with: "[redacted]", options: .regularExpression)
    }

    static func transfer(_ request: URLRequest, limit: Int,
                                 allowDownloadRedirect: Bool = false) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        let policy = GitHubTransfer(limit: limit)
        let session = URLSession(configuration: config, delegate: policy, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (file, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: file) }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else {
                throw GitHubError(message: "GitHub did not return an HTTP response.")
            }
            if allowDownloadRedirect && [302, 307].contains(http.statusCode) { return (Data(), http) }
            guard (200...299).contains(http.statusCode) else {
                throw GitHubError.response(http, authenticated: request.value(forHTTPHeaderField: "Authorization") != nil)
            }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { throw GitHubTransfer.tooLarge }
            return (data, http)
        } catch is CancellationError { throw CancellationError() }
        catch let error as GitHubError { throw error }
        catch {
            try Task.checkCancellation()
            if policy.exceededLimit { throw GitHubTransfer.tooLarge }
            let verb = request.httpMethod ?? "GET"
            if verb != "GET" {
                throw GitHubError(message: "The connection ended before GitHub confirmed the action. Refresh on GitHub before retrying.")
            }
            throw GitHubError(message: "Could not reach GitHub or finish the download. Check connectivity and try again.")
        }
    }
}

private final class GitHubTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let limit: Int
    private let lock = NSLock()
    private var exceeded = false

    init(limit: Int) { self.limit = limit }
    static let tooLarge = GitHubError(message: "The GitHub response exceeds this app’s download limit.")

    var exceededLimit: Bool {
        lock.lock()
        defer { lock.unlock() }
        return exceeded
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > Int64(limit) || totalBytesExpectedToWrite > Int64(limit) {
            lock.lock()
            exceeded = true
            lock.unlock()
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
