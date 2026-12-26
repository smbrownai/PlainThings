import AppKit

enum CursorShape: String, CaseIterable, Identifiable {
    case line = "Line", block = "Block", underline = "Underline"
    var id: String { rawValue }
}

enum CursorBlinkRate: String, CaseIterable, Identifiable {
    case off = "Off", slow = "Slow", normal = "Normal", fast = "Fast"
    var id: String { rawValue }
    var interval: TimeInterval? {
        switch self {
        case .off: nil
        case .slow: 1.0
        case .normal: 0.5
        case .fast: 0.25
        }
    }
}

@MainActor
struct AppPreferences {
    var showInDock: Bool
    var showInMenuBar: Bool
    var alwaysOnTop: Bool
    var appearance: String
    init(defaults: UserDefaults = .standard) {
        showInDock = defaults.object(forKey: "showInDock") as? Bool ?? true
        showInMenuBar = defaults.object(forKey: "showInMenuBar") as? Bool ?? true
        alwaysOnTop = defaults.bool(forKey: "alwaysOnTop")
        appearance = defaults.string(forKey: "appearance") ?? "System"
    }
    var activationPolicy: NSApplication.ActivationPolicy { showInDock ? .regular : .accessory }
    var windowLevel: NSWindow.Level { alwaysOnTop ? .floating : .normal }
    var appAppearance: NSAppearance? {
        ColorTheme.saved(appearance).nativeAppearance
    }
    static func registerDefaults(in defaults: UserDefaults = .standard) {
        if defaults.string(forKey: "appearance") == "Silver Aerogel — Opaque" { defaults.set("System", forKey: "appearance") }
        defaults.register(defaults: ["showInDock": true, "showInMenuBar": true,
            "alwaysOnTop": false, "autoCloseBrackets": true, "autoCloseQuotes": true,
            "cursorShape": CursorShape.line.rawValue, "cursorBlinkRate": CursorBlinkRate.normal.rawValue,
            "appearance": "System", "editorFont": EditorFontChoice.jetBrainsMono.rawValue])
    }
    func apply(to window: NSWindow) { window.level = windowLevel }
}
