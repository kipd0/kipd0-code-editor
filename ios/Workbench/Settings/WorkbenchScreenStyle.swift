import SwiftUI

private struct WorkbenchListStyle: ViewModifier {
    @Environment(\.workbenchPalette) private var palette

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(palette.editor)
            .listRowSeparatorTint(palette.separator)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(palette.toolbar, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

private struct WorkbenchRowStyle: ViewModifier {
    @Environment(\.workbenchPalette) private var palette

    func body(content: Content) -> some View {
        content
            .listRowBackground(palette.explorer)
            .listRowSeparatorTint(palette.separator)
    }
}

private struct WorkbenchFooterStyle: ViewModifier {
    @Environment(\.workbenchPalette) private var palette

    func body(content: Content) -> some View {
        content
            .font(.callout)
            .frame(minHeight: 44)
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.toolbar)
            .overlay(alignment: .top) { Rectangle().fill(palette.separator).frame(height: 1) }
    }
}

extension View {
    func workbenchList() -> some View { modifier(WorkbenchListStyle()) }
    func workbenchRow() -> some View { modifier(WorkbenchRowStyle()) }
    func workbenchFooter() -> some View { modifier(WorkbenchFooterStyle()) }
}

struct WorkbenchScreenRow: View {
    @Environment(\.workbenchPalette) private var palette
    let title: String
    var detail: String? = nil
    let symbol: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(palette.accent)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .font(.body)
                    .foregroundStyle(palette.primary)
                if let detail {
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(palette.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct WorkbenchOperationFooter: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let message: String
    var inProgress = false
    var cancelTitle = "Cancel"
    var cancel: (() -> Void)? = nil

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Group {
                if inProgress { ProgressView(message) }
                else { Text(verbatim: message).textSelection(.enabled) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let cancel {
                Button(action: cancel) {
                    Text(cancelTitle).frame(minHeight: 44).contentShape(Rectangle())
                }
            }
        }
        .workbenchFooter()
    }
}

struct WorkbenchLogOutput: View {
    @Environment(\.workbenchPalette) private var palette
    let text: String
    var wrap = true

    var body: some View {
        ScrollView(wrap ? .vertical : [.horizontal, .vertical]) {
            Text(verbatim: text)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(palette.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(12)
        }
        .background(palette.terminal)
    }
}
