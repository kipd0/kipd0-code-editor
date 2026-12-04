import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum PreviewError: String, LocalizedError {
    case path = "This preview resource is outside the project or its format is unsupported."
    case read = "The preview file is missing, unavailable, or not a regular file."
    case size = "Preview files are limited to 8 MiB each."
    case encoding = "HTML preview requires UTF-8 source."
    case textEncoding = "Preview requires UTF-8 text."
    case textSize = "Markdown and JSON previews are limited to 2 MiB of UTF-8 text."
    case image = "The image is damaged or uses an unsupported encoding."
    case pdf = "This PDF is empty, damaged, or password-protected."
    case protection = "The offline preview protections could not start."

    var errorDescription: String? { rawValue }
}

enum PreviewKind {
    case web, markdown, image, json, pdf

    init?(filename: String) {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "html", "htm": self = .web
        case "md", "markdown": self = .markdown
        case "json": self = .json
        case "pdf": self = .pdf
        case "svg", "png", "jpg", "jpeg", "gif", "webp", "avif", "bmp", "ico", "heic", "tiff", "tif": self = .image
        default: return nil
        }
    }

    static func opensFromExplorer(_ filename: String) -> Bool {
        guard let kind = Self(filename: filename) else { return false }
        return kind == .pdf || (kind == .image && !isSVG(filename))
    }

    static func isSVG(_ filename: String) -> Bool {
        (filename as NSString).pathExtension.lowercased() == "svg"
    }
}

enum PreviewResource {
    static let scheme = "kipd-preview"
    static let limit = 8 * 1024 * 1024

    static func url(host: String, path: [String]) -> URL? {
        guard path.allSatisfy(validComponent) else { return nil }
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = host
        parts.path = "/" + path.joined(separator: "/")
        return parts.url
    }

    static func path(for url: URL, host: String) -> [String]? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == scheme, parts.host == host,
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.percentEncodedPath.hasPrefix("/") else { return nil }
        var components = parts.percentEncodedPath.dropFirst().components(separatedBy: "/")
        if components.last == "" { components[components.count - 1] = "index.html" }
        let decoded = components.compactMap { $0.removingPercentEncoding }
        guard decoded.count == components.count, decoded.allSatisfy(validComponent) else { return nil }
        return decoded
    }

    private static func validComponent(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix(".") && !value.contains("/") && !value.contains("\\")
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func mimeType(_ filename: String) -> String? {
        switch (filename as NSString).pathExtension.lowercased() {
        case "htm", "html": return "text/html"
        case "css": return "text/css"
        case "js", "mjs": return "text/javascript"
        case "json": return "application/json"
        case "svg": return "image/svg+xml"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "avif": return "image/avif"
        case "bmp": return "image/bmp"
        case "ico": return "image/x-icon"
        case "heic": return "image/heic"
        case "tif", "tiff": return "image/tiff"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        default: return nil
        }
    }

    // Recheck every component at open time. The directory descriptors keep later
    // pathname changes from redirecting an asset request to a different directory.
    static func read(root: URL, path: [String]) throws -> Data {
        guard !path.isEmpty, path.allSatisfy(validComponent) else { throw PreviewError.path }
        let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var directory = open(root.path, directoryFlags)
        guard directory >= 0 else { throw PreviewError.read }
        defer { _ = close(directory) }

        for component in path.dropLast() {
            let child = openat(directory, component, directoryFlags)
            guard child >= 0 else { throw PreviewError.read }
            _ = close(directory)
            directory = child
        }
        let file = openat(directory, path[path.count - 1], O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw PreviewError.read }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1 else { throw PreviewError.read }
        guard info.st_size <= Int64(limit) else { throw PreviewError.size }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw PreviewError.size }
        return data
    }

    // Use a response header and an early meta policy. WebView content rules
    // independently reject external requests. Connections through fetch/XHR,
    // forms, frames, workers, and plugins are outside the preview surface.
    static let policy = """
    default-src 'none'; script-src kipd-preview: 'unsafe-inline' 'unsafe-eval';     style-src kipd-preview: 'unsafe-inline'; img-src kipd-preview: data: blob:;     font-src kipd-preview: data:; base-uri 'none'; form-action 'none'
    """

    static func webData(_ saved: Data?, text: String?, mime: String, displaysSVG: Bool = false) async throws -> Data {
        let data: Data
        if let text {
            guard text.utf8.count <= limit else { throw PreviewError.size }
            data = Data(text.utf8)
        } else if let saved {
            data = saved
        } else {
            throw PreviewError.read
        }
        if displaysSVG { return svgDocument(data) }
        return mime == "text/html" ? try html(data) : data
    }

    static func html(_ data: Data) throws -> Data {
        guard var source = String(data: data, encoding: .utf8) else { throw PreviewError.encoding }
        if source.hasPrefix("\u{FEFF}") { source.removeFirst() }
        return document(source)
    }

    static func svgDocument(_ data: Data) -> Data {
        document("""
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body { margin: 0; display: grid; min-height: 100vh; place-items: center; }
        img { max-width: 100%; max-height: 100vh; }</style>
        <img alt="SVG image" onerror="this.alt='Unable to render this SVG'" src="data:image/svg+xml;base64,\(data.base64EncodedString())">
        """)
    }

    private static func document(_ source: String) -> Data {
        Data("""
        <!doctype html>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        \(source)
        """.utf8)
    }
}
