import SwiftUI

@main
struct WorkbenchApp: App {
    @AppStorage(WorkbenchTheme.appearanceKey) private var appearance = WorkbenchTheme.inherited

    var body: some Scene {
        WindowGroup {
            let theme = WorkbenchTheme.appearance(appearance, legacy: UserDefaults.standard.string(forKey: "appearance"))
            ThemedWorkbench(theme: theme)
                .preferredColorScheme(theme.colorScheme)
        }
    }
}

private struct ThemedWorkbench: View {
    let theme: WorkbenchTheme
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(WorkbenchTheme.editorKey) private var editorTheme = WorkbenchTheme.inherited

    var body: some View {
        let editor = WorkbenchTheme.editorOverride(editorTheme, legacy: UserDefaults.standard.string(forKey: "editorTheme"))
        let palette = WorkbenchPalette(colors: theme.colors(systemIsDark: systemScheme == .dark, increasedContrast: contrast == .increased))
        let editorPalette = editor.map {
            WorkbenchPalette(colors: $0.colors(systemIsDark: systemScheme == .dark, increasedContrast: contrast == .increased))
        } ?? palette

        WorkbenchView()
            .background(palette.editor.ignoresSafeArea())
            .tint(palette.accent)
            .environment(\.workbenchPalette, palette)
            .environment(\.workbenchEditorPalette, editorPalette)
    }
}
