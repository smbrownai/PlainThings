#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import PlainThingsCore

/// Raw values keep the original preference values compatible with earlier releases.
enum ColorTheme: String, CaseIterable, Identifiable, Sendable {
    case system = "System", light = "Light", dark = "Dark"
    case novel = "Novel", manPage = "Man Page", homebrew = "Homebrew", pro = "Pro"
    case ocean = "Ocean", redSands = "Red Sands", grass = "Grass"
    var id: String { rawValue }
    #if os(macOS)
    static func saved(_ value: String) -> Self { Self(rawValue: value) ?? .system }
    var isImported: Bool { palette != nil }
    #endif
    var darkAppearance: Bool? {
        switch self {
        case .system: nil
        case .light, .novel, .manPage: false
        default: true
        }
    }
    var scheme: ColorScheme? { darkAppearance.map { $0 ? .dark : .light } }
    #if os(macOS)
    var nativeAppearance: NSAppearance? { darkAppearance.flatMap { NSAppearance(named: $0 ? .darkAqua : .aqua) } }
    #endif
    var palette: ImportedPalette? {
        switch self {
        case .system, .light, .dark: nil
        case .novel: ImportedPalette(0xDFDBC3, 0x4D2F2D, 0x878563, 0x3A2322, 0x933A21, 0x686045, 0x6D337A, 0x38602C, 0x7E3A14, 0x1F5666)
        case .manPage: ImportedPalette(0xFEF49C, 0x000000, 0xBFB875, 0x3E3900, 0x74510A, 0x5B5A32, 0x5C2775, 0x305B26, 0x82412B, 0x095B78)
        case .homebrew: ImportedPalette(0x000000, 0x28FE14, 0x0C2EEE, 0x38FE27, 0x9DF780, 0x75B86B, 0xC2F680, 0xB9F588, 0xFFCC66, 0x63D7DD)
        case .pro: ImportedPalette(0x000000, 0xF4F4F4, 0x525252, 0xE0E0E0, 0xA8C7FA, 0x9EA6AD, 0xD4B3FF, 0xA6D995, 0xEBCB8B, 0x8BCBD0)
        case .ocean: ImportedPalette(0x2B66C9, 0xFFFFFF, 0x2986FF, 0xFFFFFF, 0xFFF0A5, 0xDEE9FF, 0xFFF0A5, 0xC9F7CB, 0xFFE1BF, 0xCDF9FF)
        case .redSands: ImportedPalette(0x8E3527, 0xD7C9A7, 0x3D1916, 0xFFFFFF, 0xE6C72B, 0xEDC2B5, 0xFFE5AE, 0xE7E4B6, 0xFFCAB2, 0xE5E4FF)
        case .grass: ImportedPalette(0x13773D, 0xFFF0A5, 0xB64926, 0xFFF0A5, 0xFFB03B, 0xBCE9BA, 0xFFF8E0, 0xFFE1CE, 0xFFE4A2, 0xDCF3FF)
        }
    }
}

/// Rounded sRGB channels match the approved preview; all application surfaces are opaque.
struct ThemeRGB: Sendable {
    let red: Double, green: Double, blue: Double
    init(_ hex: UInt32) { red = Double((hex >> 16) & 255); green = Double((hex >> 8) & 255); blue = Double(hex & 255) }
    private init(_ r: Double, _ g: Double, _ b: Double) { red = r.rounded(); green = g.rounded(); blue = b.rounded() }
    #if os(macOS)
    var color: NSColor { NSColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: 1) }
    #else
    var color: UIColor { UIColor(red: red / 255, green: green / 255, blue: blue / 255, alpha: 1) }
    #endif
    func mix(_ other: Self, _ amount: Double) -> Self {
        Self(red * (1 - amount) + other.red * amount, green * (1 - amount) + other.green * amount, blue * (1 - amount) + other.blue * amount)
    }
    var luminance: Double {
        func linear(_ v: Double) -> Double { let c = v / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return linear(red) * 0.2126 + linear(green) * 0.7152 + linear(blue) * 0.0722
    }
    func contrast(on background: Self) -> Double { (max(luminance, background.luminance) + 0.05) / (min(luminance, background.luminance) + 0.05) }
    func readable(on background: Self, minimum: Double = 4.5) -> Self {
        if contrast(on: background) >= minimum { return self }
        let black = Self(0x000000), white = Self(0xFFFFFF)
        let end = black.contrast(on: background) > white.contrast(on: background) ? black : white
        for step in 1...100 { let candidate = mix(end, Double(step) / 100); if candidate.contrast(on: background) >= minimum { return candidate } }
        return end
    }
}

