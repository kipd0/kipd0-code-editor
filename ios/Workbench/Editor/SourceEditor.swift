import SwiftUI
import UIKit

/// Uses TextKit's actual line fragments so a wrapped source line has one label.
private final class NumberedEditor: UITextView, NSLayoutManagerDelegate, NSTextStorageDelegate {
    private var starts = [0]
    private let gutter = LineGutter()
    var gutterColor = UIColor.secondaryLabel {
        didSet { gutter.setNeedsDisplay() }
    }
    var folded: NSRange?
    private var markers: [(NSRange, UIView)] = []

    func markSelections(_ ranges: [NSRange]) {
        markers.forEach { $0.1.removeFromSuperview() }
        markers = ranges.map { range in
            let marker = UIView()
            marker.isUserInteractionEnabled = false
            marker.backgroundColor = tintColor
            addSubview(marker)
            return (range, marker)
        }
        setNeedsLayout()
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        markers.forEach { $0.1.backgroundColor = tintColor }
    }

    private var backingStore: NSTextStorage?

    static func make() -> NumberedEditor {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        let view = NumberedEditor(frame: .zero, textContainer: container)
        view.backingStore = storage
        return view
    }

    func configure() {
        gutter.editor = self
        gutter.backgroundColor = .clear
        gutter.isUserInteractionEnabled = false
        addSubview(gutter)
        textStorage.delegate = self
        layoutManager.delegate = self
        refreshLines()
    }

    func refreshLines() {
        let source = textStorage.string as NSString
        starts = [0]
        if source.length <= SourceEditor.highlightLimit {
            var offset = 0
            while offset < source.length {
                var end = 0, contents = 0
                source.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: offset, length: 0))
                if contents < end { starts.append(end) }
                offset = end
            }
        }
        gutter.setNeedsDisplay()
    }

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions,
                     range: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        let length = textStorage.length
        if length > SourceEditor.highlightLimit { starts = [0]; return }
        if length - delta > SourceEditor.highlightLimit { refreshLines(); return }
        // Include adjacent characters because an edit may join or split a CRLF.
        func after(_ offset: Int) -> Int {
            var lo = 0, hi = starts.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if starts[mid] <= offset { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
        let first = max(0, after(range.location - 1) - 1)
        let tail = after(NSMaxRange(range) - delta + 1)
        let stop = tail < starts.count ? starts[tail] + delta : length
        let source = textStorage.string as NSString
        var offset = starts[first]
        var updated = [offset]
        while offset < stop {
            var end = 0, contents = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: offset, length: 0))
            if contents < end && (end < stop || tail == starts.count) { updated.append(end) }
            offset = end
        }
        if delta != 0 {
            for index in tail..<starts.count { starts[index] += delta }
        }
        starts.replaceSubrange(first..<tail, with: updated)
        gutter.setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (range, marker) in markers {
            if let position = position(from: beginningOfDocument, offset: NSMaxRange(range)) {
                marker.frame = caretRect(for: position)
            }
        }
        gutter.frame = CGRect(x: bounds.minX, y: bounds.minY, width: textContainerInset.left, height: bounds.height)
        gutter.setNeedsDisplay()
    }

    func drawNumbers() {
        guard textStorage.length <= SourceEditor.highlightLimit else { return }
        let origin = textContainerInset
        let visible = CGRect(x: 0, y: bounds.minY - origin.top, width: bounds.width, height: bounds.height)
        let manager = layoutManager
        let glyphs = textStorage.length == 0 ? NSRange(location: 0, length: 0) : manager.glyphRange(forBoundingRect: visible, in: textContainer)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: max(10, (font?.pointSize ?? 15) * 0.8), weight: .regular),
            .foregroundColor: gutterColor
        ]
        func label(_ line: Int, _ y: CGFloat) {
            let header = folded.map { line < starts.count && NSLocationInRange(starts[line], $0) && !NSLocationInRange(starts[line - 1], $0) } ?? false
            let value = (String(line) + (header ? " ▸" : "")) as NSString
            value.draw(at: CGPoint(x: origin.left - value.size(withAttributes: attributes).width - 4,
                                   y: y + origin.top - bounds.minY), withAttributes: attributes)
        }
        if glyphs.length > 0 {
            manager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, range, _ in
                guard range.length > 0 else { return }
                let index = manager.characterIndexForGlyph(at: range.location)
                var lo = 0, hi = self.starts.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if self.starts[mid] < index { lo = mid + 1 } else { hi = mid }
                }
                if lo < self.starts.count, self.starts[lo] == index { label(lo + 1, used.minY) }
            }
        }
        if starts.last == textStorage.length { label(starts.count, manager.extraLineFragmentRect.minY) }
    }

    func cursor(at offset: Int) -> (line: Int, column: Int)? {
        guard textStorage.length <= SourceEditor.highlightLimit, offset <= textStorage.length else { return nil }
        var lower = 0
        var upper = starts.count
        while lower + 1 < upper {
            let middle = (lower + upper) / 2
            if starts[middle] <= offset { lower = middle }
            else { upper = middle }
        }
        return (lower + 1, offset - starts[lower] + 1)
    }

    func setFold(_ range: NSRange?) {
        let affected = folded ?? range
        folded = range
        if let affected {
            layoutManager.invalidateGlyphs(forCharacterRange: affected, changeInLength: 0, actualCharacterRange: nil)
            setNeedsLayout()
        }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes indexes: UnsafePointer<Int>,
                       font: UIFont, forGlyphRange range: NSRange) -> Int {
        guard let folded else { return 0 }
        var properties = Array(UnsafeBufferPointer(start: props, count: range.length))
        for i in properties.indices where NSLocationInRange(indexes[i], folded) { properties[i] = .null }
        properties.withUnsafeBufferPointer { values in
            layoutManager.setGlyphs(glyphs, properties: values.baseAddress!, characterIndexes: indexes, font: font, forGlyphRange: range)
        }
        return range.length
    }
}

