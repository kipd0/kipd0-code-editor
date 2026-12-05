import SwiftUI
import UniformTypeIdentifiers

struct GitHubActionsScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository

    var body: some View {
        List {
            Section {
                NavigationLink {
                    GitHubPagedList(title: "Workflows", fetch: { try await api.workflows(repo, page: $0) }) { workflow in
                        NavigationLink {
                            GitHubWorkflowScreen(api: api, repo: repo, workflow: workflow)
                        } label: {
                            WorkbenchScreenRow(title: api.display(workflow.name), detail: api.display(workflow.state),
                                               symbol: "point.3.filled.connected.trianglepath.dotted")
                        }
                    }
                } label: {
                    WorkbenchScreenRow(title: "Workflows", symbol: "point.3.filled.connected.trianglepath.dotted")
                }
                NavigationLink {
                    GitHubRunsScreen(api: api, repo: repo, workflow: nil)
                } label: { WorkbenchScreenRow(title: "Recent Runs", symbol: "clock.arrow.circlepath") }
            } footer: {
                Text("Actions builds the committed branch or tag on GitHub.")
            }.workbenchRow()
        }
        .workbenchList()
        .navigationTitle("Actions")
    }
}

private struct GitHubWorkflowScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository
    let workflow: GitHubWorkflow
    @StateObject private var operation = GitHubOperation()
    @State private var ref = ""
    @State private var inputs = ""
    @State private var proposed: GitHubDispatch?
    @State private var confirming = false

    var body: some View {
        Form {
            Section {
                Text(verbatim: api.display(workflow.path)).font(.callout.monospaced()).textSelection(.enabled)
                NavigationLink {
                    GitHubRunsScreen(api: api, repo: repo, workflow: workflow)
                } label: { WorkbenchScreenRow(title: "Workflow Runs", symbol: "clock.arrow.circlepath") }
            }.workbenchRow()
            if workflow.state == "active" && !repo.archived {
                Section {
                    TextField("Branch or tag", text: $ref)
                    TextField("Inputs JSON (optional)", text: $inputs, axis: .vertical).lineLimit(2...8)
                    Button("Review Dispatch") {
                        do {
                            proposed = try GitHubDispatch(ref: ref, json: inputs)
                            confirming = true
                        } catch { operation.message = error.localizedDescription }
                    }.disabled(ref.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Manual dispatch")
                } footer: {
                    Text("Requires workflow_dispatch on the repository’s default branch. Use the workflow’s input names and defaults. The selected ref determines the committed source.")
                }
                .workbenchRow()
            }
        }
        .workbenchList()
        .navigationTitle(api.display(workflow.name))
        .modifier(GitHubActivity(operation: operation))
        .onAppear { if ref.isEmpty { ref = api.display(repo.defaultBranch) } }
        .confirmationDialog("Dispatch Workflow?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Dispatch") {
                guard let dispatch = proposed else { return }
                proposed = nil
                operation.run(write: true) {
                    try await api.dispatch(repo, workflow: workflow, dispatch: dispatch)
                    inputs = ""
                    operation.message = "GitHub accepted the request. Open Workflow Runs and refresh for its status."
                }
            }
            Button("Cancel", role: .cancel) { proposed = nil }
        } message: {
            if let dispatch = proposed {
                Text("\(api.display(workflow.name)) on \(api.display(repo.fullName)) at \(api.display(dispatch.ref)) with \(dispatch.inputs.count) inputs.")
            }
        }
    }
}

private struct GitHubRunsScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository
    let workflow: GitHubWorkflow?

    var body: some View {
        GitHubPagedList(title: "Runs", fetch: { try await api.runs(repo, workflow: workflow, page: $0) }) { run in
            NavigationLink {
                GitHubRunScreen(api: api, repo: repo, initial: run)
            } label: {
                WorkbenchScreenRow(
                    title: api.display("#\(run.runNumber) \(run.displayTitle)"),
                    detail: api.display("\(run.headBranch ?? String(run.headSha.prefix(12))) · \(run.conclusion ?? run.status)"),
                    symbol: run.status == "completed"
                        ? (run.conclusion == "success" ? "checkmark.circle" : "exclamationmark.circle")
                        : "clock"
                )
            }
        }
    }
}

