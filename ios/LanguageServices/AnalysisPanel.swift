import SwiftUI

struct AnalysisSetup: View {
    let server: Server
    let secret: String
    @ObservedObject var workspace: Workspace
    @ObservedObject var analysis: RustAnalysis
    @State private var directory = ""
    @State private var includeTabs = false
    @State private var restoreOnForeground = false
    let showEditor: () -> Void

    private var rustTabs: [[String]] {
        workspace.tabs.filter { $0.last?.hasSuffix(".rs") == true && workspace.buffers[$0]?.large == false }
    }

    var body: some View {
        Form {
            Text(
                "Send the contents and edits of the listed tabs to rust-analyzer on \(server.label). Other project files come from the last manual sync."
            )
            let selected = includeTabs ? rustTabs : rustTabs.filter { $0 == workspace.file }
            if selected.isEmpty { Text("Open a small Rust source file first.") }
            ForEach(selected, id: \.self) { Text(verbatim: $0.dropFirst().joined(separator: "/")) }
            Toggle("Include other open Rust tabs", isOn: $includeTabs).disabled(rustTabs.count < 2)
            TextField("Absolute remote Cargo directory", text: $directory)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            if secret.isEmpty {
                Toggle("Reconnect when returning to the app", isOn: $restoreOnForeground)
                Text("Reconnect uses the saved login and shares only the approved tabs with this verified server and Cargo directory.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("To use quick or automatic reconnect, save the login in Keychain before starting analysis.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button("Start Rust Analysis") {
                analysis.start(
                    server, secret: secret, directory: directory, workspace: workspace,
                    includeOpenRustFiles: includeTabs, restoreOnForeground: restoreOnForeground)
                if analysis.active { showEditor() }
            }.disabled(directory.isEmpty || server.shell == "PowerShell" || !rustTabs.contains { $0 == workspace.file })
            if !analysis.message.isEmpty { Text(analysis.message) }
        }.navigationTitle("Remote Rust analysis")
            .onAppear {
                guard directory.isEmpty, let project = workspace.project else { return }
                if let saved = RustAnalysis.savedDirectory(project: project, server: server) {
                    directory = saved
                    return
                }
                let label =
                    "kipd0-" + (workspace.externalNames[project] ?? project)
                let folder =
                    UserDefaults.standard.string(forKey: "sync.v1." + server.id.uuidString + ".folder")
                    ?? (SyncPolicy.validName(label) ? label : "kipd0-" + server.id.uuidString)
                if server.root.hasPrefix("/") {
                    directory = (server.root as NSString).appendingPathComponent(folder)
                }
            }
    }
}

struct AnalysisPanel: View {
    @ObservedObject var analysis: RustAnalysis
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section(analysis.path.dropFirst().joined(separator: "/")) {
                    ForEach(["completion", "hover", "definition", "references"], id: \.self) { method in
                        Button(method.capitalized) { analysis.request(method) }
                    }
                    TextField("New symbol name", text: $name).textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Review rename") { analysis.request("rename", newName: name) }.disabled(
                        name.isEmpty)
                }.disabled(!analysis.ready)
                Section("Result") {
                    Text(
                        analysis.message.isEmpty
                            ? "Start remote Rust analysis from a server profile." : analysis.message
                    ).textSelection(.enabled)
                    if let hint = analysis.toolchainHint { Text(hint).foregroundStyle(.secondary) }
                    ForEach(analysis.choices) { choice in
                        Button(choice.label) {
                            do {
                                try choice.action()
                                dismiss()
                            } catch { analysis.message = error.localizedDescription }
                        }
                    }
                }
                Section("Diagnostics") {
                    if analysis.diagnostics.isEmpty { Text("No diagnostics received for this version.") }
                    ForEach(Array(analysis.diagnostics.enumerated()), id: \.offset) { Text($0.element) }
                }
                if analysis.active {
                    Button("Stop analysis") {
                        analysis.stop()
                        dismiss()
                    }
                } else if analysis.canReconnect {
                    Button("Reconnect Rust Analysis") { analysis.reconnect() }
                }
            }.navigationTitle("Rust language tools")
                .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct AnalysisBar: View {
    @ObservedObject var analysis: RustAnalysis
    let canStart: Bool
    let tools: () -> Void
    let setup: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                if analysis.active {
                    Menu {
                        ForEach(["hover", "definition", "references"], id: \.self) { method in
                            Button(method.capitalized) { analysis.request(method); tools() }.disabled(!analysis.ready)
                        }
                        Button("Rename Symbol…", action: tools).disabled(!analysis.ready)
                        Button("Completions and Diagnostics", action: tools)
                        Button("Stop Analysis", role: .destructive) { analysis.stop() }
                    } label: {
                        Label(analysis.ready ? "Rust Actions" : "Connecting Rust Analysis…", systemImage: "text.magnifyingglass")
                            .frame(minHeight: 44)
                    }
                    Button {
                        tools()
                    } label: {
                        Text("Diagnostics (\(analysis.diagnostics.count))").frame(minHeight: 44)
                    }
                    ForEach(analysis.suggestions) { choice in
                        Button {
                            do { try choice.action() } catch {
                                analysis.message = error.localizedDescription
                                tools()
                            }
                        } label: {
                            Text(verbatim: choice.label).lineLimit(1).frame(minHeight: 44)
                        }
                    }
                } else if canStart {
                    if analysis.canReconnect {
                        Button { analysis.reconnect() } label: { Text("Reconnect Rust Analysis").frame(minHeight: 44) }
                    }
                    Button(action: setup) {
                        Text(analysis.canReconnect ? "Rust Setup…" : "Start Rust Analysis…").frame(minHeight: 44)
                    }
                    if !analysis.message.isEmpty {
                        Button(action: tools) { Text("Analysis Details").frame(minHeight: 44) }
                    }
                } else if !analysis.message.isEmpty {
                    Button(action: tools) { Text("Analysis Details").frame(minHeight: 44) }
                }
            }
            .buttonStyle(.bordered).padding(.horizontal, 6)
        }.background(.bar)
    }
}
