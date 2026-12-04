import Foundation

@main
struct WorkbenchTests {
    static func main() {
        testAppearancePersistence()
        testPaletteContrast()
        testLayout()
        print("Workbench theme persistence, contrast and layout checks passed")
    }

    private static func testAppearancePersistence() {
        let name = "org.kipd0.theme-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        func appearance(from defaults: UserDefaults) -> WorkbenchTheme {
            WorkbenchTheme.appearance(defaults.string(forKey: WorkbenchTheme.appearanceKey) ?? WorkbenchTheme.inherited,
                                      legacy: defaults.string(forKey: "appearance"))
        }
        func editorOverride(from defaults: UserDefaults) -> WorkbenchTheme? {
            WorkbenchTheme.editorOverride(defaults.string(forKey: WorkbenchTheme.editorKey) ?? WorkbenchTheme.inherited,
                                          legacy: defaults.string(forKey: "editorTheme"))
        }

        precondition(appearance(from: defaults) == .graphite && editorOverride(from: defaults) == nil)
        let legacyThemes: [(String, WorkbenchTheme)] = [("System", .system), ("Light", .xcode), ("Dark", .graphite)]
        for (legacy, migrated) in legacyThemes {
            defaults.set(legacy, forKey: "appearance")
            precondition(appearance(from: defaults) == migrated)
        }
        defaults.set("Light", forKey: "appearance")
        defaults.set("Dark", forKey: "editorTheme")
        defaults.set(21.0, forKey: "fontSize")
        defaults.set("{ ;", forKey: "codingSymbols")
        precondition(editorOverride(from: defaults) == .graphite)
        defaults.set("Light", forKey: "editorTheme")
        precondition(editorOverride(from: defaults) == .xcode)
        defaults.set("System", forKey: "editorTheme")
        precondition(editorOverride(from: defaults) == nil)
        defaults.set("Light", forKey: "editorTheme")

