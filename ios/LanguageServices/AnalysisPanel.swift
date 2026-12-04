import SwiftUI

struct AnalysisSetup: View {
    let server: Server
    let secret: String
    @ObservedObject var workspace: Workspace
    @ObservedObject var analysis: RustAnalysis
    @State private var directory = ""
    @State private var includeTabs = false
    let showEditor: () -> Void

    var body: some View {
        Form {
            Text(
                "Analyze the open Rust file using \(server.label). Its current text and subsequent edits go to rust-analyzer until you stop analysis or leave this file. Other project files come from the last manual sync."
            )
            Text(workspace.file?.dropFirst().joined(separator: "/") ?? "Open a Rust source file first.")
            Toggle("Also analyze currently open small Rust tabs", isOn: $includeTabs)
            TextField("Absolute remote Cargo directory", text: $directory)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("Start analysis of this file") {
                analysis.start(
                    server, secret: secret, directory: directory, workspace: workspace,
                    includeOpenRustFiles: includeTabs)
                if analysis.active { showEditor() }
            }.disabled(directory.isEmpty || server.shell == "PowerShell")
            if !analysis.message.isEmpty { Text(analysis.message) }
        }.navigationTitle("Remote Rust analysis")
            .onAppear {
                let label =
                    "kipd0-" + (workspace.externalNames[workspace.project ?? ""] ?? workspace.project ?? "")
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
                }
            }.navigationTitle("Rust language tools")
                .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct AnalysisBar: View {
    @ObservedObject var analysis: RustAnalysis
    let tools: () -> Void
    var body: some View {
        if analysis.active {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Button("Rust tools · \(analysis.diagnostics.count) diagnostics", action: tools)
                    ForEach(analysis.suggestions) { choice in
                        Button(choice.label) {
                            do { try choice.action() } catch {
                                analysis.message = error.localizedDescription
                                tools()
                            }
                        }
                    }
                }.buttonStyle(.bordered).padding(4)
            }
        } else if !analysis.message.isEmpty {
            Button("Rust analysis stopped · Details", action: tools)
        }
    }
}
