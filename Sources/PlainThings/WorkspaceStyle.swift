import AppKit
import SwiftUI

/// Shared SwiftUI/AppKit colors follow the effective appearance, including System mode.
enum WorkspacePalette {
    private static func adaptive(_ name: String, light: UInt32, dark: UInt32, contrast: NSColor) -> NSColor {
        NSColor(name: NSColor.Name("PlainThings.workspace.\(name)")) { appearance in
            let match = appearance.bestMatch(from: [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua, .aqua, .darkAqua])
            if match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua { return contrast }
            let value = match == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
        }
    }
    static let editor = adaptive("editor", light: 0xFFFFFF, dark: 0x1C1D1F, contrast: .textBackgroundColor)
    static let toolbar = adaptive("toolbar", light: 0xF1F2EF, dark: 0x292A2D, contrast: .windowBackgroundColor)
    static let sidebar = adaptive("sidebar", light: 0xF3F4F1, dark: 0x252628, contrast: .controlBackgroundColor)
    static let quickAccess = adaptive("quickAccess", light: 0xF8F9F6, dark: 0x222325, contrast: .controlBackgroundColor)
    static let selection = adaptive("selection", light: 0xE3E7DF, dark: 0x373A3B, contrast: .selectedContentBackgroundColor)
    static let pinSelection = adaptive("pinSelection", light: 0xE6EAE4, dark: 0x383C3F, contrast: .selectedContentBackgroundColor)
    static let separator = adaptive("separator", light: 0xDEE1DA, dark: 0x3B3D3F, contrast: .separatorColor)
}

/// Native Button/Menu labels keep native keyboard/menu behavior and a comfortable hit area.
struct WorkspaceToolbarSymbol: View {
    let name: String
    var active = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false
    var body: some View {
        Image(systemName: name)
            .font(.system(size: 12))
            .foregroundStyle(!enabled ? Color.secondary.opacity(0.5) : (contrast == .increased && (active || hovered) ? Color(nsColor: .alternateSelectedControlTextColor) : Color.primary))
            .frame(width: 24, height: 24)
            .background(active || (hovered && enabled) ? Color(nsColor: contrast == .increased ? .selectedContentBackgroundColor : WorkspacePalette.selection) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .onHover { hovered = $0 }
    }
}

struct WorkspaceDivider: View {
    var vertical = false
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("appearance") private var appearance = "System"
    var body: some View {
        Rectangle().fill(Color(nsColor: contrast == .increased ? .separatorColor : WorkspaceColors(theme: .saved(appearance)).separator))
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .accessibilityHidden(true)
    }
}

@MainActor enum WorkspaceWindowAppearance {
    // Set the toolbar style before sizing or restoring the window. Changing it later
    // alters the content area even if the outer frame stays the same.
    static func makeWindow(contentViewController: NSViewController) -> NSWindow {
        let window = NSWindow(contentViewController: contentViewController)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.toolbarStyle = .unifiedCompact
        window.setAccessibilityTitle(AppIdentity.displayName)
        window.isReleasedWhenClosed = false
        apply(to: window)
        return window
    }

    static func apply(to window: NSWindow) {
        window.title = ""
        window.titleVisibility = .hidden
        window.backgroundColor = WorkspacePalette.toolbar
        window.titlebarAppearsTransparent = true
    }
}
