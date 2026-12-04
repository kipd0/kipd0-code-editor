import SwiftUI
import UniformTypeIdentifiers

private struct ServerEditor: View {
    @State var server: Server
    let save: (Server) throws -> Void
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workbenchPalette) private var palette
    var body: some View {
        NavigationStack {
            Form {
                Section("Connection") {
                    TextField("Label", text: $server.label)
                    TextField("Hostname or IP", text: $server.host)
                    TextField("Port", value: $server.port, format: .number.grouping(.never)).keyboardType(.numberPad)
                    TextField("Username", text: $server.user)
                    Picker("Authentication", selection: $server.keyAuth) {
                        Text("Password").tag(false)
                        Text("Private key").tag(true)
                    }
                }
                .workbenchRow()
                Section("Remote workspace") {
                    TextField("SFTP root", text: $server.root)
                    Picker("Probe shell", selection: $server.shell) {
                        Text("POSIX (including WSL / Termux)").tag("POSIX")
                        Text("Native Windows PowerShell").tag("PowerShell")
                    }
                }
                .workbenchRow()
            }
            .workbenchList()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !error.isEmpty {
                    Text(error).foregroundStyle(palette.error).textSelection(.enabled).workbenchFooter()
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("Server Profile")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { try server.validate(); try save(server); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
    }
}

struct ServerManager: View {
    @AppStorage private var saved: Data
    @State private var servers: [Server] = []
    @State private var editing: Server?
    @State private var deleting: Server?
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workbenchPalette) private var palette
    let project: String
    let workspace: Workspace
    let canOpenTerminal: Bool
    let openTerminal: ((Server, String) -> Void)?
    let showEditor: () -> Void
    init(project: String, workspace: Workspace, canOpenTerminal: Bool = true,
         openTerminal: ((Server, String) -> Void)? = nil, showEditor: @escaping () -> Void) {
        self.showEditor = showEditor
        self.project = project
        self.workspace = workspace
        self.canOpenTerminal = canOpenTerminal
        self.openTerminal = openTerminal
        _saved = AppStorage(wrappedValue: Data(), "servers.v1." + project)
    }
    var body: some View {
        NavigationStack {
            List {
                if !error.isEmpty {
                    Text(error).foregroundStyle(palette.error).textSelection(.enabled).workbenchRow()
                } else if servers.isEmpty {
                    WorkbenchScreenRow(title: "No Server Profiles", detail: project, symbol: "server.rack")
                        .workbenchRow()
                }
                ForEach(servers) { server in
                    NavigationLink {
                        ServerDetail(server: server, workspace: workspace, project: project,
                                     canOpenTerminal: canOpenTerminal, openDockTerminal: openTerminal, showEditor: showEditor)
                    } label: {
                        WorkbenchScreenRow(title: server.label, detail: "\(server.user)@\(server.host):\(server.port)",
                                           symbol: "server.rack")
                    }
                    .workbenchRow()
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Delete", role: .destructive) { deleting = server }
                        Button("Edit") { editing = server }
                    }.contextMenu {
                        Button("Edit Profile") { editing = server }
                        Button("Delete Profile", role: .destructive) { deleting = server }
                    }
                }
            }
            .listStyle(.plain)
            .workbenchList()
            .navigationTitle("Servers")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("Add Server") { editing = Server() }.disabled(!error.isEmpty) }
            }
            .onAppear {
                do { servers = saved.isEmpty ? [] : try JSONDecoder().decode([Server].self, from: saved) }
                catch { self.error = "Could not read saved server profiles." }
            }
            .sheet(item: $editing) { original in
                ServerEditor(server: original) { updated in
                    var next = servers
                    if let i = next.firstIndex(where: { $0.id == updated.id }) {
                        if original.credential.account != updated.credential.account { try original.credential.remove() }
                        if original.credential.account != updated.credential.account || original.root != updated.root
                            || original.shell != updated.shell {
                            workspace.analysis.revoke(original)
                            RustAnalysis.forgetDirectory(project: project, server: original)
                        }
                        next[i] = updated
                    } else { next.append(updated) }
                    saved = try JSONEncoder().encode(next)
                    servers = next
                }
            }
            .alert("Delete profile and saved login?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
                Button("Delete", role: .destructive) {
                    do {
                        try item.credential.remove()
                        let next = servers.filter { $0.id != item.id }
                        saved = try JSONEncoder().encode(next)
                        servers = next
                        workspace.analysis.revoke(item)
                        RustAnalysis.forgetDirectory(project: project, server: item)
                    } catch { self.error = error.localizedDescription }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

struct ExportFile: FileDocument {
    static let readableContentTypes = [UTType.data, .zip]
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let content = configuration.file.regularFileContents else { throw CocoaError(.fileReadUnknown) }
        data = content
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

private func importBytes(_ url: URL, limit: Int) async throws -> Data {
    try await Task.detached {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var failure: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { location in
            result = Result {
                try ProjectDisk.readTransferFile(location, limit: limit)
            }
        }
        if let failure { throw failure }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }.value
}

private struct ProjectSourceBrowser: View {
    let workspace: Workspace
    let project: String
    let picked: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workbenchPalette) private var palette
    @State private var folder: [String] = []
    @State private var entries: [Entry] = []
    @State private var error = ""
    var body: some View {
        NavigationStack {
            List {
                if !error.isEmpty {
                    Text(error).foregroundStyle(palette.error).textSelection(.enabled).workbenchRow()
                }
                if !folder.isEmpty {
                    Button { entries = []; folder.removeLast() } label: {
                        WorkbenchScreenRow(title: "Up One Folder", symbol: "arrow.up")
                    }
                    .workbenchRow()
                }
                ForEach(entries) { item in
                    Button {
                        if item.folder { entries = []; folder.append(item.name) }
                        else { picked(item.path) }
                    } label: {
                        WorkbenchScreenRow(title: item.name, symbol: item.folder ? "folder" : "doc")
                    }
                    .workbenchRow()
                }
            }
            .listStyle(.plain)
            .workbenchList()
            .navigationTitle(folder.last ?? "Project Files")
            .toolbar { Button("Cancel") { dismiss() } }
            .task(id: folder) {
                do {
                    let items = try await workspace.uploadEntries([project] + folder)
                    try Task.checkCancellation()
                    entries = items
                    error = ""
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        }
    }
}

private struct PendingUpload {
    let data: Data
    let destination: [String]
}

private struct ServerDetail: View {
    let server: Server
    let workspace: Workspace
    let project: String
    let canOpenTerminal: Bool
    let openDockTerminal: ((Server, String) -> Void)?
    let showEditor: () -> Void
    @State private var secret = ""
    @State private var status = ""
    @State private var job: Task<Void, Never>?
    @State private var challenge: HostChallenge?
    @State private var entries: [RemoteEntry] = []
    @State private var path: [String] = []
    @State private var listed = false
    @State private var command = ""
    @State private var output = ""
    private enum FilePurpose { case upload, key }
    @State private var filePurpose = FilePurpose.upload
    @State private var importingFile = false
    @State private var selectingProjectFile = false
    @State private var exporting = false
    @State private var exportFile: ExportFile?
    @State private var filename = ""
    @State private var pending: PendingUpload?
    @State private var sessions: [RemoteTerminal] = []
    @State private var configuringAnalysis = false
    @State private var forwarding = false
    @State private var building = false
    @State private var syncing = false
    @State private var presented: RemoteTerminal?
    @State private var sequence = 0
    @Environment(\.scenePhase) private var phase
    @Environment(\.workbenchPalette) private var palette

    var body: some View {
        Form {
            Section {
                WorkbenchScreenRow(title: "\(server.user)@\(server.host):\(server.port)",
                                   detail: server.root, symbol: "server.rack")
                Button { probe() } label: {
                    Label("Test Connection & Detect Platform", systemImage: "bolt.horizontal.circle")
                }
                .disabled(job != nil)
            }
            .workbenchRow()
            login
            Section("Development Tools") {
                Button(action: openTerminal) {
                    Label("New SSH Terminal", systemImage: "terminal")
                }
                .disabled(!canOpenTerminal || sessions.filter { !$0.finished }.count >= 4)
                ForEach(sessions) { session in
                    Button("Open terminal #\(session.number)") { presented = session }
                }
                Button { building = true } label: { Label("Remote Builds…", systemImage: "hammer") }
                    .disabled(job != nil)
                Button { syncing = true } label: { Label("Batch Sync…", systemImage: "arrow.triangle.2.circlepath") }
                    .disabled(job != nil)
                if server.shell != "PowerShell" {
                    Button { configuringAnalysis = true } label: {
                        Label("Remote Rust Analysis", systemImage: "text.magnifyingglass")
                    }
                }
                Button { forwarding = true } label: { Label("Remote Web Preview", systemImage: "safari") }
            }
            .workbenchRow()
            files.disabled(job != nil)
            Section("Execute on server") {
                TextField("Remote command", text: $command).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Execute") { execute(command) }.disabled(command.isEmpty || job != nil)
                if !output.isEmpty {
                    Text(verbatim: output)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(palette.primary)
                        .textSelection(.enabled)
                        .listRowBackground(palette.terminal)
                }
            }
            .workbenchRow()
        }
        .workbenchList()
        .navigationTitle(server.label)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if job != nil || !status.isEmpty {
                WorkbenchOperationFooter(message: status.isEmpty ? "Working…" : status,
                                         inProgress: job != nil, cancelTitle: "Cancel Operation",
                                         cancel: job == nil ? nil : { job?.cancel() })
            }
        }
        .sheet(isPresented: $configuringAnalysis) {
            NavigationStack {
                AnalysisSetup(server: server, secret: secret, workspace: workspace, analysis: workspace.analysis, showEditor: showEditor)
                    .toolbar { Button("Done") { configuringAnalysis = false } }
            }
        }
        .sheet(isPresented: $forwarding) {
            NavigationStack {
                ForwardPreview(server: server, secret: secret)
                    .toolbar { Button("Done") { forwarding = false } }
            }
        }
        .sheet(isPresented: $building) {
            SyncPanel(workspace: workspace, project: project, server: server, secret: $secret, builds: true, showEditor: showEditor)
        }
        .sheet(isPresented: $syncing) {
            SyncPanel(workspace: workspace, project: project, server: server, secret: $secret)
        }
        .sheet(item: $presented) { session in
            RemoteTerminalView(session: session, canReconnect: { sessions.filter { !$0.finished }.count < 4 }, reconnect: openTerminal)
        }
        .alert(item: $challenge) { change in
            let previous = change.old.map { "Previously trusted: " + change.fingerprint($0) + "\n" } ?? ""
            return Alert(title: Text(change.old == nil ? "Verify first host key" : "Server key changed"),
                         message: Text("\(server.host):\(server.port)\n" + previous + change.fingerprint(change.new) + "\nCompare with the server administrator before trusting this key."),
                         primaryButton: .destructive(Text(change.old == nil ? "Trust verified key" : "Replace verified key")) {
                do {
                    try change.accept()
                    workspace.analysis.revoke(server)
                    status = "Key pinned. Retry the operation."
                }
                catch { status = error.localizedDescription }
            }, secondaryButton: .cancel())
        }
        .sheet(isPresented: $selectingProjectFile) {
            ProjectSourceBrowser(workspace: workspace, project: project) { selected in
                selectingProjectFile = false
                guard let name = selected.last else { return }
                prepareUpload(name) { try await workspace.uploadBytes(selected) }
            }
        }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.data], onCompletion: receiveFile)
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: .data, defaultFilename: filename) { result in
            if case .failure(let error) = result { status = error.localizedDescription }
            exportFile = nil
        }
        .onChange(of: phase) { phase in
            if phase == .background {
                job?.cancel()
                secret = ""
            }
        }
        .onDisappear { disconnect() }
    }
    private func openTerminal() {
        guard canOpenTerminal, sessions.filter({ !$0.finished }).count < 4 else { return }
        if let openDockTerminal {
            openDockTerminal(server, secret)
            secret = ""
            return
        }
        // Retain recent disconnected screens so their scrollback stays accessible.
        while sessions.count >= 8, let index = sessions.firstIndex(where: { $0.finished }) {
            sessions.remove(at: index)
        }
        sequence += 1
        let session = RemoteTerminal(server: server, secret: secret, number: sequence)
        sessions.append(session)
        presented = session
    }
    private var login: some View {
        Section("Authentication") {
            if server.keyAuth {
                Button("Import Private Key…") { filePurpose = .key; importingFile = true }
            } else {
                SecureField("Password (blank uses saved login)", text: $secret)
                    .textContentType(.password).autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Button("Save Login to Keychain") {
                do { try server.credential.store(Data(secret.utf8)); secret = ""; status = "Login saved on this device." }
                catch { status = error.localizedDescription }
            }.disabled(secret.isEmpty)
            Button("Forget Saved Login") {
                do {
                    try server.credential.remove()
                    workspace.analysis.revoke(server)
                    secret = ""
                    status = "Saved login removed."
                }
                catch { status = error.localizedDescription }
            }
        }
        .workbenchRow()
        .disabled(job != nil)
    }
    @ViewBuilder private var files: some View {
        Section("SFTP") {
            Text(verbatim: ([server.root] + path).joined(separator: "/"))
                .font(.callout.monospaced()).textSelection(.enabled)
            Button(listed ? "Refresh Listing" : "Browse Remote Files") { browse(path) }
            if !path.isEmpty { Button("Up One Folder") { browse(Array(path.dropLast())) } }
            if listed && pending == nil {
                Button("Upload from Files…") { filePurpose = .upload; importingFile = true }
                Button("Upload from Project…") { selectingProjectFile = true }
            }
        }.workbenchRow()
        if let pending {
            Section("Review Upload") {
                LabeledContent("Destination", value: ([server.root] + pending.destination).joined(separator: "/"))
                    .textSelection(.enabled)
                Button("Confirm Upload (\(pending.data.count) bytes)") { upload(pending) }
                Button("Cancel Upload", role: .cancel) { self.pending = nil }
            }.workbenchRow()
        }
        if listed {
            Section("Remote Files") {
                if entries.isEmpty { Text("This folder is empty.").foregroundStyle(palette.secondary) }
                ForEach(entries) { item in
                    Button { if item.directory { browse(path + [item.name]) } else { download(item.name) } }
                    label: {
                        WorkbenchScreenRow(title: item.name, detail: item.directory ? nil : "Download",
                                           symbol: item.directory ? "folder" : "square.and.arrow.down")
                    }
                }
            }.workbenchRow()
        }
    }

    private func receiveFile(_ result: Result<URL, Error>) {
        switch result {
        case let .success(url):
            switch filePurpose {
            case .key:
                start {
                    let bytes = try await importBytes(url, limit: 65536)
                    guard let key = String(data: bytes, encoding: .utf8), key.contains("PRIVATE KEY-----") else {
                        throw GitFailure("Select an OpenSSH or PEM private key.")
                    }
                    secret = key
                    status = "Private key loaded for this screen."
                }
            case .upload:
                prepareUpload(url.lastPathComponent) { try await importBytes(url, limit: Int(WS_MAX_FILE)) }
            }
        case let .failure(error):
            if (error as NSError).code != NSUserCancelledError { status = error.localizedDescription }
        }
    }
    private func start(_ action: @escaping @MainActor () async throws -> Void) {
        guard job == nil else { return }
        status = "Working…"
        job = Task { @MainActor in
            defer { job = nil }
            do { try await action() }
            catch let change as HostChallenge { status = "Authentication withheld pending verification."; challenge = change }
            catch { status = Task.isCancelled ? "Operation cancelled. Check remote state before retrying a transfer." : error.localizedDescription }
        }
    }
    private func disconnect() {
        job?.cancel()
        sessions.forEach { $0.end() }
        secret = ""
    }
    private func browse(_ target: [String]) {
        pending = nil
        start {
            let result = try await SSHJob().run(server, secret: secret) { client in
                let buffers = SSHBuffers()
                try buffers.files(client, server: server, path: target, op: Int32(WS_LIST))
                return buffers.entries.sorted { $0.directory != $1.directory ? $0.directory : $0.name < $1.name }
            }
            entries = result
            path = target
            listed = true
            status = "\(result.count) entries."
        }
    }
    private func prepareUpload(_ name: String, read: @escaping () async throws -> Data) {
        let destination = path + [name]
        start {
            let bytes = try await read()
            try Task.checkCancellation()
            pending = PendingUpload(data: bytes, destination: destination)
            status = "Review the destination in SFTP and confirm the upload."
        }
    }

    private func upload(_ file: PendingUpload) {
        pending = nil
        let data = file.data, destination = file.destination
        start {
            try Task.checkCancellation()
            try await SSHJob().run(server, secret: secret) { c in
                try SSHBuffers().files(c, server: server, path: destination, op: Int32(WS_PUT), upload: data)
            }
            status = "Uploaded \(data.count) bytes. Refresh the listing."
        }
    }
    private func download(_ name: String) {
        let source = path + [name]
        start {
            let bytes = try await SSHJob().run(server, secret: secret) { c in
                let buffers = SSHBuffers()
                try buffers.files(c, server: server, path: source, op: Int32(WS_GET))
                return buffers.bytes
            }
            try Task.checkCancellation()
            filename = name
            exportFile = ExportFile(bytes)
            status = "Downloaded \(bytes.count) bytes. Choose where to save."
            exporting = true
        }
    }
    private func probe() {
        let probe = server.shell == "PowerShell"
            ? "powershell.exe -NoProfile -NonInteractive -Command \"[System.Environment]::OSVersion.VersionString\""
            : "uname -srm; if [ -n \"$TERMUX_VERSION\" ]; then echo Termux; fi; if [ -n \"$WSL_DISTRO_NAME\" ]; then echo WSL; fi"
        execute(probe)
    }
    private func execute(_ text: String) {
        start {
            let result = try await SSHJob().run(server, secret: secret) { c -> (String, Int32) in
                let buffers = SSHBuffers(limit: 65536)
                let code = try buffers.command(c, text: text)
                var display = String(decoding: buffers.bytes, as: UTF8.self)
                if !buffers.diagnostic.isEmpty { display += "\n[stderr]\n" + String(decoding: buffers.diagnostic, as: UTF8.self) }
                if buffers.truncated { display += "\n[Output truncated]" }
                return (display, code)
            }
            output = result.0
            status = "SSH exec · exit \(result.1)"
        }
    }
}
