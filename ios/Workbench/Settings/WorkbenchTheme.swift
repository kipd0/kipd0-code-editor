import Foundation

enum WorkbenchTheme: String, CaseIterable, Identifiable {
    case graphite = "Graphite"
    case midnight = "Midnight OLED"
    case xcode = "Xcode Light"
    case nord = "Nord"
    case system = "System"

    static let appearanceKey = "workbenchAppearance"
    static let editorKey = "workbenchEditorTheme"
    static let inherited = ""
    static let matchAppearance = "Match Appearance"

    var id: String { rawValue }

    static func appearance(_ stored: String, legacy: String?) -> Self {
        if let selected = Self(rawValue: stored) { return selected }
        switch legacy {
        case "Light": return .xcode
        case "System": return .system
        default: return .graphite
        }
    }

    static func editorOverride(_ stored: String, legacy: String?) -> Self? {
        if stored == matchAppearance { return nil }
        if let selected = Self(rawValue: stored) { return selected }
        switch legacy {
        case "Light": return .xcode
        case "Dark": return .graphite
        default: return nil
        }
    }

    func colors(systemIsDark: Bool, increasedContrast: Bool = false) -> WorkbenchColors {
        var colors: WorkbenchColors
        switch self {
        case .graphite: colors = .graphite
        case .midnight: colors = .midnight
        case .xcode: colors = .xcode
        case .nord: colors = .nord
        case .system: colors = systemIsDark ? .systemDark : .systemLight
        }
        if increasedContrast {
            colors.primary = colors.dark ? "#FFFFFF" : "#000000"
            colors.secondary = colors.dark ? "#D7DDE8" : "#343B47"
            colors.gutter = colors.secondary
            colors.separator = colors.dark ? "#697789" : "#788493"
        }
        return colors
    }
}

struct WorkbenchColors: Equatable {
    let dark: Bool
    let editor: String
    let toolbar: String
    let activity: String
    let explorer: String
    let terminal: String
    var separator: String
    let status: String
    var primary: String
    var secondary: String
    let accent: String
    let selection: String
    let success: String
    let warning: String
    let error: String
    let run: String
    let onRun: String
    var gutter: String
    let comment: String
    let string: String
    let keyword: String
    let literal: String

    static let graphite = Self(
        dark: true, editor: "#15171C", toolbar: "#20232B", activity: "#1B1E25",
        explorer: "#1C1F26", terminal: "#111319", separator: "#333740", status: "#252F41",
        primary: "#E0E5F0", secondary: "#A4ADBF", accent: "#6BA1FF", selection: "#2C3B54",
        success: "#55CC92", warning: "#E5B673", error: "#FFA0A8", run: "#2965C5", onRun: "#FFFFFF",
        gutter: "#858FA4", comment: "#819A86", string: "#A4D49B", keyword: "#C49AFA", literal: "#82C9E9"
    )
    static let midnight = Self(
        dark: true, editor: "#000000", toolbar: "#111216", activity: "#090A0D",
        explorer: "#0C0D11", terminal: "#030304", separator: "#32343B", status: "#131A27",
        primary: "#F1F2F6", secondary: "#B3B9C8", accent: "#81ADFF", selection: "#22395C",
        success: "#6CDD9D", warning: "#F5CB80", error: "#FFA1A8", run: "#2864C5", onRun: "#FFFFFF",
        gutter: "#838C9D", comment: "#89A694", string: "#BAE494", keyword: "#C8AEFF", literal: "#8BD9F4"
    )
    static let xcode = Self(
        dark: false, editor: "#FFFFFF", toolbar: "#E8ECF2", activity: "#E0E6EF",
        explorer: "#F0F2F7", terminal: "#F5F7FB", separator: "#C3CBD8", status: "#DCE6F3",
        primary: "#202632", secondary: "#4C5870", accent: "#164EA5", selection: "#CCDCF7",
        success: "#176641", warning: "#77530D", error: "#9F2736", run: "#2259B2", onRun: "#FFFFFF",
        gutter: "#67738A", comment: "#566748", string: "#A1302E", keyword: "#8C2171", literal: "#184F91"
    )
    static let nord = Self(
        dark: true, editor: "#2E3440", toolbar: "#3B4252", activity: "#303745",
        explorer: "#353D4C", terminal: "#292E39", separator: "#4C566A", status: "#3F4B60",
        primary: "#ECEFF4", secondary: "#C8D1DF", accent: "#9DD8E4", selection: "#425972",
        success: "#B2D39A", warning: "#EBCB8B", error: "#FDB5BE", run: "#88C0D0", onRun: "#233140",
        gutter: "#9BAAC0", comment: "#A4B3C8", string: "#A3BE8C", keyword: "#D4B7D3", literal: "#8FBCBB"
    )
    static let systemLight = Self(
        dark: false, editor: "#FFFFFF", toolbar: "#F2F2F7", activity: "#E5E5EA",
        explorer: "#F2F2F7", terminal: "#F7F7F9", separator: "#C6C6C8", status: "#E5E5EA",
        primary: "#1C1C1E", secondary: "#494950", accent: "#0056B3", selection: "#D5E7FD",
        success: "#146034", warning: "#744700", error: "#AB2035", run: "#005CBD", onRun: "#FFFFFF",
        gutter: "#62626F", comment: "#52645C", string: "#9B3434", keyword: "#743796", literal: "#1A6081"
    )
    static let systemDark = Self(
        dark: true, editor: "#161618", toolbar: "#2C2C2E", activity: "#202022",
        explorer: "#232326", terminal: "#101012", separator: "#444447", status: "#2C2C2E",
        primary: "#F2F2F7", secondary: "#BBBBC3", accent: "#79B6FF", selection: "#284565",
        success: "#6CDE9D", warning: "#FFD090", error: "#FFA6AC", run: "#2864C5", onRun: "#FFFFFF",
        gutter: "#9898A6", comment: "#8FA995", string: "#ACD69A", keyword: "#D5AAFF", literal: "#80D0EB"
    )
}

