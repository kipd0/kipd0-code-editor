import ImageIO
import SwiftUI

enum PreviewDocument {
    case markdown([MarkdownBlock])
    case json(String)
    case image(CGImage)
    case pdf(CGPDFDocument)

    static func open(kind: PreviewKind, saved: Data?, text: String?) async throws -> Self {
        switch kind {
        case .markdown, .json:
            if let text, text.utf8.count > ProjectDisk.limit { throw PreviewError.textSize }
            if let saved, saved.count > ProjectDisk.limit { throw PreviewError.textSize }
            guard let source = text ?? saved.flatMap({ String(data: $0, encoding: .utf8) }) else {
                throw PreviewError.textEncoding
            }
            if kind == .json { return .json(try CodeLex.formatJSON(source)) }
            return .markdown(try MarkdownBlock.parse(source))
        case .image:
            guard let saved, let source = CGImageSourceCreateWithData(saved as CFData, nil) else {
                throw PreviewError.image
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw PreviewError.image
            }
            return .image(image)
        case .pdf:
            guard let saved, let provider = CGDataProvider(data: saved as CFData),
                  let pdf = CGPDFDocument(provider), !pdf.isEncrypted || pdf.isUnlocked, pdf.numberOfPages > 0 else {
                throw PreviewError.pdf
            }
            return .pdf(pdf)
        case .web: throw PreviewError.path
        }
    }
}

struct MarkdownBlock {
    let kinds: [PresentationIntent.Kind]
    var content = AttributedString()

    static func parse(_ source: String) throws -> [Self] {
        var parsed = try AttributedString(markdown: source, options: .init(interpretedSyntax: .full))
        // Links are readable text. Markdown preview never requests remote content.
        parsed.link = nil
        var previous: [Int]?
        var blocks: [Self] = []
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let identity = components.map(\.identity)
            if previous != identity {
                blocks.append(Self(kinds: components.map(\.kind)))
                previous = identity
            }
            blocks[blocks.count - 1].content.append(AttributedString(parsed[run.range]))
        }
        return blocks
    }

    var font: Font {
        for kind in kinds {
            switch kind {
            case .header(1): return .largeTitle.bold()
            case .header(2): return .title2.bold()
            case .header: return .headline
            case .codeBlock: return .system(.callout, design: .monospaced)
            default: continue
            }
        }
        return .body
    }

    var marker: String? {
        let ordinal = kinds.compactMap { kind -> Int? in
            if case .listItem(let number) = kind { return number }
            return nil
        }.first
        for kind in kinds {
            switch kind {
            case .orderedList: return ordinal.map { "\($0)." }
            case .unorderedList: return "•"
            case .blockQuote: return "│"
            default: continue
            }
        }
        return nil
    }
}

struct PreviewDocumentView: View {
    let document: PreviewDocument
    let filename: String

    var body: some View {
        switch document {
        case .markdown(let blocks):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(blocks.indices, id: \.self) { index in
                        let block = blocks[index]
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let marker = block.marker { Text(marker).foregroundStyle(.secondary) }
                            Text(block.content).font(block.font).textSelection(.enabled)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding()
            }
        case .json(let source):
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: source).font(.system(.body, design: .monospaced))
                    .textSelection(.enabled).padding()
            }
        case .image(let image):
            Image(image, scale: 1, orientation: .up, label: Text(filename))
                .resizable().scaledToFit().padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .pdf(let pdf):
            PreviewPDF(pdf: pdf)
        }
    }
}

private struct PreviewPDF: View {
    @Environment(\.workbenchPalette) private var palette
    let pdf: CGPDFDocument
    @State private var number = 1

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { number -= 1 } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Previous Page").disabled(number <= 1)
                Text("Page \(number) of \(pdf.numberOfPages)").font(.caption.monospacedDigit())
                Button { number += 1 } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("Next Page").disabled(number >= pdf.numberOfPages)
            }
            .buttonStyle(PreviewToolbarButton())
            .frame(maxWidth: .infinity)
            .background(palette.toolbar)
            Rectangle().fill(palette.separator).frame(height: 1)
            if let page = pdf.page(at: number) {
                let box = page.getBoxRect(.cropBox)
                let quarterTurn = page.rotationAngle % 180 != 0
                let pageWidth = quarterTurn ? box.height : box.width
                let pageHeight = quarterTurn ? box.width : box.height
                if pageWidth > 0, pageHeight > 0, (pageWidth / pageHeight).isFinite {
                    ScrollView {
                        Canvas { context, size in
                            context.withCGContext { cg in
                                let rect = CGRect(origin: .zero, size: size)
                                cg.setFillColor(gray: 1, alpha: 1)
                                cg.fill(rect)
                                cg.clip(to: rect)
                                cg.translateBy(x: 0, y: size.height)
                                cg.scaleBy(x: 1, y: -1)
                                cg.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
                                cg.drawPDFPage(page)
                            }
                        }
                        .aspectRatio(max(0.05, min(20, pageWidth / pageHeight)), contentMode: .fit)
                        .accessibilityLabel("PDF page \(number)")
                        .padding(8)
                    }.id(number)
                } else {
                    Text("This PDF page has an invalid size.").padding()
                }
            }
        }
    }
}
