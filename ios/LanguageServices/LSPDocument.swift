import Foundation

enum LSPError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        if case let .invalid(message) = self { return message }
        return nil
    }
}

typealias LSPObject = [String: Any]

struct LSPRoot {
    let url: URL
    init(_ path: String) throws {
        let pieces = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.hasPrefix("/"), pieces.count > 1,
            pieces.dropFirst().allSatisfy({ Self.valid(String($0)) })
        else {
            throw LSPError.invalid("Enter the absolute POSIX path to the synced Cargo project.")
        }
        url = URL(fileURLWithPath: path, isDirectory: true)
    }
    private static func valid(_ part: String) -> Bool {
        !part.isEmpty && part != "." && part != ".." && !part.contains("\\")
            && !part.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
    func uri(_ parts: [String]) throws -> String {
        guard !parts.isEmpty, parts.allSatisfy({ Self.valid($0) && !$0.contains("/") }) else {
            throw LSPError.invalid("Invalid document path.")
        }
        return parts.reduce(url) { $0.appendingPathComponent($1, isDirectory: false) }.absoluteString
    }
    func documentRoot(mappedTo workspace: LSPRoot?) -> LSPRoot {
        guard let workspace,
              url.path.utf8.elementsEqual(workspace.url.path.utf8) || url.path.utf8.starts(with: (workspace.url.path + "/").utf8)
        else { return self }
        return workspace
    }

    func local(_ uri: String) -> [String]? {
        guard let c = URLComponents(string: uri), c.scheme == "file", (c.host ?? "").isEmpty,
            c.user == nil, c.password == nil, c.port == nil, c.query == nil, c.fragment == nil
        else { return nil }
        let pieces = c.percentEncodedPath.components(separatedBy: "/").dropFirst().compactMap {
            $0.removingPercentEncoding
        }
        let prefix = url.path.components(separatedBy: "/").dropFirst()
        guard c.path.hasPrefix("/"),
            pieces.count == c.percentEncodedPath.components(separatedBy: "/").count - 1,
            pieces.allSatisfy({ Self.valid($0) && !$0.contains("/") }),
            pieces.starts(with: prefix, by: { $0.utf8.elementsEqual($1.utf8) }),
            pieces.count > prefix.count
        else { return nil }
        return Array(pieces.dropFirst(prefix.count))
    }
}

enum AnalyzerLaunch {
    static func command(_ root: LSPRoot) -> String {
        let directory = "'" + root.url.path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        return "cd -P \(directory) >/dev/null || exit 80; "
            + "[ \"$PWD\" = \(directory) ] || exit 81; "
            + "[ -f Cargo.toml ] && [ -r Cargo.toml ] || exit 82; "
            + "command -v rust-analyzer >/dev/null 2>&1 || exit 83; exec rust-analyzer"
    }

    static func failure(_ code: Int32, stderr: Data) -> String {
        switch code {
        case 80: return "Cannot open the remote Cargo directory. Check the absolute path and SSH user's permissions."
        case 81: return "The Cargo directory resolves to a different path. Use the absolute path reported by pwd -P."
        case 82: return "Cargo.toml is missing or unreadable. Sync the project and select the directory containing its manifest."
        case 83, 127: return "rust-analyzer is unavailable on the SSH PATH. Install it for the server's Rust toolchain."
        case 126: return "rust-analyzer is not executable by this SSH user. Check its permissions and server architecture."
        default: break
        }
        // Remote commands and toolchains can print paths, environment values and credentials.
        // Use stderr only to select a fixed hint. Never display or persist the raw bytes.
        let hint = toolchainHint(String(decoding: stderr.prefix(8192), as: UTF8.self))
        return "rust-analyzer exited (\(code)). "
            + (hint ?? "In Remote Command, check rust-analyzer --version and cargo --version, then retry.")
    }

