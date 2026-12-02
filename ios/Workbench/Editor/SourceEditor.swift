import SwiftUI
import UIKit

struct SourceEditor: UIViewRepresentable {
    static let highlightLimit = 150_000
    let text: String
    let selection: NSRange
    let revision: Int
    let onEdit: (String, NSRange?, Int) -> Void
    let onSelect: (NSRange) -> Void
    let size: Double
    let filename: String
    let theme: String
    let primary: Bool

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SourceEditor
        private var work: DispatchWorkItem?
        private var rendering = false
        private var style = ""
        private var appliedRevision: Int?
        private var renderedLarge: Bool?
        private var lastNativeSelection: NSRange?
        init(_ parent: SourceEditor) { self.parent = parent }
        func textViewDidChange(_ view: UITextView) {
            guard !rendering else { return }
            let range = view.markedTextRange == nil ? view.selectedRange : nil
            lastNativeSelection = range
            parent.onEdit(view.text, range, view.textStorage.length)
            let large = view.textStorage.length > SourceEditor.highlightLimit
            if !large || renderedLarge != large { schedule(view) }
        }
        func textViewDidChangeSelection(_ view: UITextView) {
            guard !rendering, view.markedTextRange == nil else { return }
            let range = view.selectedRange
            lastNativeSelection = range
            let revision = parent.revision
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, view.selectedRange == range,
                      self.parent.revision == revision, self.lastNativeSelection == range else { return }
                self.parent.onSelect(range)
            }
        }
        func update(_ view: UITextView) {
            if view.markedTextRange == nil {
                let revisionChanged = appliedRevision != parent.revision
                if appliedRevision != nil, revisionChanged {
                    rendering = true
                    view.text = parent.text
                    rendering = false
                    renderedLarge = nil
                    schedule(view)
                }
                appliedRevision = parent.revision
                // Native cursor movement has already been applied to UITextView.
                // Only explicit external selection changes or first load need work.
                if revisionChanged || lastNativeSelection != parent.selection {
                    let length = view.textStorage.length
                    let start = min(max(0, parent.selection.location), length)
                    let range = NSRange(location: start, length: min(max(0, parent.selection.length), length - start))
                    if view.selectedRange != range {
                        rendering = true
                        view.selectedRange = range
                        view.scrollRangeToVisible(range)
                        rendering = false
                    }
                    lastNativeSelection = range
                }
            }
            let key = "\(parent.size):\(parent.theme):\(view.traitCollection.userInterfaceStyle.rawValue):\(parent.filename)"
            if key != style { style = key; schedule(view) }
        }
        func schedule(_ view: UITextView) {
            work?.cancel()
            let task = DispatchWorkItem { [weak self, weak view] in
                guard let self, let view, view.markedTextRange == nil else { return }
                self.highlight(view)
            }
            work = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: task)
        }
        private func highlight(_ view: UITextView) {
            let font = UIFont.monospacedSystemFont(ofSize: parent.size, weight: .regular)
            let dark = parent.theme == "Dark" || (parent.theme == "System" && view.traitCollection.userInterfaceStyle == .dark)
            let foreground: UIColor = dark ? .white : .black
            view.backgroundColor = dark ? UIColor(white: 0.1, alpha: 1) : .white
            view.keyboardAppearance = dark ? .dark : .light
            let storage = view.textStorage
            let full = NSRange(location: 0, length: storage.length)
            renderedLarge = full.length > SourceEditor.highlightLimit
            rendering = true
            storage.beginEditing()
            storage.setAttributes([.font: font, .foregroundColor: foreground], range: full)
            if full.length <= SourceEditor.highlightLimit {
                for (range, kind) in CodeLex.tokens(view.text, filename: parent.filename) {
                    let color: UIColor
                    switch kind {
                    case 1: color = dark ? UIColor(red: 0.55, green: 0.78, blue: 0.55, alpha: 1) : UIColor(red: 0.14, green: 0.43, blue: 0.18, alpha: 1)
                    case 2: color = dark ? UIColor(red: 1, green: 0.72, blue: 0.53, alpha: 1) : UIColor(red: 0.62, green: 0.20, blue: 0.08, alpha: 1)
                    case 3: color = dark ? UIColor(red: 0.78, green: 0.69, blue: 1, alpha: 1) : UIColor(red: 0.42, green: 0.16, blue: 0.67, alpha: 1)
                    default: color = dark ? .systemTeal : UIColor(red: 0.06, green: 0.37, blue: 0.48, alpha: 1)
                    }
                    storage.addAttribute(.foregroundColor, value: color, range: range)
                }
            }
            storage.endEditing()
            view.typingAttributes = [.font: font, .foregroundColor: foreground]
            rendering = false
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.accessibilityIdentifier = primary ? "source" : "source.secondary"
        view.accessibilityLabel = primary ? "Source code" : "Split source code"
        view.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 32, right: 12)
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.spellCheckingType = .no
        view.alwaysBounceVertical = true
        view.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        view.text = text
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update(view)
    }
}

