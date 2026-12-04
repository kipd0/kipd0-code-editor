import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct SyncPolicy: Equatable {
    static let generated = ["target", "node_modules", ".gradle", "build", "DerivedData", ".build", "__pycache__", "dist"]
    private static let sensitive = ["*.env", ".envrc", "*.keytab", "secrets", "*.secret", "*.tfstate*", ".terraform",
                                    "service-account*.json", "*credentials*.json", ".git", ".ssh", ".aws", ".gnupg", ".kube", ".docker", ".azure", ".env", ".env.*",
                                    ".netrc", "_netrc", ".npmrc", ".pypirc", ".git-credentials", "id_rsa*", "id_ed25519*",
                                    "id_ecdsa*", "id_dsa*", "*.pem", "*.key", "*.p8", "*.p12", "*.pfx", "*.jks",
                                    "*.keystore", "*.mobileprovision", "credentials", "credentials.json", "secrets.*",
                                    "local.properties", "key.properties", ".kipd0-*"]
    let exclusions: [String]
    let inclusions: [String]
    let verifyUnchanged: Bool

    init(exclude: String = "", include: String = "", verifyUnchanged: Bool = false) throws {
        func patterns(_ text: String) throws -> [String] {
            let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard lines.count <= 64, lines.allSatisfy({ !$0.contains("\0") && $0.utf8.count <= 256 }) else {
                throw SyncFailure("Use up to 64 patterns of 256 bytes each.")
            }
            return lines
        }
        exclusions = try patterns(exclude)
        inclusions = try patterns(include)
        self.verifyUnchanged = verifyUnchanged
    }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && ws_valid_component(name) != 0
    }

    static func validPath(_ path: String) -> Bool {
        let parts = path.components(separatedBy: "/")
        return path.utf8.count < Int(WS_PATH_CAP) && parts.count <= 64 && parts.allSatisfy(validName)
    }

    static func folded(_ text: String) -> String {
        text.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")).precomposedStringWithCanonicalMapping
    }

    private static let keyMarker = Data("PRIVATE KEY-----".utf8)
    private static let beginMarker = Data("-----BEGIN ".utf8)

    static func containsPrivateKey(_ data: Data) -> Bool {
        // Catch recognizable PEM/OpenSSH key blocks even in extensionless files.
        // Names and headers cannot classify arbitrary secrets embedded in source.
        var start = data.startIndex
        while let end = data.range(of: keyMarker, in: start..<data.endIndex) {
            let line = max(start, end.lowerBound - 40)..<end.lowerBound
            if data.range(of: beginMarker, in: line) != nil { return true }
            start = end.upperBound
        }
        return false
    }

    func isProtected(_ name: String) -> Bool {
        let folded = Self.folded(name)
        return Self.sensitive.contains { fnmatch($0, folded, FNM_PATHNAME) == 0 }
    }

    func exclusion(_ path: String) -> String? {
        let name = String(path.split(separator: "/").last ?? "")
        let lower = Self.folded(name)
        func matches(_ pattern: String) -> Bool {
            let glob = Self.folded(pattern.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            return fnmatch(glob, glob.contains("/") ? Self.folded(path) : lower, FNM_PATHNAME) == 0
        }
        if isProtected(name) { return "Protected name" }
        if exclusions.contains(where: matches) { return "Excluded by your pattern" }
        if inclusions.contains(where: matches) { return nil }
        if name.hasPrefix(".") && ![".gitignore", ".gitattributes", ".editorconfig"].contains(lower) { return "Hidden item" }
        if Self.generated.contains(where: matches) { return "Generated files or cache" }
        return nil
    }
}

enum SyncAction: String {
    case upload = "Upload", identical = "Already identical", unchanged = "Local unchanged"
    case deletion = "Review deletion", conflict = "Conflict", remoteOnly = "Remote only"
    case forgotten = "Absent on both sides", excluded = "Excluded", blocked = "Protected"
}

struct SyncRow: Equatable, Identifiable {
    let path: String
    let action: SyncAction
    var local: String?
    var remote: String?
    var baseline: String?
    var bytes = 0
    var note = ""
    var masksSource = false
    var renamedTo: String?
    var id: String { path }
    var needsChoice: Bool { action == .deletion || action == .conflict }
}

struct SyncPlan: Equatable {
    let scope: String
    let destination: String
    let policy: SyncPolicy
    var rows: [SyncRow]
    var pending: SyncTransaction?
}

private struct SyncTree {
    var kinds: [String: SyncKind] = [:]
    var exclusions: [String: String] = [:]
    var hashes: [String: String] = [:]
    var sizes: [String: Int] = [:]
}

struct SyncManifest {
    let files: SyncFiles
    let policy: SyncPolicy
    let report: (String) -> Void

