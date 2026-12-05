import Foundation
import Security

struct GitFailure: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct GitEntry: Identifiable {
    let path: String
    let flags: Int32
    var id: String { path }
}
private final class Rows { var entries: [GitEntry] = [] }
private let collect: WGRow = { context, text, flags in
    guard let context, let text, let path = String(validatingUTF8: text) else { return 0 }
    Unmanaged<Rows>.fromOpaque(context).takeUnretainedValue().entries.append(GitEntry(path: path, flags: flags))
    return 0
}
private final class Patch { var text = "" }
private let appendLine: WGRow = { context, text, origin in
    guard let context, let text else { return 0 }
    let patch = Unmanaged<Patch>.fromOpaque(context).takeUnretainedValue()
    if [32, 43, 45].contains(origin) { patch.text.append(Character(UnicodeScalar(UInt8(origin)))) }
    patch.text.append(String(cString: text))
    return 0
}

struct GitCommit: Identifiable {
    let id: String
    let author: String
    let date: Date
    let message: String

    var subject: String {
        message.split(whereSeparator: \.isNewline).first.map(String.init) ?? "No commit message"
    }
}

struct GitHistoryPage {
    var commits: [GitCommit] = []
    var more = false
}

enum GitHistoryTarget: Hashable {
    case head, local(String), tracking(String)
}

private final class HistoryRows { var commits: [GitCommit] = [] }

private func boundedGitText(_ bytes: UnsafePointer<CChar>?, limit: Int) -> String {
    guard let bytes else { return "" }
    let length = strnlen(bytes, limit + 1)
    let buffer = UnsafeRawBufferPointer(start: bytes, count: min(length, limit))
    return String(decoding: buffer, as: UTF8.self) + (length > limit ? "…" : "")
}

private let collectCommit: WGCommitRow = { context, oid, author, time, message in
    guard !Task.isCancelled, let context, let oid else { return 1 }
    let rows = Unmanaged<HistoryRows>.fromOpaque(context).takeUnretainedValue()
    rows.commits.append(GitCommit(id: String(cString: oid), author: boundedGitText(author, limit: Int(WG_HISTORY_AUTHOR)),
                                 date: Date(timeIntervalSince1970: TimeInterval(time)),
                                 message: boundedGitText(message, limit: Int(WG_HISTORY_MESSAGE))))
    return 0
}

struct GitSnapshot {
    var initialized = false
    var changes: [GitEntry] = []
    var branches: [GitEntry] = []
    var trackingBranches: [GitEntry] = []
    var origin = ""
}

struct GitLogin {
    var url = ""
    var user = ""
    var password = ""

    func validate() throws {
        guard let parts = URLComponents(string: url), parts.scheme == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, !url.contains("\\"),
              !url.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) })
        else { throw GitFailure("Enter an HTTPS repository URL without credentials, query or fragment.") }
    }

    private var key: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "org.kipd0.Workbench.git/" + url,
         kSecAttrAccount as String: user]
    }

    func store() throws {
        try validate()
        guard !password.isEmpty, !user.isEmpty else { throw GitFailure("Enter a username and password or token.") }
        let data = Data(password.utf8)
        var item = key
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(key as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw GitFailure("Keychain could not save the credential.") }
    }

    func forget() throws {
        try validate()
        let rc = SecItemDelete(key as CFDictionary)
        guard rc == errSecSuccess || rc == errSecItemNotFound else { throw GitFailure("Keychain could not remove the credential.") }
    }

    func connect(_ action: (inout WGConnection) -> Int32) throws {
        try validate()
        var secret = password
        if secret.isEmpty && !user.isEmpty {
            var query = key
            query[kSecReturnData as String] = true
            var value: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &value)
            if status == errSecSuccess, let data = value as? Data { secret = String(decoding: data, as: UTF8.self) }
            else if status != errSecItemNotFound { throw GitFailure("Keychain could not read the credential.") }
        }
        try url.withCString { endpoint in
            try user.withCString { username in
                try secret.withCString { token in
                    var connection = WGConnection(url: endpoint, user: username, password: token,
                        used: 0, rejected: 0, cancelled: { _ in Task.isCancelled ? 1 : 0 }, context: nil)
                    try checkGit(action(&connection))
                }
            }
        }
    }
}

private func checkGit(_ result: Int32) throws {
    if result < 0 { throw GitFailure(String(cString: wg_error())) }
}

enum GitEdit {
    case initialize, stage(String, Bool), commit(String, String, String)
    case branch(String, Bool), origin(String), transfer(GitTransfer, GitLogin)
}

enum GitTransfer { case fetch, pull, push }