enum CodeLex {
    static func words(_ filename: String) -> [String] {
        let ext = (filename as NSString).pathExtension.lowercased()
        let common = "if else for while return break continue switch case default true false null"
        let groups: [String: String] = [
            "rs": "fn let mut pub impl trait struct enum match use mod crate self Self super async await move unsafe const static type where loop ref dyn as in",
            "swift": "func let var struct class enum protocol extension import guard defer throws throw try catch async await actor private public internal init nil self Self in",
            "java": "class interface public private protected static final void int long double boolean new extends implements import package try catch throw throws synchronized",
            "c": "int char void long short float double unsigned signed struct union typedef enum const static extern sizeof include define",
            "cpp": "class namespace template typename auto constexpr nullptr public private protected using new delete virtual override bool int void const struct include define",
            "py": "def class import from as pass raise except finally with yield lambda None True False and or not is in async await global nonlocal",
            "js": "function const let var class extends import export from new async await yield try catch throw undefined typeof instanceof",
            "ts": "function const let var class interface type extends implements import export from new async await readonly keyof infer unknown never any string number boolean",
            "html": "html head body div span script style link meta title section article nav main button input form class id href src",
            "css": "color background display flex grid margin padding border width height font important position absolute relative",
            "json": "true false null", "toml": "true false", "yaml": "true false null yes no",
            "md": "", "sh": "fi then elif done do echo export local function in esac",
            "kt": "fun val var class object interface data sealed when is in null suspend override package import",
            "sql": "SELECT FROM WHERE JOIN INNER LEFT RIGHT ON GROUP BY ORDER HAVING INSERT INTO UPDATE DELETE CREATE TABLE AS DISTINCT LIMIT VALUES NULL AND OR"
        ]
        let aliases = ["h":"c","hpp":"cpp","cc":"cpp","cxx":"cpp","mjs":"js","jsx":"js","tsx":"ts","htm":"html","yml":"yaml","bash":"sh","zsh":"sh","kts":"kt","markdown":"md"]
        guard let specific = groups[aliases[ext] ?? ext] else { return [] }
        return Array(Set((common + " " + specific).split(separator: " ").map(String.init))).sorted()
    }
    static func tokens(_ text: String, filename: String) -> [(NSRange, Int)] {
        let keywords = words(filename)
        guard !keywords.isEmpty else { return [] }
        let ext = (filename as NSString).pathExtension.lowercased()
        var comments = #"//[^\r\n]*|/\*[\s\S]*?\*/"#
        if ["py","sh","bash","zsh","toml","yaml","yml"].contains(ext) { comments = #"#[^\r\n]*"# }
        if ["html","htm","md","markdown"].contains(ext) { comments = #"<!--[\s\S]*?-->"# }
        if ext == "sql" { comments = #"--[^\r\n]*|/\*[\s\S]*?\*/"# }
        let strings = #""(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*'|\x60[^\x60]*\x60"#
        let pattern = "(\(comments))|(\(strings))|(\\b(?:\(keywords.joined(separator: "|")))\\b)|(\\b[0-9]+(?:\\.[0-9]+)?\\b)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: ext == "sql" ? .caseInsensitive : []) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (match.range, (1...4).first { match.range(at: $0).location != NSNotFound } ?? 4)
        }
    }
    static func completions(_ text: String, filename: String, selection: NSRange) -> (NSRange, [String]) {
        let ns = text as NSString
        let end = min(max(0, selection.location), ns.length)
        guard selection.length == 0 else { return (NSRange(location: end, length: 0), []) }
        var start = end
        while start > 0, end - start < 80 {
            let unit = ns.character(at: start - 1)
            guard (65...90).contains(unit) || (97...122).contains(unit) || (48...57).contains(unit) || unit == 95 else { break }
            start -= 1
        }
        let range = NSRange(location: start, length: end - start)
        let prefix = ns.substring(with: range)
        guard prefix.count >= 2 else { return (range, []) }
        return (range, Array(words(filename).filter { $0.hasPrefix(prefix) && $0 != prefix }.prefix(6)))
    }
}
