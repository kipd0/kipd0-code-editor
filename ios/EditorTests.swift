import Foundation

@main
struct EditorTests {
    static func main() throws {
        let input = "🦀 café\r\n🦀 cafe\u{301}\r\n🦀 café\r\n"
        let valid = try LiteralReplacement.prepare(in: input, matching: "café", with: "東京", byteLimit: 128)
        precondition(valid?.count == 2)
        precondition(valid?.text.utf8.elementsEqual("🦀 東京\r\n🦀 cafe\u{301}\r\n🦀 東京\r\n".utf8) == true)
        let all = try LiteralReplacement.prepare(in: "🦀🦀", matching: "🦀", with: "", byteLimit: 1)
        precondition(all?.count == 2 && all?.text.isEmpty == true)
        let none = try LiteralReplacement.prepare(in: "aaaa", matching: "", with: "bb", byteLimit: 8)
        precondition(none == nil)
        let nonoverlapping = try LiteralReplacement.prepare(in: "aaaaa", matching: "aa", with: "b", byteLimit: 8)
        precondition(nonoverlapping?.count == 2 && nonoverlapping?.text == "bba")
        do {
            _ = try LiteralReplacement.prepare(in: "aaaa", matching: "a", with: "bb", byteLimit: 7)
            preconditionFailure("Oversized text was accepted")
        } catch LiteralReplacement.Failure.tooLarge {}
        do {
            _ = try LiteralReplacement.prepare(in: "aaaa", matching: "a", with: "\0", byteLimit: 8)
            preconditionFailure("Null byte was accepted")
        } catch LiteralReplacement.Failure.invalidText {}
        print("PASS literal replacement, UTF-8/CRLF preservation, no overlaps and output limits")
    }
}
