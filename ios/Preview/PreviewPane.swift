import SwiftUI

struct PreviewPane: View {
    @Environment(\.workbenchPalette) private var palette
    let workspace: Workspace
    let path: [String]
    let splitAvailable: Bool
    let fullscreen: Bool
    let changeLayout: () -> Void
    let close: () -> Void

    @State private var revision = UUID()
    @State private var edit: UUID?
    @State private var loading = true
    @State private var error: String?
    @State private var showConsole = false
    @State private var logs: [PreviewLog] = []
    @State private var document: PreviewDocument?

    private var filename: String { path.last ?? "" }
    private var kind: PreviewKind? { PreviewKind(filename: filename) }
    private var usesWebView: Bool { kind == .web || PreviewKind.isSVG(filename) }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    title
                    Spacer(minLength: 4)
                    previewActions
                    closeButton
                }
                HStack(spacing: 0) {
                    title
                    Spacer(minLength: 4)
                    Menu {
                        previewActions.labelStyle(.titleAndIcon)
                    } label: {
                        Label("Preview Options", systemImage: "ellipsis").labelStyle(.iconOnly)
                    }
                    closeButton
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(PreviewToolbarButton())
            .padding(.horizontal, 8)
            .background(palette.toolbar)
            Rectangle().fill(palette.separator).frame(height: 1)
            Group {
                if usesWebView {
                    PreviewWebView(workspace: workspace, path: path, revision: revision, report: receive)
                } else if let document {
                    PreviewDocumentView(document: document, filename: filename).id(revision)
                } else {
                    palette.editor
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(loading || error != nil)
            .overlay {
                if let error {
                    VStack(spacing: 12) {
                        Text(error).multilineTextAlignment(.center)
                        Button("Refresh Preview") { refresh() }.buttonStyle(.bordered).controlSize(.large)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.editor)
                } else if loading {
                    ProgressView("Loading Preview")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(palette.editor)
                }
            }
            if kind == .web && showConsole { console }
        }
        .foregroundStyle(palette.primary)
        .background(palette.editor)
        .onReceive(workspace.previewChanges) { changed in
            if changed == path || (kind == .web && changed.first == path.first) { edit = UUID() }
        }
        .task(id: edit) {
            guard edit != nil else { return }
            do {
                try await Task.sleep(nanoseconds: 450_000_000)
                refresh()
            } catch {}
        }
        .task(id: revision) {
            guard !usesWebView, let kind else { return }
            loading = true
            error = nil
            document = nil
            do {
                let buffer = workspace.buffers[path]
                let text = buffer?.dirty == true ? buffer?.text : nil
                let saved = text == nil ? try await workspace.previewBytes(path) : nil
                let rendered = try await PreviewDocument.open(kind: kind, saved: saved, text: text)
                try Task.checkCancellation()
                document = rendered
                loading = false
            } catch {
                guard !Task.isCancelled else { return }
                loading = false
                self.error = error.localizedDescription
            }
        }
    }

    private var title: some View {
        Label(path.last ?? "Preview", systemImage: "eye")
            .labelStyle(.titleAndIcon)
            .font(.subheadline.monospaced())
            .lineLimit(1)
            .accessibilityIdentifier("preview.filename")
    }

    @ViewBuilder private var previewActions: some View {
        if kind == .web {
            Button { showConsole.toggle() } label: {
                Label(showConsole ? "Hide JavaScript Console" : "Show JavaScript Console",
                      systemImage: showConsole ? "terminal.fill" : "terminal")
            }
        }
        Button { refresh() } label: { Label("Refresh Preview", systemImage: "arrow.clockwise") }
        if splitAvailable {
            Button(action: changeLayout) {
                Label(fullscreen ? "Split Preview" : "Fullscreen Preview",
                      systemImage: fullscreen ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right")
            }
        }
    }

    private var closeButton: some View {
        Button(action: close) { Label("Close Preview", systemImage: "xmark") }
    }

    private func refresh() {
        edit = nil
        revision = UUID()
    }

    private func receive(_ event: PreviewWebEvent) {
        switch event {
        case .loading:
            logs.removeAll()
            loading = true
            error = nil
        case .ready:
            loading = false
        case .failed(let message):
            loading = false
            error = message
        case .logs(let batch):
            logs.append(contentsOf: batch)
            if logs.count > 100 { logs.removeFirst(logs.count - 100) }
        }
    }

    private var console: some View {
        VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(palette.separator).frame(height: 1)
            HStack {
                Text("JavaScript Console").font(.caption.bold())
                Spacer()
                Button("Clear") { logs.removeAll() }.frame(minHeight: 44).disabled(logs.isEmpty)
            }.padding(.horizontal, 12)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if logs.isEmpty {
                            Text("No console messages").foregroundStyle(palette.secondary)
                        }
                        ForEach(logs) { log in
                            Text(verbatim: "[\(log.level)] \(log.text)")
                                .foregroundStyle(log.level == "error" ? palette.error : palette.primary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .font(.caption.monospaced())
                }
                .onChange(of: logs.last?.id) { id in
                    if let id { reader.scrollTo(id, anchor: .bottom) }
                }
            }
        }
        .frame(idealHeight: 140, maxHeight: 155)
        .background(palette.terminal)
    }
}

struct PreviewToolbarButton: ButtonStyle {
    @Environment(\.workbenchPalette) private var palette
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? palette.primary : palette.secondary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .background(configuration.isPressed ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}
