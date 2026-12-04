import Foundation

struct LiteralReplacement {
    let original: String
    let text: String
    let count: Int

    enum Failure: LocalizedError {
        case invalidText, tooLarge

        var errorDescription: String? {
            switch self {
            case .invalidText: return "Replacement text cannot contain a null character."
            case .tooLarge: return "The replacement would exceed the editor's file size limit."
            }
        }
    }

    static func prepare(in original: String, matching needle: String, with replacement: String,
                        byteLimit: Int) throws -> LiteralReplacement? {
        guard !needle.isEmpty else { return nil }
        guard !replacement.utf8.contains(0) else { throw Failure.invalidText }
        let source = original as NSString
        let initialBytes = original.utf8.count
        let delta = replacement.utf8.count - needle.utf8.count
        var offset = 0
        var count = 0
        while offset < source.length {
            if count.isMultiple(of: 4096) { try Task.checkCancellation() }
            let match = source.range(of: needle, options: .literal,
                                     range: NSRange(location: offset, length: source.length - offset))
            guard match.location != NSNotFound else { break }
            offset = NSMaxRange(match)
            count += 1
            if delta > 0 && (initialBytes > byteLimit || count > (byteLimit - initialBytes) / delta) {
                throw Failure.tooLarge
            }
        }
        guard count > 0 else { return nil }
        guard initialBytes + count * delta <= byteLimit else { throw Failure.tooLarge }
        try Task.checkCancellation()
        let output = source.replacingOccurrences(of: needle, with: replacement, options: .literal,
                                                  range: NSRange(location: 0, length: source.length))
        return LiteralReplacement(original: original, text: output, count: count)
    }
}