struct ImportedPalette: Sendable {
    let background: ThemeRGB, foreground: ThemeRGB, selection: ThemeRGB, cursor: ThemeRGB
    let accent: ThemeRGB, comment: ThemeRGB, keyword: ThemeRGB, string: ThemeRGB, number: ThemeRGB, link: ThemeRGB
    init(_ bg: UInt32, _ ink: UInt32, _ selected: UInt32, _ caret: UInt32, _ accent: UInt32, _ comment: UInt32, _ keyword: UInt32, _ string: UInt32, _ number: UInt32, _ link: UInt32) {
        background = ThemeRGB(bg); foreground = ThemeRGB(ink); selection = ThemeRGB(selected); cursor = ThemeRGB(caret)
        self.accent = ThemeRGB(accent); self.comment = ThemeRGB(comment); self.keyword = ThemeRGB(keyword)
        self.string = ThemeRGB(string); self.number = ThemeRGB(number); self.link = ThemeRGB(link)
    }
    var chrome: ThemeRGB { background.mix(foreground, 0.065) }
    #if os(macOS)
    var sidebar: ThemeRGB { background.mix(foreground, 0.035) }
    var quickAccess: ThemeRGB { background.mix(foreground, 0.018) }
    var active: ThemeRGB { background.mix(foreground, 0.14) }
    #endif
    func syntax(_ kind: SyntaxToken.Kind) -> ThemeRGB {
        let ink: ThemeRGB = switch kind {
        case .string, .code: string
        case .comment: comment
        case .keyword: keyword
        case .number: number
        case .heading: accent
        case .link: link
        }
        return ink.readable(on: background)
    }
}

#if os(macOS)
/// Content-only palette. Title bars, Settings and native popovers retain neutral platform colors.
struct WorkspaceColors {
    var theme: ColorTheme = .system
    var highContrast = false
    private var palette: ImportedPalette? { highContrast ? nil : theme.palette }
    var usesPreset: Bool { palette != nil }
    var editor: NSColor { palette?.background.color ?? WorkspacePalette.editor }
    var sidebar: NSColor { palette?.sidebar.color ?? WorkspacePalette.sidebar }
    var quickAccess: NSColor { palette?.quickAccess.color ?? WorkspacePalette.quickAccess }
    var status: NSColor { palette?.chrome.color ?? WorkspacePalette.toolbar }
    var active: NSColor { palette?.active.color ?? WorkspacePalette.selection }
    var pinSelection: NSColor { palette?.active.color ?? WorkspacePalette.pinSelection }
    var separator: NSColor { palette.map { $0.background.mix($0.foreground, 0.23).color } ?? WorkspacePalette.separator }
    var text: NSColor { palette?.foreground.color ?? .textColor }
    var primary: Color { palette.map { Color(nsColor: $0.foreground.color) } ?? .primary }
    var secondary: Color { palette.map { Color(nsColor: $0.foreground.mix($0.background, 0.23).readable(on: $0.chrome).color) } ?? .secondary }
    var sidebarText: Color { palette.map { Color(nsColor: $0.foreground.readable(on: $0.sidebar).color) } ?? .primary }
    var sidebarSecondary: Color { palette.map { Color(nsColor: $0.foreground.mix($0.sidebar, 0.18).readable(on: $0.sidebar).color) } ?? .secondary }
    var activeText: Color { palette.map { Color(nsColor: $0.foreground.readable(on: $0.active).color) } ?? .primary }
    var statusPrimary: Color { palette.map { Color(nsColor: $0.foreground.readable(on: $0.chrome).color) } ?? .primary }
    var statusText: Color { palette.map { Color(nsColor: $0.foreground.mix($0.chrome, 0.18).readable(on: $0.chrome).color) } ?? .secondary }
    var selectedText: NSColor { palette.map { $0.foreground.readable(on: $0.selection).color } ?? .selectedTextColor }
    var textSelection: NSColor { palette?.selection.color ?? .selectedTextBackgroundColor }
    var findFill: NSColor? {
        palette.map { p in
            let end = p.foreground.luminance > p.background.luminance ? ThemeRGB(0x000000) : ThemeRGB(0xFFFFFF)
            return p.background.mix(end, 0.2).color
        }
    }
    var lineAccent: NSColor { palette.map { $0.accent.readable(on: $0.background, minimum: 3).color } ?? .controlAccentColor }
    var cursor: NSColor { palette.map { $0.cursor.readable(on: $0.background, minimum: 3).color } ?? .textInsertionPointColor }
    func syntax(_ kind: SyntaxToken.Kind) -> NSColor {
        if let palette { return palette.syntax(kind).color }
        if highContrast && theme.isImported { return .textColor }
        switch kind {
        case .string, .code: return .systemGreen
        case .comment: return .secondaryLabelColor
        case .number: return .systemOrange
        case .keyword: return .systemPurple
        case .heading: return .systemBlue
        case .link: return .systemTeal
        }
    }
}
#endif
