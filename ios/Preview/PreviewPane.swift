import SwiftUI

struct PreviewPane: View {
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
            HStack {
                Text(path.last ?? "Preview").font(.subheadline.monospaced()).lineLimit(1)
                    .accessibilityIdentifier("preview.filename")
                Spacer(minLength: 0)
                if kind == .web {
                    Button { showConsole.toggle() } label: {
                        Image(systemName: showConsole ? "terminal.fill" : "terminal")
                    }.accessibilityLabel(showConsole ? "Hide JavaScript Console" : "Show JavaScript Console")
                }
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Refresh Preview")
                if splitAvailable {
                    Button(action: changeLayout) {
                        Image(systemName: fullscreen ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right")
                    }.accessibilityLabel(fullscreen ? "Split Preview" : "Fullscreen Preview")
                }
                Button(action: close) { Image(systemName: "xmark") }.accessibilityLabel("Close Preview")
            }
            .buttonStyle(PreviewToolbarButton())
            .padding(.horizontal, 8)
            .background(.bar)
            Divider()
            Group {
                if usesWebView {
                    PreviewWebView(workspace: workspace, path: path, revision: revision, report: receive)
                } else if let document {
                    PreviewDocumentView(document: document, filename: filename).id(revision)
                } else {
                    Color(uiColor: .systemBackground)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(loading || error != nil)
            .overlay {
                if let error {
                    VStack(spacing: 12) {
                        Text(error).multilineTextAlignment(.center)
                        Button("Refresh Preview") { refresh() }.buttonStyle(.bordered)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemBackground))
                } else if loading {
                    ProgressView("Loading Preview")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .systemBackground))
                }
            }
            if kind == .web && showConsole { console }
        }
        .background(Color(uiColor: .systemBackground))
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
            Divider()
            HStack {
                Text("JavaScript Console").font(.caption.bold())
                Spacer()
                Button("Clear") { logs.removeAll() }.disabled(logs.isEmpty)
            }.padding(.horizontal, 12)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if logs.isEmpty {
                            Text("Console output will appear here.").foregroundStyle(.secondary)
                        }
                        ForEach(logs) { log in
                            Text(verbatim: "[\(log.level)] \(log.text)")
                                .foregroundStyle(log.level == "error" ? .red : .primary)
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
        .frame(height: 155)
        .background(Color(uiColor: .secondarySystemBackground))
    }
}

struct PreviewToolbarButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}
