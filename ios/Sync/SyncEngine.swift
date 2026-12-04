import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct SyncTransaction: Codable, Equatable {
    let path: String
    let before: String?
    let after: String?
    var nonce = UUID()
    private var prefix: String {
        let folder = path.split(separator: "/").dropLast().joined(separator: "/")
        let name = ".kipd0-sync-" + nonce.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        return folder.isEmpty ? name : folder + "/" + name
    }
    var stage: String { prefix + ".part" }
    var previous: String { prefix + ".previous" }
}

struct SyncState {
    var baseline: [String: String] = [:]
    var pending: SyncTransaction?
}

// A workspace-wide advisory lock also covers separate app windows and server
// profiles. Each endpoint, pin and canonical remote directory gets its own state.
final class SyncStore {
    private let lockFD: Int32
    private let directory: URL
    private var shards = [String: [String: String]]()
    private var journal: URL { directory.appendingPathComponent("interrupted.json") }
    let scope: String

    init(directory: URL, workspace: [String], endpoint: [String]) throws {
        let encoder = JSONEncoder()
        let lockName = syncDigest(try encoder.encode(workspace))
        scope = syncDigest(try encoder.encode(workspace + endpoint))
        self.directory = directory.appendingPathComponent(scope, isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        lockFD = open(directory.appendingPathComponent(lockName + ".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFD >= 0 else { throw SyncFailure("Cannot open synchronization state.") }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            close(lockFD)
            throw SyncFailure("Another sync is using this workspace. Retry after it finishes.")
        }
    }

    deinit { close(lockFD) }

    private func shard(_ path: String) -> String { String(syncDigest(Data(path.utf8)).prefix(2)) }

    func load() throws -> SyncState {
        var state = SyncState()
        shards.removeAll()
        func validDigest(_ hash: String?) -> Bool {
            guard let hash else { return true }
            return hash.utf8.count == 64 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            if url.lastPathComponent == journal.lastPathComponent {
                state.pending = try JSONDecoder().decode(SyncTransaction.self, from: Data(contentsOf: url))
            } else if url.pathExtension == "json" {
                let key = url.deletingPathExtension().lastPathComponent
                let entries = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
                guard entries.allSatisfy({ SyncPolicy.validPath($0.key) && validDigest($0.value) && shard($0.key) == key }) else {
                    throw SyncFailure("Invalid sync baseline. No remote files were changed.")
                }
                shards[key] = entries
                state.baseline.merge(entries) { original, _ in original }
            }
        }
        if let tx = state.pending {
            let policy = try SyncPolicy()
            guard SyncPolicy.validPath(tx.path), tx.before != tx.after, validDigest(tx.before), validDigest(tx.after),
                  !tx.path.split(separator: "/").contains(where: { policy.isProtected(String($0)) }) else {
                throw SyncFailure("Invalid interrupted-transfer record.")
            }
        }
        return state
    }

    // Each verified file rewrites only its hash bucket. Identical first-sync
    // entries can be checkpointed together without rewriting the project per file.
    func record(_ paths: [String], in state: SyncState) throws {
        for (key, changed) in Dictionary(grouping: paths, by: shard) {
            var values = shards[key] ?? [:]
            for path in changed { values[path] = state.baseline[path] }
            try JSONEncoder().encode(values).write(to: directory.appendingPathComponent(key + ".json"), options: .atomic)
            shards[key] = values
        }
    }

    // Clear only this endpoint's history under the existing workspace lease.
    // A journal must never be discarded, even if it cannot be decoded.
    func resetHistory() throws {
        let fm = FileManager.default
        guard !(try fm.contentsOfDirectory(atPath: directory.path)).contains(journal.lastPathComponent) else {
            throw SyncFailure("Recover the interrupted transfer before resetting sync history.")
        }
        let retired = directory.deletingLastPathComponent()
            .appendingPathComponent(".reset-" + UUID().uuidString, isDirectory: true)
        // Rename on the same filesystem so a crash cannot leave a partly reset baseline.
        guard rename(directory.path, retired.path) == 0 else {
            throw SyncFailure("Cannot reset sync history. No project files were changed.")
        }
        shards.removeAll()
        defer { try? fm.removeItem(at: retired) }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func begin(_ tx: SyncTransaction) throws {
        try JSONEncoder().encode(tx).write(to: journal, options: .atomic)
    }

    // A crash between recording the hash and clearing the journal is replayable.
    func finish(_ tx: SyncTransaction, state: SyncState) throws {
        try record([tx.path], in: state)
        try FileManager.default.removeItem(at: journal)
    }

}

struct SyncResult {
    var uploaded = 0
    var bytes = 0
    var deleted = 0
    var kept = 0
}

struct SyncEngine {
    let files: SyncFiles
    let store: SyncStore
    let policy: SyncPolicy
    let report: (String) -> Void

    func preview() throws -> SyncPlan {
        try SyncManifest(files: files, policy: policy, report: report).preview(scope: store.scope, state: store.load())
    }

    func resetHistory() throws {
        try files.checkCancellation()
        try store.resetHistory()
    }

    func apply(_ approved: SyncPlan, choices: Set<String>) throws -> SyncResult {
        // Bind confirmation to both endpoint identity and the exact displayed
        // manifests. Late edits during the batch are checked again per mutation.
        let current = try preview()
        guard approved == current, current.pending == nil else {
            throw SyncFailure("The preview is out of date. Review a fresh preview before syncing.")
        }
        var state = try store.load()
        var result = SyncResult()
        var writes = [SyncRow](), deletions = [SyncRow]()
        var adopted = [String]()
        for row in current.rows {
            switch row.action {
            case .identical, .forgotten:
                if state.baseline[row.path] != row.local {
                    state.baseline[row.path] = row.local
                    adopted.append(row.path)
                }
            case .upload: writes.append(row)
            case .conflict, .deletion:
                guard choices.contains(row.path) else { result.kept += 1; continue }
                if row.local == nil { deletions.append(row) } else { writes.append(row) }
            default: break
            }
        }
        try files.checkCancellation()
        try store.record(adopted, in: state)
        let batch = writes + deletions
        for (index, row) in batch.enumerated() {
            try files.checkCancellation()
            let prefix = "\(index + 1)/\(batch.count) · \(row.path)"
            report(prefix)
            if let to = row.renamedTo {
                guard let hash = row.baseline, try files.hash(to) == hash, try syncDigest(files.localBytes(to)) == hash else {
                    throw SyncFailure("Rename destination changed. Kept \(row.path).")
                }
            }
            try mutate(row, state: &state) { sent in
                report("\(prefix) · \(sent)/\(row.bytes) bytes")
            }
            if row.local == nil { result.deleted += 1 }
            else { result.uploaded += 1; result.bytes += row.bytes }
        }
        return result
    }

    /// Hold the same workspace lease through verification and SSH execution.
    func withBuildSnapshot<T>(_ plan: SyncPlan, choices: Set<String>, execute: (String) throws -> T) throws -> T {
        guard policy.verifyUnchanged, plan.pending == nil,
              !plan.rows.contains(where: { $0.masksSource || $0.action == .blocked || ($0.needsChoice && !choices.contains($0.path)) }) else {
            throw SyncFailure("Full verification and resolution of every conflict and deletion are required to build.")
        }
        _ = try apply(plan, choices: choices)
        let verified = try preview()
        func sources(_ plan: SyncPlan) -> [[String]] {
            plan.rows.compactMap { row in row.local.map { [row.path, $0] } }
        }
        guard verified.pending == nil, verified.rows.allSatisfy({
            !$0.masksSource && [.identical, .excluded, .remoteOnly].contains($0.action)
        }), sources(verified) == sources(plan) else {
            throw SyncFailure("The source snapshot changed. Preview again before building.")
        }
        let digest = syncDigest(try JSONEncoder().encode(sources(verified)))
        try files.checkCancellation()
        return try withExtendedLifetime(store) { try execute(digest) }
    }

    private func mutate(_ row: SyncRow, state: inout SyncState, progress: @escaping (Int) -> Void) throws {
        let tx = SyncTransaction(path: row.path, before: row.remote, after: row.local)
        let bytes: Data?
        if let hash = row.local {
            let data = try files.localBytes(row.path)
            guard syncDigest(data) == hash else { throw SyncFailure("\(row.path) changed locally. Preview again.") }
            bytes = data
        } else {
            try files.requireLocalAbsence(row.path)
            bytes = nil
        }
        guard try files.hash(row.path) == tx.before else { throw SyncFailure("\(row.path) changed on the server. Preview again.") }
        guard try files.kind(tx.previous) == .absent, try files.kind(tx.stage) == .absent else {
            throw SyncFailure("Temporary filename collision. Preview again.")
        }
        try store.begin(tx)
        state.pending = tx
        do {
            if let bytes {
                try files.makeParents(row.path)
                try files.stage(bytes, at: tx.stage, progress: progress)
                report("Verifying upload · " + tx.path)
                guard try files.hash(tx.stage) == tx.after else { throw SyncFailure("Staged content failed SHA-256 verification.") }
                guard try syncDigest(files.localBytes(tx.path)) == tx.after else {
                    throw SyncFailure("Saved local content changed during upload.")
                }
                try files.setStageMode(tx.stage, source: row.path, replacing: tx.before != nil)
            }
            try files.checkCancellation()
            if bytes == nil { try files.requireLocalAbsence(tx.path) }
            if let before = tx.before {
                // Capture the reviewed version, then hash what actually moved.
                // No-replace publication preserves a competing create at either name.
                try files.move(tx.path, tx.previous)
                guard try files.hash(tx.previous) == before else { throw SyncFailure("Remote file changed during transfer.") }
            }
            report("Publishing · " + tx.path)
            try files.checkCancellation()
            if bytes != nil { try files.move(tx.stage, tx.path) }
            guard try files.hash(tx.path) == tx.after else { throw SyncFailure("Published state failed SHA-256 verification.") }
            if let previous = tx.before {
                guard try files.hash(tx.previous) == previous else { throw SyncFailure("Captured remote file changed. Inspect both versions.") }
                try files.cleanup(tx.previous)
            }
            state.baseline[tx.path] = tx.after
            state.pending = nil
            try store.finish(tx, state: state)
        } catch {
            // A live link can restore a changed capture immediately. With a dead
            // socket the journal remains durable for explicit recovery on reconnect.
            let cause = error.localizedDescription
            do {
                try files.checkCancellation()
                try reconcile(tx, state: &state)
            } catch {
                throw SyncFailure("\(cause) Preview again to recover \(tx.path). \(error.localizedDescription)")
            }
            throw SyncFailure("\(cause) Recheck the preview. Previously verified files are checkpointed.")
        }
    }

    func recover(_ preview: SyncPlan) throws {
        var state = try store.load()
        guard store.scope == preview.scope, let tx = state.pending, tx == preview.pending else {
            throw SyncFailure("Recovery state changed. Preview again.")
        }
        try files.checkCancellation()
        try reconcile(tx, state: &state)
    }

    private func reconcile(_ tx: SyncTransaction, state: inout SyncState) throws {
        let destination = try files.hash(tx.path)
        let backup = try files.hash(tx.previous)
        if let backup {
            if destination == nil && (tx.after != nil || backup != tx.before) {
                try files.move(tx.previous, tx.path)
            } else if destination == tx.after && backup == tx.before {
                try files.cleanup(tx.previous)
                state.baseline[tx.path] = tx.after
            } else {
                throw SyncFailure("Two versions remain. Inspect \(tx.path) and \(tx.previous) on the server. Move the backup to a safe name before retrying recovery.")
            }
        } else if destination == tx.after {
            state.baseline[tx.path] = tx.after
        }
        try files.cleanup(tx.stage)
        state.pending = nil
        try store.finish(tx, state: state)
    }
}
