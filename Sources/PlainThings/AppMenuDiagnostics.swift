import PlainThingsCore
import AppKit
import Foundation

/// Opt-in investigation of the application-menu gap. Never reads document/model/Keychain state.
@MainActor final class AppMenuDiagnostics {
    struct Item: Codable, Equatable {
        var title: String
        var separator: Bool
        var hidden: Bool
        var enabled: Bool
        var action: String
        var key: String
        var customView: Bool
    }
    struct Popup: Codable, Equatable { var width: Double; var height: Double }
    struct Sample: Codable {
        var event: String
        var milliseconds: Int
        var items: [Item]
        var highlightedIndex: Int?
        var popups: [Popup]
    }
    struct Report: Codable {
        var formatVersion = 1
        var appVersion: String
        var scope = "Application menu and popup dimensions only; no buffers, history, credentials or screenshots."
        var samples: [Sample]
        var truncated: Bool
    }
    static func outputURL(arguments: [String], environment: [String: String]) -> URL? {
        guard arguments.contains("--diagnose-app-menu"),
              let path = environment["PLAINTHINGS_MENU_DIAGNOSTICS_OUTPUT"], path.hasPrefix("/"), !path.hasSuffix("/") else { return nil }
        let url = URL(fileURLWithPath: path)
        return allowed(url) ? url : nil
    }
    private static func allowed(_ url: URL) -> Bool {
        PrivateFiles.outside(url, root: URL.applicationSupportDirectory.appendingPathComponent("PlainThings"))
    }
    // Observer delivery is explicitly on OperationQueue.main; only carry the menu reference
    // into assumeIsolated, and never inspect AppKit objects off the main actor.
    private struct MenuEvent: @unchecked Sendable { var name: Notification.Name; var menu: NSMenu? }
    private let output: URL
    private let center: NotificationCenter
    private let mainMenu: () -> NSMenu?
    private let popups: () -> [Popup]
    private let version: String
    private var tokens: [NSObjectProtocol] = []
    private var timer: Timer?
    private weak var trackedMenu: NSMenu?
    private var started = Date()
    private var samples: [Sample] = []
    private var truncated = false
    private let limit = 512
    init(output: URL, center: NotificationCenter = .default,
         mainMenu: @escaping () -> NSMenu? = { NSApp.mainMenu },
         popups: @escaping () -> [Popup] = {
             NSApp.windows.filter { $0.isVisible && $0.level == .popUpMenu }.map { Popup(width: $0.frame.width, height: $0.frame.height) }
         }, version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "test") {
        self.output = output; self.center = center; self.mainMenu = mainMenu; self.popups = popups; self.version = version
        for name in [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification, NSMenu.didAddItemNotification, NSMenu.didRemoveItemNotification, NSMenu.didChangeItemNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let event = MenuEvent(name: notification.name, menu: notification.object as? NSMenu)
                MainActor.assumeIsolated { self?.receive(event) }
            })
        }
    }
    private func receive(_ notification: MenuEvent) {
        guard let menu = notification.menu, let root = mainMenu(), let application = root.items.first?.submenu else { return }
        if notification.name == NSMenu.didBeginTrackingNotification {
            guard menu === root || menu === application else { return }
            timer?.invalidate(); trackedMenu = application
            if samples.isEmpty { started = Date() }
            capture("begin")
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.capture("tracking") } }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .eventTracking)
        } else if notification.name == NSMenu.didEndTrackingNotification {
            guard menu === root || menu === application else { return }
            capture("end"); timer?.invalidate(); timer = nil; trackedMenu = nil
            writeReport()
        } else if menu === trackedMenu { capture("itemsChanged") }
    }
    func capture(_ event: String) {
        guard let menu = trackedMenu else { return }
        guard samples.count < limit else { truncated = true; return }
        // Do not query menu.size/accessibility frames or call update(): those can force layout
        // and hide the timing defect being investigated. Do not traverse other menus/submenus.
        let items = menu.items.map { Item(title: $0.title, separator: $0.isSeparatorItem, hidden: $0.isHidden, enabled: $0.isEnabled,
            action: $0.action.map(NSStringFromSelector) ?? "", key: $0.keyEquivalent, customView: $0.view != nil) }
        samples.append(Sample(event: event, milliseconds: Int(Date().timeIntervalSince(started) * 1000), items: items,
            highlightedIndex: menu.highlightedItem.flatMap { item in menu.items.firstIndex { $0 === item } }, popups: popups()))
    }
    private func writeReport() {
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(Report(appVersion: version, samples: samples, truncated: truncated))
            guard Self.allowed(output) else { return }; try PrivateFiles.write(data, to: output)
        } catch { NSLog("Plain Things menu diagnostic could not write its report; no document data was collected.") }
    }
    isolated deinit { timer?.invalidate(); tokens.forEach { center.removeObserver($0) } }
}
