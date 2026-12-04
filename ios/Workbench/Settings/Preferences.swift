import SwiftUI

struct Preferences: View {
    @ObservedObject var workspace: Workspace
    @AppStorage("codingSymbols") var symbols = "{ ( [ : ="
    @AppStorage(WorkbenchTheme.appearanceKey) private var appearance = WorkbenchTheme.inherited
    @AppStorage("fontSize") var size = 15.0
    @AppStorage(WorkbenchTheme.editorKey) private var editorTheme = WorkbenchTheme.inherited
    @Environment(\.dismiss) var dismiss
    @Environment(\.workbenchPalette) private var palette

    init(workspace: Workspace) {
        self.workspace = workspace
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
                Toggle("Autosave", isOn: $workspace.autosaveEnabled)
                    .accessibilityIdentifier("settings.autosave")
                Stepper("Autosave delay · \(workspace.autosaveDelay) s", value: $workspace.autosaveDelay, in: 1...30)
                    .disabled(!workspace.autosaveEnabled)
                Picker("Appearance", selection: appearanceSelection) {
                    ForEach(WorkbenchTheme.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                Picker("Editor theme", selection: editorSelection) {
                    Text(WorkbenchTheme.matchAppearance).tag(WorkbenchTheme.matchAppearance)
                    ForEach(WorkbenchTheme.allCases.filter { $0 != .system }) { Text($0.rawValue).tag($0.rawValue) }
                }
                Stepper("Editor font · \(Int(size)) pt", value: $size, in: 11...28)
                Section("Coding keyboard") {
                    TextField("Space-separated keys (up to six)", text: $symbols).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section("Local storage") {
                    Text("Projects live in On My iPad or On My iPhone, inside kipd0 → Projects. Editing works offline. The app collects no analytics.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.explorer)
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
