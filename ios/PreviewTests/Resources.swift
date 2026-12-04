import Foundation

@main
struct PreviewResourceTests {
    static func main() throws {
        let host = "fixture"
        func path(_ value: String) -> [String]? {
            guard let url = URL(string: value) else { return nil }
            return PreviewResource.path(for: url, host: host)
        }
        let filename = "日本語 #1 %.css"
        let url = PreviewResource.url(host: host, path: ["styles", filename])!
        precondition(PreviewResource.path(for: url, host: host) == ["styles", filename])
        precondition(path("kipd-preview://fixture/site/?version=1#top") == ["site", "index.html"])
        precondition(path("kipd-preview://fixture/") == ["index.html"])
        for value in ["https://fixture/index.html", "file:///index.html",
                      "kipd-preview://elsewhere/index.html", "kipd-preview://name@fixture/index.html",
                      "kipd-preview://fixture:88/index.html", "kipd-preview://fixture/.git/config",
                      "kipd-preview://fixture/%2e%2e/private.json", "kipd-preview://fixture/dir%2fprivate.json",
                      "kipd-preview://fixture/bad%5cpath.json", "kipd-preview://fixture/a//b.json",
                      "kipd-preview://fixture/invalid%ff.json", "kipd-preview://fixture/null%00.json"] {
            precondition(path(value) == nil, value)
        }
        precondition(PreviewResource.mimeType("foo.MJS") == "text/javascript")
        precondition(PreviewResource.mimeType("id_rsa") == nil)
        precondition(PreviewKind(filename: "fig.SVG")?.opensFromExplorer == true)
        precondition(PreviewKind(filename: "site.html")?.opensFromExplorer == false)

        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = temp.appendingPathComponent("project")
        let styles = root.appendingPathComponent("styles")
        try fm.createDirectory(at: styles, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let file = styles.appendingPathComponent(filename)
        let secret = temp.appendingPathComponent("private.json")
        let css = Data("body { color: green }".utf8)
        try css.write(to: file)
        try Data("private".utf8).write(to: secret)
        let local = try PreviewResource.read(root: root, path: ["styles", filename])
        precondition(local == css)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link.json"), withDestinationURL: secret)
        try fm.createSymbolicLink(at: root.appendingPathComponent("other"), withDestinationURL: temp)
        try fm.linkItem(at: secret, to: root.appendingPathComponent("hard.json"))
        for denied in [["link.json"], ["other", "private.json"], ["..", "private.json"], ["styles"], ["hard.json"]] {
            do {
                _ = try PreviewResource.read(root: root, path: denied)
                preconditionFailure("Unexpected successful read: \(denied)")
            } catch is PreviewError {}
        }
        let large = root.appendingPathComponent("big.png")
        try Data().write(to: large)
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(PreviewResource.limit + 1))
        try handle.close()
        do {
            _ = try PreviewResource.read(root: root, path: ["big.png"])
            preconditionFailure("Oversize file accepted")
        } catch PreviewError.size {}

        let html = try PreviewResource.html(Data("\u{FEFF}<!doctype html><script>console.log(42)</script>".utf8))
        let content = String(decoding: html, as: UTF8.self)
        precondition(content.hasPrefix("<!doctype html>"))
        precondition(content.contains(PreviewResource.policy))
        precondition(content.range(of: "Content-Security-Policy")!.lowerBound < content.range(of: "<script>")!.lowerBound)
        do {
            _ = try PreviewResource.html(Data([0xff]))
            preconditionFailure("Invalid UTF-8 accepted")
        } catch PreviewError.encoding {}
        print("Preview routing, resource bounds, project containment and document policy passed.")
    }
}
