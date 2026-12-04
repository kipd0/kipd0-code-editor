import SwiftUI

struct Preferences: View {
    @ObservedObject var workspace: Workspace
    private let openConnections: (() -> Void)?
    @AppStorage("codingSymbols") var symbols = "{ ( [ : ="
    @AppStorage(WorkbenchTheme.appearanceKey) private var appearance = WorkbenchTheme.inherited
    @AppStorage("fontSize") var size = 15.0
    @AppStorage(WorkbenchTheme.editorKey) private var editorTheme = WorkbenchTheme.inherited
    @Environment(\.dismiss) var dismiss
    @Environment(\.workbenchPalette) private var palette

    init(workspace: Workspace, openConnections: (() -> Void)? = nil) {
        self.workspace = workspace
        self.openConnections = openConnections
    }

    private var appearanceSelection: Binding<String> {
        Binding(get: {
            WorkbenchTheme.appearance(appearance, legacy: UserDefaults.standard.string(forKey: "appearance")).rawValue
        }, set: { appearance = $0 })
    }

    private var editorSelection: Binding<String> {
        Binding(get: {
            WorkbenchTheme.editorOverride(editorTheme, legacy: UserDefaults.standard.string(forKey: "editorTheme"))?.rawValue
                ?? WorkbenchTheme.matchAppearance
        }, set: { editorTheme = $0 })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Appearance", selection: appearanceSelection) {
                        ForEach(WorkbenchTheme.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Picker("Editor theme", selection: editorSelection) {
                        Text(WorkbenchTheme.matchAppearance).tag(WorkbenchTheme.matchAppearance)
                        ForEach(WorkbenchTheme.allCases.filter { $0 != .system }) { Text($0.rawValue).tag($0.rawValue) }
                    }
                } header: {
                    settingsHeading("Appearance")
                }
                .workbenchRow()

                Section {
                    Toggle("Autosave", isOn: $workspace.autosaveEnabled)
                        .accessibilityIdentifier("settings.autosave")
                    Stepper("Autosave delay · \(workspace.autosaveDelay) s", value: $workspace.autosaveDelay, in: 1...30)
                        .disabled(!workspace.autosaveEnabled)
                } header: {
                    settingsHeading("Workspace")
                } footer: {
                    Text("Local projects are available in Files under On My iPad or On My iPhone → kipd0 → Projects.")
                        .foregroundStyle(palette.secondary)
                }
                .workbenchRow()

                Section {
                    Stepper("Editor font · \(Int(size)) pt", value: $size, in: 11...28)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Coding keyboard keys")
                            .font(.subheadline)
                            .accessibilityHidden(true)
                        TextField("Space-separated keys (up to six)", text: $symbols)
                            .font(.body.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityLabel("Coding keyboard keys")
                    }
                    .padding(.vertical, 4)
                } header: {
                    settingsHeading("Editor")
                }
                .workbenchRow()

                Section {
                    if workspace.project != nil, let openConnections {
                        Button {
                            openConnections()
                            dismiss()
                        } label: {
                            WorkbenchScreenRow(title: "Servers and build profiles", symbol: "server.rack")
                        }
                    } else {
                        Text("Open a project to manage its servers and build profiles.")
                            .foregroundStyle(palette.secondary)
                    }
                } header: {
                    settingsHeading("Connections & Build")
                }
                .workbenchRow()

                Section {
                    Text("Editing works offline. Saved connection credentials are stored in this device’s Keychain. kipd0 collects no analytics.")
                        .foregroundStyle(palette.secondary)
                } header: {
                    settingsHeading("Privacy & Security")
                }
                .workbenchRow()
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .workbenchList()
        }
    }

    private func settingsHeading(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.secondary)
            .tracking(1)
    }
}