    private func scan(local: Bool) throws -> SyncTree {
        var tree = SyncTree()
        if !local {
            switch try files.kind("") {
            case .directory: break
            case .absent: return tree
            default: throw SyncFailure("The dedicated sync root must be an ordinary directory.")
            }
        }
        var folders = [""]
        while let folder = folders.popLast() {
            try files.checkCancellation()
            let entries = try files.list(folder, local: local)
            guard tree.kinds.count + entries.count <= Int(WS_SYNC_LIMIT) else {
                throw SyncFailure("Manifest exceeds 10,000 entries per side. Narrow your exclusions.")
            }
            for (name, kind) in entries {
                try files.checkCancellation()
                let path = folder.isEmpty ? name : folder + "/" + name
                if local && name.hasPrefix(".") && name.hasSuffix(".icloud") {
                    throw SyncFailure("\(path): Download this iCloud item in Files and preview again.")
                }
                guard SyncPolicy.validPath(path), tree.kinds.updateValue(kind, forKey: path) == nil else {
                    throw SyncFailure("Unsafe, duplicate or unsupported path under \(folder.isEmpty ? "the project root" : folder): \(name)")
                }
                if let reason = policy.exclusion(path) { tree.exclusions[path] = reason; continue }
                switch kind {
                case .directory: folders.append(path)
                case .file where local:
                    report("Hashing saved file · \(path)")
                    let data = try files.localBytes(path)
                    if SyncPolicy.containsPrivateKey(data) {
                        tree.exclusions[path] = "Private key header"
                        continue
                    }
                    tree.hashes[path] = syncDigest(data)
                    tree.sizes[path] = data.count
                case .special: tree.exclusions[path] = "Symbolic link or special file"
                default: break
                }
            }
        }
        return tree
    }

    func preview(scope: String, state: SyncState) throws -> SyncPlan {
        if let pending = state.pending {
            return SyncPlan(scope: scope, destination: files.destination, policy: policy, rows: [], pending: pending)
        }
        let local = try scan(local: true)
        report("Reading remote directory manifest…")
        let remote = try scan(local: false)
        var spelling: [String: String] = [:]
        // Check original bytes before forming a Swift Set: Swift strings compare
        // canonically equivalent Unicode spellings equal even on byte-sensitive SFTP.
        for path in Array(local.kinds.keys) + Array(remote.kinds.keys) + Array(state.baseline.keys) {
            let key = SyncPolicy.folded(path)
            if let prior = spelling.updateValue(path, forKey: key), !prior.utf8.elementsEqual(path.utf8) {
                throw SyncFailure("Case or Unicode collision: \(prior) and \(path). Rename before syncing.")
            }
        }
        let paths = Set(local.kinds.keys).union(remote.kinds.keys).union(state.baseline.keys)
        var reviewedHashes = [String: String]()
        if policy.verifyUnchanged, let helper = files.helper {
            let sources = local.hashes.keys.filter { remote.kinds[$0] == .file && remote.exclusions[$0] == nil }
            reviewedHashes = try helper.digests(root: files.destination, paths: sources.sorted(), check: files.checkCancellation)
        }
        var rows = [SyncRow]()
        var blockedFolders = Set<String>()
        // Parents sort before descendants. Never infer deletion from a skipped,
        // excluded or newly non-directory ancestor.
        for path in paths.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            try files.checkCancellation()
            let parent = path.split(separator: "/").dropLast().joined(separator: "/")
            if blockedFolders.contains(parent) { blockedFolders.insert(path); continue }
            let l = local.kinds[path], r = remote.kinds[path], base = state.baseline[path]
            if r == .special, l != nil, local.exclusions[path] == nil {
                rows.append(SyncRow(path: path, action: .excluded, note: "Remote special file masks local source. Resolve before building.", masksSource: true))
                blockedFolders.insert(path)
            } else if let why = local.exclusions[path] ?? remote.exclusions[path] ?? policy.exclusion(path) {
                rows.append(SyncRow(path: path, action: .excluded, note: why))
                blockedFolders.insert(path)
            } else if l == .directory || r == .directory {
                if (l != nil && l != .directory) || (r != nil && r != .directory) || base != nil {
                    rows.append(SyncRow(path: path, action: .blocked, note: "File/directory type changed. Resolve on disk."))
                    blockedFolders.insert(path)
                } else if r == .directory && l == nil {
                    rows.append(SyncRow(path: path, action: .remoteOnly, note: "Directory preserved"))
                }
            } else if base == nil && l == nil {
                rows.append(SyncRow(path: path, action: .remoteOnly))
            } else if let hash = local.hashes[path], hash == base, r == .file, !policy.verifyUnchanged {
                rows.append(SyncRow(path: path, action: .unchanged, local: hash, baseline: base))
            } else {
                report("Comparing content · \(path)")
                let actual = r == .file ? try (reviewedHashes[path] ?? files.hash(path)) : nil
                guard r != .file || actual != nil else { throw SyncFailure("\(path) moved during preview.") }
                let hash = local.hashes[path]
                let action: SyncAction
                if hash == actual { action = hash == nil ? .forgotten : .identical }
                else if base == actual { action = hash == nil ? .deletion : .upload }
                else { action = .conflict }
                rows.append(SyncRow(path: path, action: action, local: hash, remote: actual, baseline: base,
                                    bytes: local.sizes[path] ?? 0))
            }
        }
        let additions = Dictionary(grouping: rows.indices.filter {
            rows[$0].baseline == nil && rows[$0].local != nil && [.upload, .identical].contains(rows[$0].action)
        }, by: { rows[$0].local! })
        let removals = Dictionary(grouping: rows.indices.filter { rows[$0].action == .deletion }, by: { rows[$0].baseline! })
        for (hash, old) in removals where old.count == 1 {
            guard let new = additions[hash], new.count == 1 else { continue }
            let from = rows[old[0]].path, to = rows[new[0]].path
            rows[old[0]].renamedTo = to
            rows[old[0]].note = "Possible rename to \(to)"
            rows[new[0]].note = "Matches removed file \(from)"
        }
        return SyncPlan(scope: scope, destination: files.destination, policy: policy, rows: rows)
    }
}