actor GitService {
    static let shared = GitService()
    private init() { wg_start() }

    private func coordinated<T>(_ url: URL, reading: Bool = false, _ body: (URL) throws -> T) throws -> T {
        var failure: NSError?
        var result: Result<T, Error>?
        let coordinator = NSFileCoordinator()
        if reading {
            coordinator.coordinate(readingItemAt: url, options: [], error: &failure) { root in
                result = Result { try body(root) }
            }
        } else {
            coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &failure) { root in
                result = Result { try body(root) }
            }
        }
        if let failure { throw failure }
        guard let result else { throw GitFailure("Project unavailable.") }
        return try result.get()
    }

    private func repository<T>(_ url: URL, reading: Bool = false, _ action: (OpaquePointer) throws -> T) throws -> T {
        try coordinated(url, reading: reading) { root in
            var repo: OpaquePointer?
            try checkGit(wg_open(&repo, root.path))
            guard let repo else { throw GitFailure("Cannot open repository.") }
            defer { wg_close(repo) }
            return try action(repo)
        }
    }

    func clone(_ login: GitLogin, to destination: URL) throws {
        let fm = FileManager.default
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".clone-" + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        guard !fm.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
        try login.connect { wg_clone(temp.path, &$0) }
        try Task.checkCancellation()
        try coordinated(destination) { try fm.moveItem(at: temp, to: $0) }
    }

    func snapshot(_ url: URL) throws -> GitSnapshot {
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) else { return GitSnapshot() }
        return try repository(url) { repo in
            let changes = Rows(), branches = Rows(), tracking = Rows(), origin = Rows()
            try checkGit(wg_status(repo, collect, Unmanaged.passUnretained(changes).toOpaque()))
            try checkGit(wg_branches(repo, collect, Unmanaged.passUnretained(branches).toOpaque()))
            try checkGit(wg_tracking_branches(repo, collect, Unmanaged.passUnretained(tracking).toOpaque()))
            try checkGit(wg_origin(repo, collect, Unmanaged.passUnretained(origin).toOpaque()))
            return GitSnapshot(initialized: true, changes: changes.entries, branches: branches.entries,
                               trackingBranches: tracking.entries,
                               origin: origin.entries.first?.path ?? "")
        }
    }

    func diff(_ url: URL, path: String, staged: Bool) throws -> String {
        try repository(url) { repo in
            let patch = Patch()
            try checkGit(wg_diff(repo, path, staged ? 1 : 0, appendLine, Unmanaged.passUnretained(patch).toOpaque()))
            return patch.text
        }
    }

    func history(_ url: URL, target: GitHistoryTarget, tip: String, offset: Int) throws -> GitHistoryPage {
        try Task.checkCancellation()
        let branch: String
        let tracking: Int32
        switch target {
        case .head: (branch, tracking) = ("", 0)
        case let .local(name): (branch, tracking) = (name, 0)
        case let .tracking(name): (branch, tracking) = (name, 1)
        }
        return try repository(url, reading: true) { repo in
            let rows = HistoryRows()
            var more: Int32 = 0
            let rc = branch.withCString { name in
                tip.withCString { anchor in
                    wg_history(repo, branch.isEmpty ? nil : name, tracking, tip.isEmpty ? nil : anchor, offset,
                               min(Int(WG_HISTORY_PAGE), Int(WG_HISTORY_LIMIT) - offset), collectCommit,
                               Unmanaged.passUnretained(rows).toOpaque(), &more)
                }
            }
            try Task.checkCancellation()
            try checkGit(rc)
            return GitHistoryPage(commits: rows.commits, more: more != 0)
        }
    }

    func apply(_ edit: GitEdit, at url: URL) throws {
        if case .initialize = edit { return try coordinated(url) { try checkGit(wg_init($0.path)) } }
        try repository(url) { repo in
            switch edit {
            case .initialize: break
            case let .stage(path, stage): try checkGit(wg_stage(repo, path, stage ? 1 : 0))
            case let .commit(name, email, message): try checkGit(wg_commit(repo, name, email, message))
            case let .branch(name, create): try checkGit(wg_branch(repo, name, create ? 1 : 0))
            case let .origin(url):
                try GitLogin(url: url).validate()
                try checkGit(wg_set_origin(repo, url))
            case let .transfer(operation, login):
                let action: Int32
                switch operation {
                case .fetch: action = Int32(WG_FETCH)
                case .pull: action = Int32(WG_PULL)
                case .push: action = Int32(WG_PUSH)
                }
                try login.connect { wg_sync(repo, action, &$0) }
            }
        }
    }

    func credential(_ login: GitLogin, save: Bool) throws {
        if save { try login.store() } else { try login.forget() }
    }
}

struct DeviceKeychainItem {
    let service: String
    let account: String
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    func read() throws -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        let rc = SecItemCopyMatching(q as CFDictionary, &value)
        if rc == errSecItemNotFound { return nil }
        guard rc == errSecSuccess, let data = value as? Data else { throw GitFailure("Keychain unavailable.") }
        return data
    }
    func store(_ data: Data) throws {
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var rc = SecItemAdd(q as CFDictionary, nil)
        if rc == errSecDuplicateItem {
            rc = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard rc == errSecSuccess else { throw GitFailure("Could not save Keychain item.") }
    }
    func remove() throws {
        let rc = SecItemDelete(query as CFDictionary)
        guard [errSecSuccess, errSecItemNotFound].contains(rc) else { throw GitFailure("Could not remove saved credential.") }
    }
}