private final class LineGutter: UIView {
    weak var editor: NumberedEditor?
    override func draw(_ rect: CGRect) { editor?.drawNumbers() }
}

struct SourceEditor: UIViewRepresentable {
    static let command = Notification.Name("WorkbenchEditorCommand")
    struct ActionState: Equatable {
        let canUndo: Bool
        let canRedo: Bool
        let canComment: Bool
    }

    let path: [String]
    let onEditing: (Bool) -> Void
    let onActions: (ActionState) -> Void
    let symbols: String
    static let highlightLimit = 150_000
    let text: String
    let selection: NSRange
    let revision: Int
    let onEdit: (String, NSRange?, Int) -> Void
    let onSelect: (NSRange) -> Void
    let size: Double
    let filename: String
    let primary: Bool
    let notify: (String) -> Void
    let onCursor: ((Int, Int) -> Void)?
    @Environment(\.workbenchEditorPalette) private var palette

    init(symbols: String, text: String, selection: NSRange, revision: Int,
         onEdit: @escaping (String, NSRange?, Int) -> Void, onSelect: @escaping (NSRange) -> Void,
         size: Double, filename: String, primary: Bool, notify: @escaping (String) -> Void,
         onCursor: ((Int, Int) -> Void)? = nil, path: [String], onEditing: @escaping (Bool) -> Void,
         onActions: @escaping (ActionState) -> Void) {
        self.path = path
        self.onEditing = onEditing
        self.onActions = onActions
        self.symbols = symbols
        self.text = text
        self.selection = selection
        self.revision = revision
        self.onEdit = onEdit
        self.onSelect = onSelect
        self.size = size
        self.filename = filename
        self.primary = primary
        self.notify = notify
        self.onCursor = onCursor
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        weak var editor: UITextView?
        private var inserting = false
        private var extraSelections: [NSRange] = [] {
            didSet {
                if !extraSelections.isEmpty || !oldValue.isEmpty {
                    (editor as? NumberedEditor)?.markSelections(extraSelections)
                }
            }
        }

        func attach(_ view: UITextView) {
            editor = view
            NotificationCenter.default.addObserver(self, selector: #selector(command(_:)), name: SourceEditor.command, object: nil)
        }

        @objc private func command(_ notification: Notification) {
            let target = notification.userInfo?["path"] as? [String]
            guard target.map({ $0 == parent.path }) ?? parent.primary, let view = editor else { return }
            defer { reportActions(view) }
            if let change = notification.object as? LiteralReplacement {
                guard view.markedTextRange == nil, view.text.utf8.elementsEqual(change.original.utf8) else {
                    parent.notify("The source or text composition changed. Review the replacement again.")
                    return
                }
                (view as? NumberedEditor)?.setFold(nil)
                extraSelections.removeAll()
                let manager = view.undoManager
                manager?.beginUndoGrouping()
                replace(view, NSRange(location: 0, length: view.textStorage.length), change.text,
                        caret: min(view.selectedRange.location, change.text.utf16.count))
                manager?.endUndoGrouping()
                manager?.setActionName("Replace All")
                return
            }
            guard view.markedTextRange == nil else { return }
            switch notification.object as? String {
            case "Undo":
                if let manager = view.undoManager, manager.canUndo { manager.undo() }
            case "Redo":
                if let manager = view.undoManager, manager.canRedo { manager.redo() }
            case "Format JSON":
                do {
                    let formatted = try CodeLex.formatJSON(view.text)
                    replace(view, NSRange(location: 0, length: view.textStorage.length), formatted,
                            caret: min(view.selectedRange.location, formatted.utf16.count))
                } catch { parent.notify(error.localizedDescription) }
            case "Add Cursor":
                guard view.textStorage.length <= SourceEditor.highlightLimit, extraSelections.count < 32,
                      !extraSelections.contains(view.selectedRange) else { return }
                extraSelections.append(view.selectedRange)
                UIAccessibility.post(notification: .announcement, argument: "Cursor added. Move the active cursor to another location.")
            case "Clear Extra Cursors": extraSelections.removeAll()
            case "Matching Delimiter": matchDelimiter(view)
            case "Toggle Comment": comment(view)
            case "Fold / Unfold": toggleFold(view)
            case "Unfold": (view as? NumberedEditor)?.setFold(nil)
            default: break
            }
        }

        private func matchDelimiter(_ view: UITextView) {
            let source = view.textStorage.string as NSString
            let caret = view.selectedRange.location
            let pairs: [unichar: unichar] = [40: 41, 91: 93, 123: 125, 41: 40, 93: 91, 125: 123, 34: 34, 39: 39]
            for start in [caret, caret - 1] where start >= 0 && start < source.length {
                let opening = source.character(at: start)
                guard let closing = pairs[opening] else { continue }
                var forward = [40, 91, 123].contains(opening)
                func escaped(_ index: Int) -> Bool {
                    var offset = index
                    while offset > 0 && source.character(at: offset - 1) == 92 { offset -= 1 }
                    return !(index - offset).isMultiple(of: 2)
                }
                if opening == closing {
                    if escaped(start) { continue }
                    let line = source.lineRange(for: NSRange(location: start, length: 0))
                    let previous = (line.location..<start).filter { source.character(at: $0) == opening && !escaped($0) }
                    forward = previous.count.isMultiple(of: 2)
                }
                let step = forward ? 1 : -1
                var index = start + step
                var depth = 1
                while index >= 0 && index < source.length {
                    let unit = source.character(at: index)
                    if opening == closing && (unit == 10 || unit == 13) { break }
                    if unit == closing && (opening != closing || !escaped(index)) { depth -= 1 }
                    else if opening != closing && unit == opening { depth += 1 }
                    if depth == 0 {
                        (view as? NumberedEditor)?.setFold(nil)
                        let range = NSRange(location: index, length: 1)
                        view.selectedRange = range
                        view.scrollRangeToVisible(range)
                        return
                    }
                    index += step
                }
            }
            parent.notify("Place the cursor beside a matching bracket or quote.")
        }

        private func toggleFold(_ view: UITextView) {
            guard let numbered = view as? NumberedEditor, view.textStorage.length <= SourceEditor.highlightLimit else { return }
            if numbered.folded != nil { numbered.setFold(nil); return }
            let source = view.textStorage.string as NSString
            let line = source.lineRange(for: NSRange(location: view.selectedRange.location, length: 0))
            let start = NSMaxRange(line)
            var end = NSMaxRange(view.selectedRange)
            if end <= start {
                let header = source.substring(with: line)
                let indent = header.prefix { $0 == " " || $0 == "\t" }.count
                end = start
                while end < source.length {
                    let next = source.lineRange(for: NSRange(location: end, length: 0))
                    let text = source.substring(with: next)
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       text.prefix(while: { $0 == " " || $0 == "\t" }).count <= indent { break }
                    end = NSMaxRange(next)
                }
            }
            guard end > start else { parent.notify("Select multiple lines or place the cursor on an indented block header."); return }
            view.selectedRange = NSRange(location: line.location, length: 0)
            numbered.setFold(NSRange(location: start, length: end - start))
        }

        private func replace(_ view: UITextView, _ range: NSRange, _ value: String, caret: Int? = nil) {
            inserting = true
            defer { inserting = false }
            view.selectedRange = range
            if value.isEmpty && range.length > 0 { view.deleteBackward() }
            else { view.insertText(value) }
            if let caret { view.selectedRange = NSRange(location: caret, length: 0) }
        }

        private func editSelections(_ view: UITextView, primary: NSRange, value: String) -> Bool {
            let source = view.textStorage.string as NSString
            var targets = extraSelections.filter { $0 != view.selectedRange }
            guard !targets.isEmpty else { extraSelections.removeAll(); return false }
            if value.isEmpty && view.selectedRange.length == 0 {
                targets = targets.compactMap { target in
                    if target.length > 0 { return target }
                    if primary.location < view.selectedRange.location {
                        return target.location > 0 ? source.rangeOfComposedCharacterSequence(at: target.location - 1) : nil
                    }
                    return target.location < source.length ? source.rangeOfComposedCharacterSequence(at: target.location) : nil
                }
            }
            let ranges = (targets + [primary]).sorted { $0.location < $1.location }
            guard let first = ranges.first, let last = ranges.last, NSMaxRange(last) <= source.length else {
                extraSelections.removeAll()
                return false
            }
            var offset = first.location
            var result = ""
            var cursors: [NSRange] = []
            var active = first.location
            var newOffset = offset
            for range in ranges {
                guard range.location >= offset else { extraSelections.removeAll(); return false }
                let gap = range.location - offset
                result += source.substring(with: NSRange(location: offset, length: gap)) + value
                newOffset += gap + value.utf16.count
                if range == primary { active = newOffset } else { cursors.append(NSRange(location: newOffset, length: 0)) }
                offset = NSMaxRange(range)
            }
            replace(view, NSRange(location: first.location, length: offset - first.location), result, caret: active)
            extraSelections = cursors
            return true
        }

        private func comment(_ view: UITextView) {
            let source = view.textStorage.string as NSString
            let selection = view.selectedRange
            let lines = source.lineRange(for: NSRange(location: selection.location, length: max(0, selection.length - 1)))
            let ext = (parent.filename as NSString).pathExtension.lowercased()
            let prefix: String
            let suffix: String
            switch ext {
            case "html", "htm", "md", "markdown": (prefix, suffix) = ("<!-- ", " -->")
            case "css": (prefix, suffix) = ("/* ", " */")
            case "py", "sh", "bash", "zsh", "yaml", "yml", "toml": (prefix, suffix) = ("# ", "")
            case "sql": (prefix, suffix) = ("-- ", "")
            default: (prefix, suffix) = ("// ", "")
            }
            var pieces: [(String, String)] = []
            var offset = lines.location
            repeat {
                var end = 0, contents = 0
                source.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: offset, length: 0))
                pieces.append((source.substring(with: NSRange(location: offset, length: contents - offset)),
                               source.substring(with: NSRange(location: contents, length: end - contents))))
                offset = end
            } while offset < NSMaxRange(lines)
            let remove = pieces.allSatisfy { $0.0.hasPrefix(prefix) && $0.0.hasSuffix(suffix) }
            let value = pieces.map { body, ending in
                (remove ? String(body.dropFirst(prefix.count).dropLast(suffix.count)) : prefix + body + suffix) + ending
            }.joined()
            replace(view, lines, value)
            view.selectedRange = NSRange(location: lines.location, length: value.utf16.count)
        }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText value: String) -> Bool {
            (view as? NumberedEditor)?.setFold(nil)
            guard !inserting, view.markedTextRange == nil, view.undoManager?.isUndoing != true, view.undoManager?.isRedoing != true else { return true }
            if !extraSelections.isEmpty, editSelections(view, primary: range, value: value) { return false }
            guard ["\n", "(", ")", "[", "]", "{", "}", "\"", "'"].contains(value) else { return true }
            let source = view.textStorage.string as NSString
            if value == "\n" {
                let line = source.lineRange(for: NSRange(location: range.location, length: 0))
                let length = min(256, range.location - line.location)
                let leading = source.substring(with: NSRange(location: line.location, length: length)).prefix { $0 == " " || $0 == "\t" }
                let previous = range.location > 0 ? source.character(at: range.location - 1) : 0
                let indent = String(leading) + ([123, 91, 58].contains(previous) ? "    " : "")
                let crlf = NSMaxRange(line) >= 2 && source.character(at: NSMaxRange(line)-2) == 13 && source.character(at: NSMaxRange(line)-1) == 10
                if !indent.isEmpty || crlf { replace(view, range, (crlf ? "\r\n" : "\n") + indent); return false }
            }
            let pairs = ["(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'"]
            if pairs.values.contains(value), range.length == 0, range.location < source.length,
               source.substring(with: NSRange(location: range.location, length: 1)) == value {
                view.selectedRange = NSRange(location: range.location + 1, length: 0)
                return false
            }
            if let close = pairs[value] {
                let selected = source.substring(with: range)
                replace(view, range, value + selected + close, caret: range.location + 1 + range.length)
                return false
            }
            return true
        }

        private var accessorySymbols: String?

        private func updateAccessoryColors(_ bar: UIToolbar) {
            bar.tintColor = parent.palette.uiColor(\.accent)
            let appearance = UIToolbarAppearance()
            appearance.configureWithOpaqueBackground()
            appearance.backgroundColor = parent.palette.uiColor(\.toolbar)
            appearance.shadowColor = parent.palette.uiColor(\.separator)
            bar.standardAppearance = appearance
            bar.compactAppearance = appearance
            bar.scrollEdgeAppearance = appearance
            bar.compactScrollEdgeAppearance = appearance
        }

        func textViewDidBeginEditing(_ view: UITextView) {
            parent.onEditing(true)
            reportActions(view)
        }

        func textViewDidEndEditing(_ view: UITextView) {
            parent.onEditing(false)
            reportActions(view)
        }

        func textViewShouldBeginEditing(_ view: UITextView) -> Bool {
            updateAccessory(view)
            return true
        }

        func updateAccessory(_ view: UITextView) {
            let symbols = parent.symbols
            guard accessorySymbols != symbols else { return }
            accessorySymbols = symbols
            let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: max(view.bounds.width, 320), height: 44))
            bar.autoresizingMask = [.flexibleWidth]
            updateAccessoryColors(bar)
            func item(_ title: String, _ action: @escaping () -> Void) -> UIBarButtonItem {
                UIBarButtonItem(title: title, primaryAction: UIAction { _ in action() })
            }
            var items = [item("Tab") { [weak view] in view?.insertText("    ") }]
            for symbol in symbols.split(separator: " ").prefix(6) {
                items.append(item(String(symbol)) { [weak view] in view?.insertText(String(symbol)) })
            }
            let snippets = ["if", "for", "function"].map { name in
                UIAction(title: name) { [weak self, weak view] _ in
                    guard let self, let view else { return }
                    let python = self.parent.filename.lowercased().hasSuffix(".py")
                    let rust = self.parent.filename.lowercased().hasSuffix(".rs")
                    let swift = self.parent.filename.lowercased().hasSuffix(".swift")
                    let ext = (self.parent.filename as NSString).pathExtension.lowercased()
                    let java = ext == "java"
                    let templates: [String: String]
                    if python {
                        templates = ["if": "if condition:\n    pass", "for": "for item in items:\n    pass", "function": "def name():\n    pass"]
                    } else if rust || swift {
                        templates = ["if": "if condition {\n    \n}", "for": "for item in items {\n    \n}",
                                     "function": (rust ? "fn" : "func") + " name() {\n    \n}"]
                    } else {
                        templates = ["if": "if (condition) {\n    \n}",
                                     "for": (java ? "for (var item : items)" : "for (const item of items)") + " {\n    \n}",
                                     "function": (java ? "void" : "function") + " name() {\n    \n}"]
                    }
                    guard let value = templates[name] else { return }
                    self.replace(view, view.selectedRange, value)
                }
            }
            items.append(UIBarButtonItem(title: "Snippets", menu: UIMenu(children: snippets)))
            bar.items = items
            view.inputAccessoryView = bar
        }

        var parent: SourceEditor
        private var work: DispatchWorkItem?
        private var rendering = false
        private struct Style: Equatable {
            let size: Double
            let palette: WorkbenchPalette
            let filename: String
        }
        private var style: Style?
        private var renderedStyle: Style?
        private var appliedRevision: Int?
        private var renderedLarge: Bool?
        private var lastNativeSelection: NSRange?
        private var lastActions: ActionState?
        private var reportingActions = false

        private func reportActions(_ view: UITextView) {
            guard !reportingActions else { return }
            reportingActions = true
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                self.reportingActions = false
                let editable = view.isEditable && view.markedTextRange == nil
                let state = ActionState(canUndo: editable && view.undoManager?.canUndo == true,
                                        canRedo: editable && view.undoManager?.canRedo == true,
                                        canComment: editable)
                if self.lastActions != state {
                    self.lastActions = state
                    self.parent.onActions(state)
                }
            }
        }
        private var lastCursor: (line: Int, column: Int)?
        init(_ parent: SourceEditor) { self.parent = parent }

        private func reportCursor(_ view: UITextView, range: NSRange) {
            guard let action = parent.onCursor,
                  let cursor = (view as? NumberedEditor)?.cursor(at: range.location),
                  lastCursor?.line != cursor.line || lastCursor?.column != cursor.column else { return }
            lastCursor = cursor
            action(cursor.line, cursor.column)
        }

        func textViewDidChange(_ view: UITextView) {
            guard !rendering else { return }
            reportActions(view)
            if !inserting { extraSelections.removeAll() }
            let range = view.markedTextRange == nil ? view.selectedRange : nil
            lastNativeSelection = range
            parent.onEdit(view.text, range, view.textStorage.length)
            if let range { reportCursor(view, range: range) }
            let large = view.textStorage.length > SourceEditor.highlightLimit
            if !large || renderedLarge != large || renderedStyle != style { schedule(view) }
        }
        func textViewDidChangeSelection(_ view: UITextView) {
            guard !rendering else { return }
            reportActions(view)
            guard view.markedTextRange == nil else { return }
            let range = view.selectedRange
            lastNativeSelection = range
            let revision = parent.revision
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, view.selectedRange == range,
                      self.parent.revision == revision, self.lastNativeSelection == range else { return }
                self.parent.onSelect(range)
                self.reportCursor(view, range: range)
            }
        }
        func update(_ view: UITextView) {
            reportActions(view)
            if view.markedTextRange == nil {
                let revisionChanged = appliedRevision != parent.revision
                if appliedRevision != nil, revisionChanged {
                    rendering = true
                    (view as? NumberedEditor)?.setFold(nil)
                    extraSelections.removeAll()
                    view.text = parent.text
                    (view as? NumberedEditor)?.refreshLines()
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
                    let revision = parent.revision
                    DispatchQueue.main.async { [weak self, weak view] in
                        guard let self, let view, view.selectedRange == range,
                              self.parent.revision == revision else { return }
                        self.reportCursor(view, range: range)
                    }
                }
            }
            let key = Style(size: parent.size, palette: parent.palette, filename: parent.filename)
            if key != style {
                style = key
                applyChrome(view)
                schedule(view)
            }
        }

        func applyChrome(_ view: UITextView) {
            let palette = parent.palette
            view.overrideUserInterfaceStyle = palette.colors.dark ? .dark : .light
            view.backgroundColor = palette.uiColor(\.editor)
            view.tintColor = palette.uiColor(\.accent)
            view.keyboardAppearance = palette.colors.dark ? .dark : .light
            if let numbered = view as? NumberedEditor {
                numbered.gutterColor = palette.uiColor(\.gutter)
                numbered.textContainerInset.left = max(42, parent.size * 3)
            }
            if let bar = view.inputAccessoryView as? UIToolbar { updateAccessoryColors(bar) }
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
            let palette = parent.palette
            let foreground = palette.uiColor(\.primary)
            let comment = palette.uiColor(\.comment)
            let string = palette.uiColor(\.string)
            let keyword = palette.uiColor(\.keyword)
            let literal = palette.uiColor(\.literal)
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
                    case 1: color = comment
                    case 2: color = string
                    case 3: color = keyword
                    default: color = literal
                    }
                    storage.addAttribute(.foregroundColor, value: color, range: range)
                }
            }
            storage.endEditing()
            view.typingAttributes = [.font: font, .foregroundColor: foreground]
            renderedStyle = style
            rendering = false
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view: UITextView = text.utf16.count > Self.highlightLimit ? UITextView() : NumberedEditor.make()
        context.coordinator.attach(view)
        view.delegate = context.coordinator
        view.accessibilityIdentifier = primary ? "source" : "source.secondary"
        view.accessibilityLabel = primary ? "Source code" : "Split source code"
        view.textContainerInset = UIEdgeInsets(top: 16, left: view is NumberedEditor ? 42 : 12, bottom: 32, right: 12)
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.spellCheckingType = .no
        view.alwaysBounceVertical = true
        view.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        view.textColor = palette.uiColor(\.primary)
        view.text = text
        (view as? NumberedEditor)?.configure()
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        let refreshAccessory = view.isFirstResponder && context.coordinator.parent.symbols != symbols
        context.coordinator.parent = self
        if refreshAccessory {
            context.coordinator.updateAccessory(view)
            view.reloadInputViews()
        }
        context.coordinator.update(view)
    }
}

