import SwiftUI

struct Preferences: View {
    @AppStorage("appearance") var appearance = "System"
    @AppStorage("fontSize") var size = 15.0
    @AppStorage("editorTheme") var editorTheme = "System"
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Picker("Appearance", selection: $appearance) {
                    ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
                }
                Picker("Editor theme", selection: $editorTheme) {
                    ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
                }
                Stepper("Editor font · \(Int(size)) pt", value: $size, in: 11...28)
                Section("Local storage") {
                    Text("Projects live in On My iPad or On My iPhone, inside kipd0 → Projects. Editing works offline. The app collects no analytics.")
                }
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
