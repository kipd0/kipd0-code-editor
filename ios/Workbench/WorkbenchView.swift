import SwiftUI

private enum Naming {
    case create([String], Bool), rename([String])
    var title: String {
        switch self {
        case let .create(parent, folder): return parent.isEmpty ? "New Project" : folder ? "New Folder" : "New File"
        case .rename: return "Rename"
        }
    }
}

struct WorkbenchView: View {
    @StateObject private var model = Workspace()
    @Environment(\.horizontalSizeClass) private var width
    @AppStorage("fontSize") private var size = 15.0
    @State private var settings = false
    @State private var sidebar = true
    @State private var compactExplorer = true
    @State private var naming: Naming?
    @State private var name = ""
    @State private var selection: Entry?
    @State private var deletion: Entry?
    @State private var discarding = false
    @State private var closing = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if model.project != nil {
                    Button {
                        if width == .compact { compactExplorer.toggle() } else { sidebar.toggle() }
                    } label: { Image(systemName: "sidebar.left") }.accessibilityLabel("Toggle explorer")
                }
                Image(systemName: "chevron.left.forwardslash.chevron.right").foregroundStyle(.tint)
                Text(model.project ?? "kipd0").bold().lineLimit(1)
                Spacer()
                if model.busy { ProgressView() }
                if model.project != nil {
                    Button("Projects") { model.run { try await model.save(); try await model.close(); selection = nil } }
                }
                Button { settings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
            }.padding().background(.bar)
            Divider()
            if let project = model.project {
                HStack(spacing: 0) {
                    if width == .compact {
                        if compactExplorer { explorer(project) } else { editor }
                    } else {
                        if sidebar { explorer(project).frame(width: 260); Divider() }
                        editor
                    }
                }
            } else { library }
        }
        .disabled(model.busy)
        .task { model.run { try await model.start() } }
        .sheet(isPresented: $settings) { Preferences() }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { action in
            TextField("Name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Apply") {
                let value = name
                model.run {
                    try await model.save()
                    switch action {
                    case let .create(parent, folder):
                        try await model.create(parent: parent, name: value, folder: folder)
                        compactExplorer = folder
                    case let .rename(path): try await model.change(path, newName: value); selection = nil
                    }
                }
            }
        }
        .alert("Delete permanently?", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), presenting: deletion) { entry in
            Button("Delete", role: .destructive) { model.run { try await model.save(); try await model.change(entry.path, newName: nil); selection = nil } }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.folder ? "Delete \($0.name) and all its contents?" : "Delete \($0.name)?") }
        .alert("Reload from disk?", isPresented: $discarding) {
            Button("Reload", role: .destructive) { if let file = model.file { model.run { try await model.load(file) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Unsaved edits to this file will be discarded.") }
        .alert("Close without saving?", isPresented: $closing) {
            Button("Discard Edits", role: .destructive) { model.run { try await model.close(); selection = nil } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Unsaved text in this file will be lost. Copy any edits you want to keep first.") }
        .alert("Workspace error", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
    }

    private func prompt(_ action: Naming) {
        if case let .rename(path) = action { name = path.last ?? "" } else { name = "" }
        naming = action
    }

    private var library: some View {
        List {
            Section {
                Button { prompt(.create([], true)) } label: { Label("New Project", systemImage: "folder.badge.plus") }
            } header: { Text("Workspace").font(.largeTitle.bold()).textCase(nil).foregroundStyle(.primary) }
            if !model.recent.isEmpty {
                Section("Recent projects") {
                    ForEach(model.recent, id: \.self) { project in projectButton(project) }
                }
            }
            Section("All projects") {
                if model.projects.isEmpty { Text("Create a project to start editing.").foregroundStyle(.secondary) }
                ForEach(model.projects) { entry in
                    HStack {
                        projectButton(entry.name)
                        Spacer()
                        Menu { management(entry) } label: { Image(systemName: "ellipsis").accessibilityLabel("Manage \(entry.name)") }
                    }.buttonStyle(.borderless)
                }
            }
        }.refreshable { model.run { try await model.refreshProjects() } }
    }

    private func projectButton(_ project: String) -> some View {
        Button { model.run { try await model.open(project); compactExplorer = true } }
        label: { Label(project, systemImage: "folder") }
    }

    private func management(_ entry: Entry) -> some View {
        Group {
            Button("Rename") { prompt(.rename(entry.path)) }
            Button("Delete", role: .destructive) { deletion = entry }
        }
    }

    private func visible(_ parent: [String]) -> [Entry] {
        (model.tree[parent] ?? []).flatMap { [$0] + ($0.folder ? visible($0.path) : []) }
    }

    private func explorer(_ project: String) -> some View {
        let selected = selection.flatMap { $0.path.first == project ? $0 : nil }
        let parent = selected.map { $0.folder ? $0.path : Array($0.path.dropLast()) } ?? [project]
        return VStack(spacing: 0) {
            HStack {
                Text("EXPLORER").font(.caption.weight(.semibold)).tracking(1)
                Spacer()
                Button { prompt(.create(parent, false)) } label: {
                    Image(systemName: "doc.badge.plus").frame(width: 44, height: 44)
                }.accessibilityLabel("New File").accessibilityIdentifier("explorer.newFile")
                Button { prompt(.create(parent, true)) } label: {
                    Image(systemName: "folder.badge.plus").frame(width: 44, height: 44)
                }.accessibilityLabel("New Folder")
            }.padding(.horizontal)
            HStack {
                Button { selection = nil } label: { Image(systemName: "house") }
                    .accessibilityLabel("Select project root")
                Text(selected?.name ?? project).font(.caption).lineLimit(1)
                Spacer()
                if let selected {
                    Button { prompt(.rename(selected.path)) } label: { Image(systemName: "pencil") }
                        .accessibilityLabel("Rename selected item")
                    Button(role: .destructive) { deletion = selected } label: { Image(systemName: "trash") }
                        .accessibilityLabel("Delete selected item")
                }
            }.padding(.horizontal).frame(minHeight: 40)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visible([project])) { entry in
                        Button {
                            model.run {
                                if entry.folder { try await model.expand(entry.path) }
                                else { try await model.save(); try await model.load(entry.path); compactExplorer = false }
                                selection = entry
                            }
                        } label: {
                            HStack {
                                Image(systemName: entry.folder ? (model.tree[entry.path] == nil ? "folder" : "folder.fill") : "doc.text")
                                    .foregroundStyle(.tint)
                                Text(entry.name).lineLimit(1)
                                Spacer()
                            }.padding(.leading, CGFloat(min(6, entry.path.count - 2)) * 10)
                                .padding(.horizontal).frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(entry.name)
                            .background(selected?.path == entry.path ? Color.accentColor.opacity(0.14) : Color.clear)
                    }
                }
            }
        }.background(Color(uiColor: .secondarySystemBackground))
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let file = model.file {
                HStack {
                    Text(file.dropFirst().joined(separator: " / ")).font(.subheadline.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Save") { model.run { try await model.save() } }.keyboardShortcut("s").disabled(!model.dirty)
                    Menu {
                        Button("Reload from Disk") { discarding = true }
                        if model.dirty { Button("Close Without Saving", role: .destructive) { closing = true } }
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("File options") }
                }.padding()
                Divider()
                SourceEditor(text: $model.text, size: size).id(file)
                Divider()
                HStack {
                    Text(model.dirty ? "Unsaved changes" : "Saved")
                    Spacer()
                    Text("UTF-8  ·  Plain text")
                }.font(.caption.monospaced()).padding(8).background(.bar)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Select a file").font(.title3.bold())
                    if let project = model.project { Button("New File") { prompt(.create([project], false)) } }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