        for theme in WorkbenchTheme.allCases {
            defaults.set(theme.rawValue, forKey: WorkbenchTheme.appearanceKey)
            defaults.set(theme.rawValue, forKey: WorkbenchTheme.editorKey)
            let reopened = UserDefaults(suiteName: name)!
            precondition(appearance(from: reopened) == theme && editorOverride(from: reopened) == theme)
        }
        defaults.set(WorkbenchTheme.matchAppearance, forKey: WorkbenchTheme.editorKey)
        precondition(editorOverride(from: UserDefaults(suiteName: name)!) == nil)
        defaults.set("unknown", forKey: WorkbenchTheme.appearanceKey)
        precondition(appearance(from: defaults) == .xcode)
        precondition(defaults.string(forKey: "appearance") == "Light" && defaults.string(forKey: "editorTheme") == "Light")
        precondition(defaults.double(forKey: "fontSize") == 21.0 && defaults.string(forKey: "codingSymbols") == "{ ;")
    }

    private static func testPaletteContrast() {
        precondition(WorkbenchTheme.graphite.colors(systemIsDark: false).editor == "#15171C")
        precondition(WorkbenchTheme.midnight.colors(systemIsDark: false).editor == "#000000")
        precondition(WorkbenchTheme.system.colors(systemIsDark: false) != WorkbenchTheme.system.colors(systemIsDark: true))
        for theme in WorkbenchTheme.allCases {
            for dark in [false, true] {
                let normal = theme.colors(systemIsDark: dark)
                let increased = theme.colors(systemIsDark: dark, increasedContrast: true)
                for palette in [normal, increased] {
                    for surface in [palette.editor, palette.toolbar, palette.activity, palette.explorer, palette.terminal, palette.status, palette.selection] {
                        precondition(contrast(palette.primary, surface) >= 4.5, "Unreadable foreground for \(theme) on \(surface)")
                        precondition(contrast(palette.secondary, surface) >= 4.5, "Unreadable secondary label for \(theme) on \(surface)")
                    }
                    for foreground in [palette.gutter, palette.comment, palette.string, palette.keyword, palette.literal] {
                        precondition(contrast(foreground, palette.editor) >= 4.5, "Unreadable code color \(foreground) for \(theme)")
                    }
                    precondition(contrast(palette.onRun, palette.run) >= 4.5, "Unreadable Run button for \(theme)")
                }
                precondition(contrast(increased.separator, normal.editor) > contrast(normal.separator, normal.editor))
            }
        }
    }

    private static func contrast(_ lhs: String, _ rhs: String) -> Double {
        func luminance(_ hex: String) -> Double {
            let rgb = UInt32(hex.dropFirst(), radix: 16)!
            func linear(_ shift: UInt32) -> Double {
                let channel = Double((rgb >> shift) & 255) / 255
                return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
        }
        let a = luminance(lhs)
        let b = luminance(rhs)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private static func testLayout() {
        let name = "org.kipd0.layout-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(300.0, forKey: WorkbenchLayout.navigatorWidthKey)
        defaults.set(0.42, forKey: WorkbenchLayout.dockRatioKey)
        let reopened = UserDefaults(suiteName: name)!
        let width = CGFloat(reopened.double(forKey: WorkbenchLayout.navigatorWidthKey))
        let ratio = CGFloat(reopened.double(forKey: WorkbenchLayout.dockRatioKey))

        precondition(WorkbenchLayout.navigatorWidth(width, availableWidth: 1_000) == 300)
        precondition(WorkbenchLayout.navigatorWidth(width, availableWidth: 700) == 292)
        precondition(WorkbenchLayout.navigatorWidth(width, availableWidth: 390) == 0)
        precondition(WorkbenchLayout.navigatorWidth(20, availableWidth: 900) == WorkbenchLayout.navigatorMinimum)
        precondition(WorkbenchLayout.navigatorWidth(999, availableWidth: 900) == WorkbenchLayout.navigatorMaximum)
        precondition(WorkbenchLayout.navigatorWidth(.nan, availableWidth: 900) == WorkbenchLayout.defaultNavigatorWidth)
        precondition(WorkbenchLayout.dockHeight(ratio, availableHeight: 500) == 210)
        precondition(WorkbenchLayout.dockHeight(1, availableHeight: 220) == 60)
        precondition(WorkbenchLayout.dockHeight(0, availableHeight: 600) == WorkbenchLayout.dockMinimum)
        precondition(WorkbenchLayout.dockHeight(.infinity, availableHeight: 600) == 180)
        precondition(WorkbenchLayout.dockHeight(ratio, availableHeight: 100) == 0)

        defaults.set(PanePlacement.right.rawValue, forKey: WorkbenchLayout.dockPlacementKey)
        defaults.set(PanePlacement.bottom.rawValue, forKey: WorkbenchLayout.splitPlacementKey)
        defaults.set(0.39, forKey: WorkbenchLayout.sideDockRatioKey)
        defaults.set(0.57, forKey: WorkbenchLayout.bottomSplitRatioKey)
        defaults.set(0.45, forKey: WorkbenchLayout.sideSplitRatioKey)
        precondition(reopened.string(forKey: WorkbenchLayout.dockPlacementKey) == PanePlacement.right.rawValue)
        precondition(reopened.string(forKey: WorkbenchLayout.splitPlacementKey) == PanePlacement.bottom.rawValue)
        precondition(reopened.double(forKey: WorkbenchLayout.dockRatioKey) == 0.42)
        precondition(reopened.double(forKey: WorkbenchLayout.bottomSplitRatioKey) == 0.57)
        precondition(reopened.double(forKey: WorkbenchLayout.sideSplitRatioKey) == 0.45)
        let sideWidth = WorkbenchLayout.sideDockWidth(reopened.double(forKey: WorkbenchLayout.sideDockRatioKey),
                                                      availableWidth: 1_000)
        precondition(sideWidth == 390)
        precondition(WorkbenchLayout.sideDockWidth(0.9, availableWidth: 680) == 320)
        precondition(WorkbenchLayout.sideDockWidth(0.5, availableWidth: 650) == 0)
        precondition(WorkbenchLayout.sideDockWidth(.nan, availableWidth: 1_000) == 360)
        precondition(WorkbenchLayout.splitPlacement(.bottom, width: 1_000 - sideWidth, height: 500) == .bottom)
        precondition(WorkbenchLayout.splitPlacement(.bottom, width: 600, height: 230) == .right)
        precondition(WorkbenchLayout.splitPlacement(.right, width: 400, height: 330) == .bottom)
        precondition(WorkbenchLayout.splitPlacement(.right, width: 390, height: 200) == nil)
        precondition(WorkbenchLayout.splitExtent(0.9, available: 370, placement: .bottom) == 242)
        precondition(WorkbenchLayout.splitExtent(0.1, available: 660, placement: .right) == 270)
        precondition(WorkbenchLayout.splitExtent(0.5, available: 500, placement: .right) == 0)
    }
}
