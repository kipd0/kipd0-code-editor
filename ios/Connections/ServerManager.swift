import SwiftUI
import UniformTypeIdentifiers

private struct ServerEditor: View {
    @State var server: Server
    let save: (Server) throws -> Void
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                TextField("Label", text: $server.label)
                TextField("Hostname or IP", text: $server.host)
                TextField("Port", value: $server.port, format: .number.grouping(.never)).keyboardType(.numberPad)
                TextField("Username", text: $server.user)
                Picker("Authentication", selection: $server.keyAuth) {
                    Text("Password").tag(false)
                    Text("Private key").tag(true)
                }
                TextField("SFTP root", text: $server.root)
                Picker("Probe shell", selection: $server.shell) {
                    Text("POSIX (including WSL / Termux)").tag("POSIX")
                    Text("Native Windows PowerShell").tag("PowerShell")
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }.textInputAutocapitalization(.never).autocorrectionDisabled().navigationTitle("Server profile")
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
    init(project: String) {
        _saved = AppStorage(wrappedValue: Data(), "servers.v1." + project)
    }
    var body: some View {
        NavigationStack {
            List {
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                ForEach(servers) { server in
                    NavigationLink { ServerDetail(server: server) } label: {
                        VStack(alignment: .leading) {
                            Text(server.label)
                            Text("\(server.user)@\(server.host) · \(server.port)").font(.caption)
                        }
                    }.swipeActions(allowsFullSwipe: false) {
                        Button("Delete", role: .destructive) { deleting = server }
                        Button("Edit") { editing = server }
                    }.contextMenu {
                        Button("Edit Profile") { editing = server }
                        Button("Delete Profile", role: .destructive) { deleting = server }
                    }
                }
            }.navigationTitle("Servers").toolbar {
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
                    } catch { self.error = error.localizedDescription }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

private struct ExportFile: FileDocument {
    static let readableContentTypes = [UTType.data]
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
                let info = try location.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else { throw GitFailure("Select a regular file.") }
                let file = try FileHandle(forReadingFrom: location)
                defer { try? file.close() }
                var data = Data()
                while let chunk = try file.read(upToCount: 65536), !chunk.isEmpty {
                    guard data.count + chunk.count <= limit else { throw GitFailure("File exceeds the size limit.") }
                    data.append(chunk)
                }
                return data
            }
        }
        if let failure { throw failure }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }.value
}

private struct ServerDetail: View {
    let server: Server
    @State private var secret = ""
    @State private var status = ""
    @State private var job: Task<Void, Never>?
    @State private var challenge: HostChallenge?
    @State private var entries: [RemoteEntry] = []
    @State private var path: [String] = []
    @State private var listed = false
    @State private var command = ""
    @State private var output = ""
    @State private var importing = false
    @State private var importingKey = false
    @State private var exporting = false
    @State private var exportFile: ExportFile?
    @State private var filename = ""
    @State private var uploadURL: URL?
    @State private var sessions: [RemoteTerminal] = []
    @State private var presented: RemoteTerminal?
    @State private var sequence = 0
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Form {
            login
            Section("Connection") {
                Button("Test Connection & Detect Platform") { probe() }.disabled(job != nil)
                if job != nil { Button("Cancel Operation", role: .cancel) { job?.cancel() } }
                if !status.isEmpty { Text(status).textSelection(.enabled) }
            }
            Section("Remote terminal") {
                Button("New SSH Terminal") {
                    sessions.removeAll { $0.finished }
                    sequence += 1
                    let session = RemoteTerminal(server: server, secret: secret, number: sequence)
                    sessions.append(session)
                    presented = session
                }.disabled(sessions.filter { !$0.finished }.count >= 4)
                ForEach(sessions) { session in
                    Button("Open terminal #\(session.number)") { presented = session }
                }
            }
            Section("Execute on server") {
                TextField("Remote command", text: $command).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Execute") { execute(command) }.disabled(command.isEmpty || job != nil)
                if !output.isEmpty { Text(output).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
            }
            files.disabled(job != nil)
        }.navigationTitle(server.label)
        .sheet(item: $presented) { RemoteTerminalView(session: $0) }
        .alert(item: $challenge) { change in
            let previous = change.old.map { "Previously trusted: " + change.fingerprint($0) + "\n" } ?? ""
            return Alert(title: Text(change.old == nil ? "Verify first host key" : "Server key changed"),
                         message: Text("\(server.host):\(server.port)\n" + previous + change.fingerprint(change.new) + "\nCompare with the server administrator before trusting this key."),
                         primaryButton: .destructive(Text(change.old == nil ? "Trust verified key" : "Replace verified key")) {
                do { try change.accept(); status = "Key pinned. Retry the operation." }
                catch { status = error.localizedDescription }
            }, secondaryButton: .cancel())
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            do {
                let url = try result.get()
                if importingKey {
                    start {
                        let bytes = try await importBytes(url, limit: 65536)
                        guard let key = String(data: bytes, encoding: .utf8), key.contains("PRIVATE KEY-----") else { throw GitFailure("Select an OpenSSH or PEM private key.") }
                        secret = key
                        status = "Private key loaded for this screen."
                    }
                } else { uploadURL = url }
            } catch { status = error.localizedDescription }
        }
        .confirmationDialog("Upload a new file?", isPresented: Binding(get: { uploadURL != nil }, set: { if !$0 { uploadURL = nil } }), presenting: uploadURL) { url in
            Button("Upload " + url.lastPathComponent) { upload(url) }
            Button("Cancel", role: .cancel) {}
        } message: { url in Text("Destination: " + ([server.root] + path + [url.lastPathComponent]).joined(separator: "/")) }
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: .data, defaultFilename: filename) { result in
            if case .failure(let error) = result { status = error.localizedDescription }
            exportFile = nil
        }
        .onChange(of: phase) { if $0 == .background { disconnect() } }
        .onDisappear { disconnect() }
    }
    private var login: some View {
        Section("\(server.user)@\(server.host):\(server.port)") {
            if server.keyAuth {
                Button("Import Private Key…") { importingKey = true; importing = true }
            } else {
                SecureField("Password (blank uses saved login)", text: $secret)
                    .textContentType(.password).autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Button("Save Login to Keychain") {
                do { try server.credential.store(Data(secret.utf8)); secret = ""; status = "Login saved on this device." }
                catch { status = error.localizedDescription }
            }.disabled(secret.isEmpty)
            Button("Forget Saved Login") {
                do { try server.credential.remove(); secret = ""; status = "Saved login removed." }
                catch { status = error.localizedDescription }
            }
        }.disabled(job != nil)
    }
    private var files: some View {
        Section("SFTP · " + ([server.root] + path).joined(separator: "/")) {
            Button(listed ? "Refresh Listing" : "Browse Remote Files") { browse(path) }
            if !path.isEmpty { Button("Up One Folder") { browse(Array(path.dropLast())) } }
            if listed {
                Button("Upload New File from Files…") { importingKey = false; importing = true }
                ForEach(entries) { item in
                    Button { if item.directory { browse(path + [item.name]) } else { download(item.name) } }
                    label: { Label(item.name, systemImage: item.directory ? "folder" : "square.and.arrow.down") }
                }
            }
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
    private func upload(_ url: URL) {
        let destination = path + [url.lastPathComponent]
        start {
            let data = try await importBytes(url, limit: Int(WS_MAX_FILE))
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
