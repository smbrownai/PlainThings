import SwiftUI
import Carbon

struct WorkspaceShortcut: Equatable {
    static let topDefault = "Control-Option-Command-T"
    static let globalPresets = ["Control-Option-Space", "Option-Command-Space", "Command-Shift-Space"]
    let code: UInt32
    let flags: NSEvent.ModifierFlags
    let key: String
    private static let modifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

    init?(_ value: String) {
        switch value {
        case Self.topDefault: code = UInt32(kVK_ANSI_T); flags = [.control, .option, .command]; key = "t"
        case "Control-Option-Space": code = UInt32(kVK_Space); flags = [.control, .option]; key = " "
        case "Option-Command-Space": code = UInt32(kVK_Space); flags = [.option, .command]; key = " "
        case "Command-Shift-Space": code = UInt32(kVK_Space); flags = [.command, .shift]; key = " "
        default:
            let parts = value.split(separator: ":", maxSplits: 2)
            guard parts.count == 3, let scan = UInt32(parts[0]), scan < 128,
                  let mask = UInt(parts[1]), parts[2].count == 1 else { return nil }
            code = scan; flags = NSEvent.ModifierFlags(rawValue: mask).intersection(Self.modifiers)
            key = String(parts[2])
        }
        guard !flags.isDisjoint(with: [.command, .control, .option]),
              key == " " || key.first?.isLetter == true || key.first?.isNumber == true else { return nil }
    }

    init?(event: NSEvent) {
        guard let key = event.characters(byApplyingModifiers: [])?.lowercased() else { return nil }
        self.init("\(event.keyCode):\(event.modifierFlags.rawValue):\(key)")
    }

    var stored: String { "\(code):\(flags.rawValue):\(key)" }
    var label: String {
        var result = ""
        if flags.contains(.control) { result += "⌃" }
        if flags.contains(.option) { result += "⌥" }
        if flags.contains(.shift) { result += "⇧" }
        if flags.contains(.command) { result += "⌘" }
        return result + (key == " " ? "Space" : key.uppercased())
    }
    var carbonFlags: UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        return mask
    }
    func conflicts(with other: String) -> Bool {
        guard let other = Self(other) else { return false }
        return flags == other.flags && (code == other.code || key == other.key)
    }
    @MainActor func conflict(in menu: NSMenu?) -> String? {
        for item in menu?.items ?? [] {
            if item.keyEquivalent == key && item.keyEquivalentModifierMask.intersection(Self.modifiers) == flags {
                return item.title
            }
            if let title = conflict(in: item.submenu) { return title }
        }
        return nil
    }
}

struct ShortcutControl: View {
    let title: String
    @Binding var value: String
    let other: String
    let presets: [String]
    @State private var monitor: Any?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            HStack {
                Menu(WorkspaceShortcut(value)?.label ?? "Disabled") {
                    ForEach(presets, id: \.self) { preset in
                        Button(WorkspaceShortcut(preset)?.label ?? preset) { choose(preset) }
                    }
                    Divider()
                    Button("Disabled") { choose("Disabled") }
                }.frame(width: 125).accessibilityLabel(title + " shortcut")
                Button("Record…") { start() }
                    .accessibilityLabel("Record " + title + " shortcut")
                    .disabled(monitor != nil)
            }
            if let message { Text(message).font(.caption).frame(maxWidth: 205, alignment: .trailing).fixedSize(horizontal: false, vertical: true) }
        }
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if monitor != nil { stop() }
        }
    }

    private func choose(_ candidate: String) {
        message = nil
        if let shortcut = WorkspaceShortcut(candidate) {
            if shortcut.conflicts(with: other) { message = "Already assigned to the other shortcut."; return }
            if shortcut == WorkspaceShortcut(value) { return }
            if let command = shortcut.conflict(in: NSApp.mainMenu) {
                message = "Already used by \(command)."; return
            }
        }
        value = candidate
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        message = nil
    }

    private func start() {
        message = "Press a shortcut or Esc to cancel."
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { event in
            if event.type != .keyDown { stop(); return event }
            if event.keyCode == kVK_Escape { stop(); return nil }
            guard let shortcut = WorkspaceShortcut(event: event) else {
                message = "Use ⌘, ⌃ or ⌥ with a letter, number or Space."
                return nil
            }
            stop()
            choose(shortcut.stored)
            return nil
        }
    }
}
