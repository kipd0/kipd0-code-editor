import SwiftUI

@MainActor
final class LocalCommandSession: ObservableObject {
    @Published var input = ""
    @Published private(set) var output = ""
    @Published private(set) var history: [String] = []
    @Published private(set) var running = false
    static let commands = ["help", "pwd", "ls", "cat", "git status", "clear"]

    func run(in workspace: Workspace, project: String) {
        let command = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !running, !command.isEmpty else { return }
        history = [command] + Array(history.filter { $0 != command }.prefix(29))
        input = ""
        if command == "clear" {
            output = ""
            return
        }
        running = true
        Task {
            defer { running = false }
            let result: String
            do { result = try await workspace.localCommand(command, project: project) }
            catch { result = error.localizedDescription }
            let separation = output.isEmpty ? "" : output + "\n"
            output = String((separation + "› " + command + "\n" + result).suffix(65536))
        }
    }
}

@MainActor
struct LocalConsole: View {
    let workspace: Workspace
    let project: String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var console = LocalCommandSession()

    var body: some View {
        NavigationStack {
            LocalConsoleContent(workspace: workspace, project: project, console: console)
                .navigationTitle("Local · " + (workspace.externalNames[project] ?? project))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
        }
    }
}

@MainActor
struct LocalConsoleContent: View {
    let workspace: Workspace
    let project: String
    @ObservedObject var console: LocalCommandSession
    @Environment(\.workbenchPalette) private var palette
    private var completions: [String] { LocalCommandSession.commands.filter { $0.hasPrefix(console.input) } }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    if !console.output.isEmpty {
                        Text(console.output)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    Color.clear.frame(height: 1).id("terminal.local.end").accessibilityHidden(true)
                }
                .onAppear { proxy.scrollTo("terminal.local.end", anchor: .bottom) }
                .onChange(of: console.output) { _ in proxy.scrollTo("terminal.local.end", anchor: .bottom) }
            }
            Rectangle().fill(palette.separator).frame(height: 1)
            HStack(spacing: 0) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.success)
                    .padding(.horizontal, 8)
                    .accessibilityHidden(true)
                TextField("Command (help for list)", text: $console.input)
                    .font(.system(.footnote, design: .monospaced))
                    .submitLabel(.go)
                    .onSubmit(run)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("terminal.local.input")
                Menu {
                    if !completions.isEmpty {
                        Section("Completion") {
                            ForEach(completions, id: \.self) { cmd in Button(cmd) { console.input = cmd } }
                        }
                    }
                    if !console.history.isEmpty {
                        Section("History") {
                            ForEach(console.history, id: \.self) { cmd in Button(cmd) { console.input = cmd } }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .disabled(completions.isEmpty && console.history.isEmpty)
                .accessibilityLabel("Command completion and history")
                if console.running {
                    ProgressView().frame(width: 44, height: 44).accessibilityLabel("Running command")
                } else {
                    Button(action: run) {
                        Image(systemName: "return").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Run local command")
                    .disabled(console.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.disabled(console.running)
        }
        .foregroundStyle(palette.primary)
        .background(palette.terminal)
        .tint(palette.accent)
    }

    private func run() {
        console.run(in: workspace, project: project)
    }
}
