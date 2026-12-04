import SwiftUI

struct AnalysisSetup: View {
    let server: Server
    let secret: String
    @ObservedObject var workspace: Workspace
    @ObservedObject var analysis: RustAnalysis
    var configureServer: (() -> Void)? = nil
    let showEditor: () -> Void
    @State private var directory = ""
    @State private var workspaceDirectory: String?
    @State private var includeTabs = false
    @State private var restoreOnForeground = false
    @State private var resolving = false
    @State private var pathHint: String?
    @State private var resolutionRequest = 0
    @State private var hasPin = false
    @State private var hasLogin = false
    @Environment(\.workbenchPalette) private var palette

    private var rustTabs: [[String]] {
        workspace.tabs.filter { $0.last?.hasSuffix(".rs") == true && workspace.buffers[$0]?.large == false }
    }

    private var location: RemoteWorkspaceLocation? {
        guard let project = workspace.project else { return nil }
        let folder = UserDefaults.standard.string(forKey: RemoteWorkspaceLocation.folderKey(server))
            ?? RemoteWorkspaceLocation.defaultFolder(workspace.externalNames[project] ?? project, server: server)
        return RemoteWorkspaceLocation(project: project, server: server, folder: folder)
    }

    var body: some View {
        Form {
            Text("Send the contents and edits of the listed tabs to rust-analyzer on \(server.label). Other project files come from the last manual sync.")
            let selected = includeTabs ? rustTabs : rustTabs.filter { $0 == workspace.file }
            if selected.isEmpty { Text("Open a small Rust source file first.") }
            ForEach(selected, id: \.self) { Text(verbatim: $0.dropFirst().joined(separator: "/")) }
            Toggle("Include other open Rust tabs", isOn: $includeTabs).disabled(rustTabs.count < 2)
            Section("Remote Cargo directory") {
                TextField("Absolute remote Cargo directory", text: $directory)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                if resolving {
                    ProgressView("Resolving the configured workspace…")
                } else if server.shell != "PowerShell", hasPin && hasLogin {
                    Button("Use Verified Workspace Path") { resolutionRequest += 1 }
                }
                if let pathHint { Text(pathHint).font(.footnote).foregroundStyle(.secondary) }
                Text("Use the absolute directory containing Cargo.toml. For a nested Cargo project, include its subdirectory.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if server.shell == "PowerShell" {
                Text("Rust analysis requires a POSIX server. Select a POSIX profile in Development Tools.")
            } else if !hasPin || !hasLogin {
                Text(!hasPin ? "Verify this server’s host key using Test Connection before starting."
                             : "Save the SSH login in Keychain or provide it in this server’s profile.")
                if let configureServer { Button("Server Login and Host Trust…", action: configureServer) }
            }
            if secret.isEmpty && hasPin && hasLogin {
                Toggle("Reconnect when returning to the app", isOn: $restoreOnForeground)
                Text("Reconnect uses the saved login and shares only the approved tabs with this verified server and Cargo directory.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if !secret.isEmpty {
                Text("To use quick or automatic reconnect, save the login in Keychain before starting analysis.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button("Start Rust Analysis") {
                analysis.start(
                    server, secret: secret, directory: directory, workspace: workspace,
                    includeOpenRustFiles: includeTabs, restoreOnForeground: restoreOnForeground,
                    workspaceDirectory: workspaceDirectory)
                if analysis.active { showEditor() }
            }.disabled(resolving || (try? LSPRoot(directory)) == nil || !hasPin || !hasLogin
                       || server.shell == "PowerShell" || !rustTabs.contains { $0 == workspace.file })
            if !analysis.message.isEmpty { Text(analysis.message) }
        }
        .scrollContentBackground(.hidden).background(palette.explorer)
        .navigationTitle("Remote Rust analysis")
        .task(id: resolutionRequest) { await prefill(resolve: resolutionRequest > 0) }
    }

    private func cargoDirectory(in root: String, location: RemoteWorkspaceLocation) -> String {
        let nested = location.configuredBuildDirectory
        return nested.isEmpty ? root : root + "/" + nested
    }

    @MainActor private func prefill(resolve: Bool) async {
        guard server.shell != "PowerShell", let location else { return }
        let pin = try? server.trust.read()
        hasPin = pin?.count == 32
        hasLogin = !secret.isEmpty || (try? server.credential.read())?.isEmpty == false
        let known = location.previouslyResolved ?? location.configuredAbsolutePath
        if !resolve {
            workspaceDirectory = known
            if let saved = RustAnalysis.savedDirectory(project: location.project, server: server),
               (try? LSPRoot(saved)) != nil {
                directory = saved
                return
            }
            if let known {
                directory = cargoDirectory(in: known, location: location)
                return
            }
        }
        guard let pin, hasPin && hasLogin else {
            pathHint = "Enter the absolute Cargo directory or verify and save the server login to resolve the configured workspace."
            return
        }
        let original = directory
        resolving = true
        pathHint = nil
        defer { resolving = false }
        do {
            let result = try await SSHJob().run(server, secret: secret, expectedPin: pin) {
                try SyncFiles.resolveExistingWorkspace(client: $0, profileRoot: location.server.root, folder: location.folder)
            }
            try Task.checkCancellation()
            guard workspace.project == location.project else { return }
            let root = try LSPRoot(result.path).url.path
            location.rememberResolved(root, hostKey: result.hostKey)
            workspaceDirectory = root
            if directory == original { directory = cargoDirectory(in: root, location: location) }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            pathHint = error is HostChallenge
                ? "The SSH host key changed. Verify it in Test Connection before retrying."
                : "\(error.localizedDescription) Check the SFTP root and Batch Sync folder, or enter the absolute Cargo directory."
        }
    }
}

struct AnalysisPanel: View {
    @ObservedObject var analysis: RustAnalysis
    var embedded = false
    var buildLocations: [BuildLocation] = []
    var openBuildLocation: ((BuildLocation) -> Void)?
    var showEditor: (() -> Void)?
    var setupAnalysis: (() -> Void)?
    var reconnectServer: Server?
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workbenchPalette) private var palette

    var body: some View {
        if embedded {
            List {
                if let openBuildLocation, !buildLocations.isEmpty {
                    Section("Build Output · \(buildLocations.count) locations") {
                        ForEach(buildLocations, id: \.self) { location in
                            Button { openBuildLocation(location) } label: {
                                Label("\(location.path):\(location.line)", systemImage: "arrow.turn.down.right")
                                    .font(.subheadline.monospaced())
                            }
                        }
                    }
                }
                diagnostics
                if !analysis.choices.isEmpty || !analysis.message.isEmpty { result }
                if analysis.ready {
                    DisclosureGroup("Rust language actions") { actions }
                }
                connectionActions
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(palette.terminal)
        } else {
            NavigationStack {
                List {
                    Section(analysis.path.dropFirst().joined(separator: "/")) { actions }
                    result
                    diagnostics
                    connectionActions
                }
                .scrollContentBackground(.hidden)
                .background(palette.explorer)
                .navigationTitle("Rust language tools")
                .toolbar { Button("Done") { dismiss() } }
            }
        }
    }

    private var actions: some View {
        Group {
            ForEach(["completion", "hover", "definition", "references"], id: \.self) { method in
                Button(method.capitalized) { analysis.request(method) }
            }
            TextField("New symbol name", text: $name).textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Review rename") { analysis.request("rename", newName: name) }.disabled(name.isEmpty)
        }.disabled(!analysis.ready)
    }

    private var result: some View {
        Section("Analysis Result") {
            Text(analysis.message.isEmpty ? "Start remote Rust analysis from the editor." : analysis.message)
                .textSelection(.enabled)
            if let hint = analysis.toolchainHint { Text(hint).foregroundStyle(palette.secondary) }
            ForEach(analysis.choices) { choice in
                Button(choice.label) {
                    do {
                        try choice.action()
                        if embedded { showEditor?() } else { dismiss() }
                    } catch { analysis.message = error.localizedDescription }
                }
            }
        }
    }

    private var diagnostics: some View {
        Section("Rust Diagnostics") {
            if let items = analysis.diagnosticItems {
                if items.isEmpty { Text("No diagnostics for the current source.").foregroundStyle(palette.secondary) }
                ForEach(Array(items.enumerated()), id: \.offset) { entry in
                    HStack(alignment: .top, spacing: 8) {
                        let icon = diagnosticIcon(entry.element.severity)
                        Image(systemName: icon.symbol).foregroundStyle(icon.color)
                            .accessibilityLabel(icon.label)
                        Text(entry.element.display).textSelection(.enabled)
                    }.listRowBackground(embedded ? palette.terminal : palette.toolbar)
                }
            } else {
                Text(analysis.active ? "Waiting for diagnostics for the current source." : "Rust analysis is inactive.")
                    .foregroundStyle(palette.secondary)
            }
        }
    }

    private func diagnosticIcon(_ severity: RustDiagnostic.Severity?) -> (symbol: String, color: Color, label: String) {
        switch severity {
        case .error: return ("xmark.circle", palette.error, "Error")
        case .warning: return ("exclamationmark.triangle", palette.warning, "Warning")
        case .hint: return ("lightbulb", palette.secondary, "Hint")
        case .information: return ("info.circle", palette.secondary, "Information")
        case nil: return ("info.circle", palette.secondary, "Diagnostic")
        }
    }

    @ViewBuilder private var connectionActions: some View {
        if analysis.active {
            Button("Stop Analysis", role: .destructive) {
                analysis.stop()
                if !embedded { dismiss() }
            }
        } else {
            if analysis.canReconnect(to: reconnectServer) {
                Button("Reconnect Rust Analysis") { analysis.reconnect() }
            }
            if let setupAnalysis {
                Button("Rust Setup…", action: setupAnalysis)
            }
        }
    }
}

struct AnalysisBar: View {
    @ObservedObject var analysis: RustAnalysis
    let canStart: Bool
    let server: Server?
    let tools: () -> Void
    let setup: () -> Void
    @Environment(\.workbenchPalette) private var palette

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
                        Text(analysis.diagnosticItems.map { "Diagnostics (\($0.count))" } ?? "Diagnostics")
                            .frame(minHeight: 44)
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
                    if analysis.canReconnect(to: server) {
                        Button { analysis.reconnect() } label: { Text("Reconnect Rust Analysis").frame(minHeight: 44) }
                    }
                    Button(action: setup) {
                        Text(analysis.canReconnect(to: server) ? "Rust Setup…" : "Start Rust Analysis…").frame(minHeight: 44)
                    }
                    if !analysis.message.isEmpty {
                        Button(action: tools) { Text("Analysis Details").frame(minHeight: 44) }
                    }
                } else if !analysis.message.isEmpty {
                    Button(action: tools) { Text("Analysis Details").frame(minHeight: 44) }
                }
            }
            .buttonStyle(.bordered).padding(.horizontal, 6)
        }.background(palette.toolbar)
    }
}