enum CodeLex {
    static func formatJSON(_ source: String) throws -> String {
        let data = Data(source.utf8)
        _ = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        // Preserve spelling of keys, escapes and numbers, including integers that exceed UInt64.
        let newline = source.contains("\r\n") ? "\r\n" : "\n"
        var result = Data()
        var depth = 0
        var inString = false
        var escaped = false
        var previous: UInt8?
        func line() { result.append(contentsOf: (newline + String(repeating: "  ", count: depth)).utf8) }
        for byte in data {
            guard result.count < ProjectDisk.limit else { throw DiskError.format }
            if inString {
                result.append(byte)
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { inString = false }
                continue
            }
            if [9, 10, 13, 32].contains(byte) { continue }
            let closes = byte == 125 || byte == 93
            let opened = previous == 123 || previous == 91
            if closes { depth = max(0, depth - 1) }
            if (closes && !opened) || (!closes && opened) || previous == 44 { line() }
            result.append(byte)
            if byte == 123 || byte == 91 { depth += 1 }
            if byte == 58 { result.append(32) }
            if byte == 34 { inString = true }
            previous = byte
        }
        if source.hasSuffix("\n") || source.hasSuffix("\r\n") { result.append(contentsOf: newline.utf8) }
        guard result.count <= ProjectDisk.limit else { throw DiskError.format }
        return String(decoding: result, as: UTF8.self)
    }

    private static let wordsByExtension: [String: [String]] = {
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
        var result = groups.mapValues { specific in
            Array(Set((common + " " + specific).split(separator: " ").map(String.init))).sorted()
        }
        for (alias, original) in aliases { result[alias] = result[original] }
        return result
    }()

    static func words(_ filename: String) -> [String] {
        wordsByExtension[(filename as NSString).pathExtension.lowercased()] ?? []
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
