import SwiftUI

struct LocalConsole: View {
    let workspace: Workspace
    let project: String
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var output = ""
    @State private var history: [String] = []
    @State private var running = false
    static let commands = ["help", "pwd", "ls", "cat", "git status", "clear"]

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                ScrollView { Text(output).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading) }
                HStack {
                    TextField("Command (help for list)", text: $input)
                        .onSubmit(run).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Menu("Complete") {
                        ForEach(Self.commands.filter { $0.hasPrefix(input) }, id: \.self) { cmd in
                            Button(cmd) { input = cmd }
                        }
                    }
                    Menu("History") {
                        ForEach(history, id: \.self) { cmd in Button(cmd) { input = cmd } }
                    }.disabled(history.isEmpty)
                    Button("Run", action: run)
                }.disabled(running)
            }.padding().navigationTitle("Local · " + project)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func run() {
        let command = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !running, !command.isEmpty else { return }
        history = [command] + Array(history.filter { $0 != command }.prefix(29))
        input = ""
        if command == "clear" { output = ""; return }
        running = true
        Task {
            defer { running = false }
            let result: String
            do { result = try await workspace.localCommand(command, project: project) }
            catch { result = error.localizedDescription }
            output = String((output + "\n› " + command + "\n" + result).suffix(65536))
        }
    }
}
