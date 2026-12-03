import SwiftUI

struct Preferences: View {
    @ObservedObject var workspace: Workspace
    @AppStorage("codingSymbols") var symbols = "{ ( [ : ="
    @AppStorage("appearance") var appearance = "System"
    @AppStorage("fontSize") var size = 15.0
    @AppStorage("editorTheme") var editorTheme = "System"
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            Form {
                LabeledContent("Autosave") {
                    Toggle("Autosave", isOn: $workspace.autosaveEnabled)
                        .labelsHidden()
                        .accessibilityIdentifier("settings.autosave")
                }
                Stepper("Autosave delay · \(workspace.autosaveDelay) s", value: $workspace.autosaveDelay, in: 1...30)
                    .disabled(!workspace.autosaveEnabled)
                Picker("Appearance", selection: $appearance) {
                    ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
                }
                Picker("Editor theme", selection: $editorTheme) {
                    ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
                }
                Stepper("Editor font · \(Int(size)) pt", value: $size, in: 11...28)
                Section("Coding keyboard") {
                    TextField("Space-separated keys (up to six)", text: $symbols).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section("Local storage") {
                    Text("Projects live in On My iPad or On My iPhone, inside kipd0 → Projects. Editing works offline. The app collects no analytics.")
                }
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
