import Foundation

@main struct DocumentTest {
    static func main() throws {
        let root = try LSPRoot("/data/test project")
        let uri = try root.uri(["src", "#é.rs"])
        precondition(root.local(uri) == ["src", "#é.rs"])
        let composedRoot = try LSPRoot("/café")
        precondition(composedRoot.local("file:///cafe%CC%81/x.rs") == nil)
        for bad in [
            "file:///data/test%20project2/f", "file:///data/test%20project/%2e%2e/f",
            "file://evil/data/test%20project/f", uri + "%2fescape",
        ] {
            precondition(root.local(bad) == nil)
        }
        for (old, new) in [("🦀\r\nx", "🦀\r\nxyz"), ("e\u{301}", "é"), ("a\r\nb", "a\nb"), ("", "α")] {
            let edit = try LSPText.change(from: old, to: new)
            let range = try LSPText.range(edit["range"] as! LSPObject, in: old)
            let actual = (old as NSString).replacingCharacters(in: range, with: edit["text"] as! String)
            precondition(actual.utf8.elementsEqual(new.utf8))
        }
        let r = ["start": ["line": 0, "character": 0], "end": ["line": 0, "character": 1]]
        let edit: LSPObject = ["range": r, "newText": "x"]
        precondition((try? LSPText.applying([edit, edit], to: "ab")) == nil)
        precondition((try? LSPText.applying([edit], to: "🦀")) == nil)
        let invalid: LSPObject = [
            "range": ["start": ["line": 0, "character": 2], "end": ["line": 1, "character": 200]],
            "newText": "",
        ]
        precondition((try? LSPText.applying([edit, invalid], to: "ab")) == nil)
        var parser = LSPFrames()
        let frame = try LSPFrames.encode(["jsonrpc": "2.0", "id": 1, "result": "🦀"])
        var count = 0
        for b in frame + frame { count += try parser.receive(Data([b])).count }
        precondition(count == 2)
        precondition((try? parser.receive(Data("Content-Length: -1\r\n\r\n".utf8))) == nil)
        let stderr = Data("error: unknown binary; authorization=private-token".utf8)
        let failure = AnalyzerLaunch.failure(1, stderr: stderr)
        precondition(failure.contains("toolchain") && !failure.contains("private-token"))
        precondition(AnalyzerLaunch.failure(83, stderr: stderr).contains("SSH PATH"))
        print("PASS document mapping, incremental UTF-16 changes and fragmented JSON-RPC")
    }
}