private struct GitHubRunScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository
    let initial: GitHubRun
    @StateObject private var operation = GitHubOperation()
    @State private var refreshed: GitHubRun?
    @State private var action: GitHubAPI.RunAction?
    @State private var confirm = false

    private var run: GitHubRun { refreshed ?? initial }

    var body: some View {
        Form {
            Section {
                Text(verbatim: api.display(run.displayTitle)).font(.headline)
                LabeledContent("Status", value: api.display(run.status))
                if let conclusion = run.conclusion { LabeledContent("Conclusion", value: api.display(conclusion)) }
                LabeledContent("Attempt", value: String(run.runAttempt))
                LabeledContent("Source", value: api.display(run.headBranch ?? String(run.headSha.prefix(12))))
                LabeledContent("Commit", value: api.display(String(run.headSha.prefix(12))))
                LabeledContent("Event", value: api.display(run.event))
                LabeledContent("Created", value: api.display(run.createdAt))
            }.workbenchRow()
            Section {
                NavigationLink {
                    GitHubJobsScreen(api: api, repo: repo, run: run)
                } label: { WorkbenchScreenRow(title: "Jobs and Logs", symbol: "text.alignleft") }
                NavigationLink {
                    GitHubArtifactsScreen(api: api, repo: repo, run: run)
                } label: { WorkbenchScreenRow(title: "Artifacts", symbol: "archivebox") }
                if let url = GitHubAPI.url(host: "github.com", path: Array(repo.path.dropFirst()) + ["actions", "runs", String(run.id)]) {
                    Link("Open Run on GitHub", destination: url)
                }
            }.workbenchRow()
            if !repo.archived {
                Section("Manage run") {
                    if run.status != "completed" {
                        actionButton(.cancel)
                    } else {
                        actionButton(.rerun)
                        if ["failure", "timed_out", "cancelled"].contains(run.conclusion ?? "") { actionButton(.rerunFailed) }
                    }
                }.workbenchRow()
            }
        }
        .workbenchList()
        .navigationTitle("Run #\(run.runNumber)")
        .toolbar { Button("Refresh") { load() }.disabled(operation.busy) }
        .modifier(GitHubActivity(operation: operation))
        .task { if refreshed == nil { load() } }
        .confirmationDialog(action?.title ?? "Manage run", isPresented: $confirm, titleVisibility: .visible) {
            if let action {
                Button(action.title, role: action == .cancel ? .destructive : nil) {
                    operation.run(write: true) {
                        try await api.manageRun(repo, run: run, action: action)
                        operation.message = "GitHub accepted the request. Refresh to check the new status."
                    }
                }
            }
            Button("Keep current run", role: .cancel) {}
        } message: {
            Text("Run #\(run.runNumber) in \(api.display(repo.fullName))")
        }
    }

    private func load() {
        operation.run { refreshed = try await api.run(repo, id: initial.id) }
    }

    private func actionButton(_ mode: GitHubAPI.RunAction) -> some View {
        Button(mode.title, role: mode == .cancel ? .destructive : nil) {
            action = mode
            confirm = true
        }
    }
}

private struct GitHubJobsScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository
    let run: GitHubRun

    var body: some View {
        GitHubPagedList(title: "Jobs · Attempt \(run.runAttempt)", fetch: { try await api.jobs(repo, run: run, page: $0) }) { job in
            NavigationLink {
                GitHubJobScreen(api: api, repo: repo, job: job)
            } label: {
                WorkbenchScreenRow(title: api.display(job.name), detail: api.display(job.conclusion ?? job.status),
                                   symbol: "text.alignleft")
            }
        }
    }
}

private struct GitHubJobScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository
    let job: GitHubJob
    @StateObject private var operation = GitHubOperation()
    @State private var log: String?
    @State private var showingLog = false

    var body: some View {
        List {
            Section {
                LabeledContent("Status", value: api.display(job.conclusion ?? job.status))
                if job.status == "completed" {
                    Button("Download Job Log") {
                        operation.run {
                            log = try await api.jobLog(repo, job: job)
                            try Task.checkCancellation()
                            showingLog = true
                        }
                    }
                } else {
                    Text("Logs are available after the job completes. Refresh Jobs for the latest status.")
                        .foregroundStyle(.secondary)
                }
            }.workbenchRow()
            if let steps = job.steps, !steps.isEmpty {
                Section("Steps") {
                    ForEach(steps) { step in
                        LabeledContent(api.display(step.name), value: api.display(step.conclusion ?? step.status))
                    }
                }.workbenchRow()
            }
        }
        .workbenchList()
        .navigationTitle(api.display(job.name))
        .modifier(GitHubActivity(operation: operation))
        .sheet(isPresented: $showingLog, onDismiss: { log = nil }) {
            NavigationStack {
                WorkbenchLogOutput(text: log?.isEmpty == false ? (log ?? "") : "The job log is empty.")
                    .workbenchList()
                    .navigationTitle("Job Log")
                    .toolbar { Button("Done") { showingLog = false } }
            }
        }
    }
}

private struct GitHubArtifactsScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository
    let run: GitHubRun

    var body: some View {
        GitHubPagedList(title: "Artifacts", fetch: { try await api.artifacts(repo, run: run, page: $0) }) { artifact in
            NavigationLink {
                GitHubArtifactScreen(api: api, repo: repo, artifact: artifact)
            } label: {
                WorkbenchScreenRow(title: api.display(artifact.name),
                                   detail: artifact.expired ? "Expired" : ByteCountFormatter.string(
                                       fromByteCount: Int64(artifact.sizeInBytes), countStyle: .file),
                                   symbol: "doc.zipper")
            }
        }
    }
}

private struct GitHubArtifactScreen: View {
    let api: GitHubAPI
    let repo: GitHubRepository
    let artifact: GitHubArtifact
    @StateObject private var operation = GitHubOperation()
    @State private var file: ExportFile?
    @State private var exporting = false

    var body: some View {
        Form {
            Section {
                if artifact.expired {
                    Text("This artifact has expired.")
                } else if artifact.sizeInBytes > GitHubArtifact.limit {
                    Text("This artifact exceeds the 64 MiB export limit. Download it from GitHub.")
                } else {
                    if let expiry = artifact.expiresAt { LabeledContent("Expires", value: api.display(expiry)) }
                    Button("Download ZIP and Save to Files") {
                        operation.run {
                            let bytes = try await api.artifactZIP(repo, artifact: artifact)
                            try Task.checkCancellation()
                            file = ExportFile(bytes)
                            exporting = true
                        }
                    }
                }
            }.workbenchRow()
        }
        .workbenchList()
        .navigationTitle(api.display(artifact.name))
        .modifier(GitHubActivity(operation: operation))
        .fileExporter(isPresented: $exporting, document: file, contentType: .zip,
                      defaultFilename: api.display(artifact.filename), onCompletion: { result in
            file = nil
            switch result {
            case .success: operation.message = "Saved ZIP to Files."
            case .failure: operation.message = "Could not save the ZIP to Files."
            }
        })
    }
}

private struct ExportFile: FileDocument {
    static let readableContentTypes = [UTType.data, .zip]
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let content = configuration.file.regularFileContents else { throw CocoaError(.fileReadUnknown) }
        data = content
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