    static func toolchainHint(_ message: String) -> String? {
        let text = String(message.prefix(8192)).lowercased()
        if text.contains("unknown binary") || text.contains("component is not installed")
            || text.contains("not installed for") || text.contains("no default toolchain") {
            return "Check the server's active Rust toolchain and install its rust-analyzer component or native package."
        }
        if text.contains("cargo metadata") || text.contains("failed to load workspace") {
            return "Cargo could not load the workspace. Run cargo metadata in the synced Cargo directory using the same SSH login."
        }
        if text.contains("permission denied") || text.contains("exec format error") {
            return "Check rust-analyzer's executable permissions and server architecture."
        }
        return nil
    }
}

enum LSPText {
    // NSString offsets match UITextView and the default LSP UTF-16 encoding.
    private static func lines(_ text: NSString) -> [NSRange] {
        var result = [NSRange]()
        var start = 0
        var i = 0
        while i < text.length {
            let unit = text.character(at: i)
            if unit == 10 || unit == 13 {
                result.append(NSRange(location: start, length: i - start))
                if unit == 13 && i + 1 < text.length && text.character(at: i + 1) == 10 { i += 1 }
                start = i + 1
            }
            i += 1
        }
        result.append(NSRange(location: start, length: i - start))
        return result
    }
    static func position(_ offset: Int, in text: String) throws -> [String: Int] {
        for (i, line) in lines(text as NSString).enumerated()
        where NSLocationInRange(offset, line) || offset == NSMaxRange(line) {
            return ["line": i, "character": offset - line.location]
        }
        throw LSPError.invalid("Invalid editor position.")
    }
    static func range(_ value: LSPObject, in text: String) throws -> NSRange {
        try range(value, in: text as NSString, rows: lines(text as NSString))
    }
    fileprivate static func range(_ value: LSPObject, in text: NSString, rows: [NSRange]) throws
        -> NSRange
    {
        func offset(_ key: String) throws -> Int {
            guard let p = value[key] as? [String: Int], let l = p["line"], let c = p["character"],
                rows.indices.contains(l), c >= 0, c <= rows[l].length
            else { throw LSPError.invalid("Invalid server range.") }
            let i = rows[l].location + c
            if i < text.length && (0xdc00...0xdfff).contains(text.character(at: i)) {
                throw LSPError.invalid("Invalid UTF-16 boundary.")
            }
            return i
        }
        let start = try offset("start")
        let end = try offset("end")
        guard start <= end else { throw LSPError.invalid("Reversed server range.") }
        return NSRange(location: start, length: end - start)
    }
    static func change(from old: String, to new: String) throws -> LSPObject {
        var a = old.startIndex
        var b = new.startIndex
        while a < old.endIndex && b < new.endIndex
            && String(old[a]).utf8.elementsEqual(String(new[b]).utf8)
        {
            old.formIndex(after: &a)
            new.formIndex(after: &b)
        }
        var x = old.endIndex
        var y = new.endIndex
        while x > a && y > b {
            let p = old.index(before: x)
            let q = new.index(before: y)
            guard String(old[p]).utf8.elementsEqual(String(new[q]).utf8) else { break }
            x = p
            y = q
        }
        return [
            "range": [
                "start": try position(a.utf16Offset(in: old), in: old),
                "end": try position(x.utf16Offset(in: old), in: old),
            ], "text": String(new[b..<y]),
        ]
    }
}

struct LSPFrames {
    static let limit = 4 * 1024 * 1024
    private var bytes = Data()
    mutating func receive(_ data: Data) throws -> [LSPObject] {
        bytes.append(data)
        var messages = [LSPObject]()
        while !bytes.isEmpty {
            guard let split = bytes.range(of: Data("\r\n\r\n".utf8)) else {
                if bytes.count > 1024 { throw LSPError.invalid("Oversized LSP header.") }
                break
            }
            guard split.lowerBound - bytes.startIndex <= 1024,
                let header = String(data: bytes[..<split.lowerBound], encoding: .ascii)
            else { throw LSPError.invalid("Invalid LSP header.") }
            let lengths = header.components(separatedBy: "\r\n").compactMap { line -> String? in
                let fields = line.split(separator: ":", maxSplits: 1)
                return fields.count == 2 && fields[0].lowercased() == "content-length"
                    ? fields[1].trimmingCharacters(in: .whitespaces) : nil
            }
            guard lengths.count == 1, let size = Int(lengths[0]), (1...Self.limit).contains(size) else {
                throw LSPError.invalid("Invalid LSP frame size.")
            }
            guard bytes.endIndex - split.upperBound >= size else { break }
            let end = split.upperBound + size
            guard
                let object = try JSONSerialization.jsonObject(with: bytes[split.upperBound..<end])
                    as? LSPObject,
                object["jsonrpc"] as? String == "2.0"
            else { throw LSPError.invalid("Invalid JSON-RPC message.") }
            messages.append(object)
            bytes.removeSubrange(..<end)
        }
        return messages
    }
    static func encode(_ object: LSPObject) throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: object)
        guard body.count <= limit else { throw LSPError.invalid("LSP message too large.") }
        return Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body
    }
}

extension LSPText {
    static func applying(_ edits: [LSPObject], to text: String) throws -> String {
        guard edits.count <= 2048 else { throw LSPError.invalid("Too many edits.") }
        let source = text as NSString
        let rows = lines(source)
        var replacements = [(NSRange, String)]()
        for edit in edits {
            guard let value = edit["range"] as? LSPObject, let replacement = edit["newText"] as? String
            else {
                throw LSPError.invalid("Unsupported server edit.")
            }
            replacements.append((try range(value, in: source, rows: rows), replacement))
        }
        let result = NSMutableString(string: text)
        var boundary = result.length + 1
        for (r, replacement) in replacements.sorted(by: { $0.0.location > $1.0.location }) {
            guard r.location < boundary, NSMaxRange(r) <= boundary else {
                throw LSPError.invalid("Overlapping edits.")
            }
            result.replaceCharacters(in: r, with: replacement)
            boundary = r.location
        }
        guard result.length <= 150_000 else {
            throw LSPError.invalid("Edited document exceeds analysis limit.")
        }
        return result as String
    }
}