enum PanePlacement: String {
    case right, bottom
}

enum WorkbenchLayout {
    static let navigatorWidthKey = "explorerWidth"
    static let dockRatioKey = "workbench.dockRatio"
    static let dockPlacementKey = "workbench.dockPlacement"
    static let sideDockRatioKey = "workbench.sideDockRatio"
    static let splitPlacementKey = "workbench.splitPlacement"
    static let sideSplitRatioKey = "workbench.sideSplitRatio"
    static let bottomSplitRatioKey = "workbench.bottomSplitRatio"
    static let resizeHandle: CGFloat = 24
    static let sideDockMinimum: CGFloat = 300
    static let splitPaneWidth: CGFloat = 270
    static let splitPaneHeight: CGFloat = 128
    static let defaultSideDockRatio: CGFloat = 0.36
    static let defaultSplitRatio: CGFloat = 0.5
    static let navigatorMinimum: CGFloat = 160
    static let navigatorMaximum: CGFloat = 340
    static let defaultNavigatorWidth: CGFloat = 208
    static let editorMinimum: CGFloat = 360
    static let railWidth: CGFloat = 48
    static let dockMinimum: CGFloat = 150
    static let defaultDockRatio: CGFloat = 0.30

    static func navigatorWidth(_ preferred: CGFloat, availableWidth: CGFloat) -> CGFloat {
        let maximum = min(navigatorMaximum, availableWidth - railWidth - editorMinimum)
        guard maximum >= navigatorMinimum else { return 0 }
        let preferred = preferred.isFinite ? preferred : defaultNavigatorWidth
        return min(maximum, max(navigatorMinimum, preferred))
    }

    static func dockHeight(_ ratio: CGFloat, availableHeight: CGFloat) -> CGFloat {
        guard availableHeight > 0 else { return 0 }
        let maximum = min(availableHeight * 0.65, max(0, availableHeight - 160))
        let minimum = min(dockMinimum, maximum)
        let ratio = ratio.isFinite ? ratio : defaultDockRatio
        return max(minimum, min(availableHeight * ratio, maximum))
    }

    static func sideDockWidth(_ ratio: CGFloat, availableWidth: CGFloat) -> CGFloat {
        let maximum = min(availableWidth * 0.55, availableWidth - editorMinimum)
        guard maximum >= sideDockMinimum else { return 0 }
        let ratio = ratio.isFinite ? ratio : defaultSideDockRatio
        return min(maximum, max(sideDockMinimum, availableWidth * ratio))
    }

    static func splitPlacement(_ preferred: PanePlacement, width: CGFloat, height: CGFloat) -> PanePlacement? {
        let side = width >= 2 * splitPaneWidth + resizeHandle && height >= splitPaneHeight
        let bottom = height >= 2 * splitPaneHeight + resizeHandle && width >= editorMinimum
        switch preferred {
        case .right: return side ? .right : bottom ? .bottom : nil
        case .bottom: return bottom ? .bottom : side ? .right : nil
        }
    }

    static func splitExtent(_ ratio: CGFloat, available: CGFloat, placement: PanePlacement) -> CGFloat {
        let minimum = placement == .right ? splitPaneWidth : splitPaneHeight
        guard available >= 2 * minimum else { return 0 }
        let ratio = ratio.isFinite ? ratio : defaultSplitRatio
        return min(available - minimum, max(minimum, available * ratio))
    }

}

#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit

struct WorkbenchPalette: Equatable {
    let colors: WorkbenchColors

    var editor: Color { color(\.editor) }
    var toolbar: Color { color(\.toolbar) }
    var activity: Color { color(\.activity) }
    var explorer: Color { color(\.explorer) }
    var terminal: Color { color(\.terminal) }
    var separator: Color { color(\.separator) }
    var status: Color { color(\.status) }
    var primary: Color { color(\.primary) }
    var secondary: Color { color(\.secondary) }
    var accent: Color { color(\.accent) }
    var selection: Color { color(\.selection) }
    var success: Color { color(\.success) }
    var warning: Color { color(\.warning) }
    var error: Color { color(\.error) }
    var run: Color { color(\.run) }
    var onRun: Color { color(\.onRun) }

    func uiColor(_ key: KeyPath<WorkbenchColors, String>) -> UIColor {
        let hex = UInt32(colors[keyPath: key].dropFirst(), radix: 16) ?? 0
        return UIColor(
            red: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255,
            alpha: 1
        )
    }

    private func color(_ key: KeyPath<WorkbenchColors, String>) -> Color {
        Color(uiColor: uiColor(key))
    }
}

extension WorkbenchTheme {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .xcode: return .light
        default: return .dark
        }
    }
}

private struct WorkbenchPaletteKey: EnvironmentKey {
    static let defaultValue = WorkbenchPalette(colors: .graphite)
}

private struct WorkbenchEditorPaletteKey: EnvironmentKey {
    static let defaultValue = WorkbenchPalette(colors: .graphite)
}

extension EnvironmentValues {
    var workbenchPalette: WorkbenchPalette {
        get { self[WorkbenchPaletteKey.self] }
        set { self[WorkbenchPaletteKey.self] = newValue }
    }
    var workbenchEditorPalette: WorkbenchPalette {
        get { self[WorkbenchEditorPaletteKey.self] }
        set { self[WorkbenchEditorPaletteKey.self] = newValue }
    }
}
#endif
