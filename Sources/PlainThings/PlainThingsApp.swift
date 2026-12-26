import SwiftUI
import Carbon

@main
@MainActor enum PlainThingsApp {
    static func main() {
        AppPreferences.registerDefaults()
        let app = NSApplication.shared, delegate = AppDelegate()
        app.delegate = delegate; app.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor enum EditorCommands {
    @discardableResult static func find(_ action: NSTextFinder.Action, target: NSResponder? = nil) -> Bool {
        let sender = NSMenuItem(); sender.tag = action.rawValue
        var target = target
        if target == nil, let field = NSApp.keyWindow?.firstResponder as? NSTextView, field.isFieldEditor {
            var ancestor = field.delegate as? NSView
            while let view = ancestor {
                if let scroll = view as? NSScrollView, let text = scroll.documentView as? PlainTextView { target = text; break }
                ancestor = view.superview
            }
        }
        return NSApp.sendAction(#selector(NSTextView.performTextFinderAction(_:)), to: target, from: sender)
    }
}

private struct AppRoot: View {
    var model: AppModel
    unowned var delegate: AppDelegate
    var history: EditorHistory
    @AppStorage("globalShortcut") private var shortcut = "Control-Option-Space"
    var body: some View {
        MainView(model: model).defaultAppStorage(delegate.preferencesDefaults)
            .background(WindowReader { window in
                delegate.mainWindow = window; delegate.applyPreferences()
                history.attach(model: model, window: window)
            })
            .task {
                delegate.model = model
                delegate.registerShortcut(shortcut); await model.load(); model.chatGPT.load()
            }
            .onChange(of: shortcut) { _, value in delegate.registerShortcut(value) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
                guard let window = event.object as? NSWindow, window === delegate.mainWindow else { return }
                Task { _ = await model.flush() }
            }
    }
}

private struct WindowReader: NSViewRepresentable {
    let found: @MainActor (NSWindow) -> Void
    func makeNSView(context: Context) -> Reader { Reader(found: found) }
    func updateNSView(_ nsView: Reader, context: Context) {}
    final class Reader: NSView {
        let found: @MainActor (NSWindow) -> Void
        init(found: @escaping @MainActor (NSWindow) -> Void) { self.found = found; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if let window { found(window) } }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var preferencesDefaults: UserDefaults = .standard
    var model: AppModel?
    var mainWindow: NSWindow?
    var history = EditorHistory()
    private var menus: ApplicationMenus?
    private var statusItem: NSStatusItem?
    private var hotkey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var registeredShortcut: String?
    private var preferenceObserver: NSObjectProtocol?
    private var libraryLockObserver: LibraryLockObserver?
    private var appMenuDiagnostics: AppMenuDiagnostics?
    isolated deinit {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let handler { RemoveEventHandler(handler) }
        if let preferenceObserver { NotificationCenter.default.removeObserver(preferenceObserver) }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if model == nil { model = AppModel(defaults: preferencesDefaults) }
        menus = ApplicationMenus(owner: self)
        createWindow(); applyPreferences(); showWindow()
        if let output = AppMenuDiagnostics.outputURL(arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment) {
            appMenuDiagnostics = AppMenuDiagnostics(output: output)
        }
        libraryLockObserver = LibraryLockObserver(resume: { [weak self] in
            await self?.model?.resumeLibraryAfterSystemEvent()
        }) { [weak self] in
            guard let model = self?.model else { return }
            await model.lockBuffers()
        }
        preferenceObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.applyPreferences()
                self?.registerShortcut(self?.preferencesDefaults.string(forKey: "globalShortcut") ?? "Control-Option-Space")
            }
        }
    }
    func applyPreferences() {
        menus?.updateTopShortcut()
        let preferences = AppPreferences(defaults: preferencesDefaults)
        if NSApp.activationPolicy() != preferences.activationPolicy {
            let frontWindow = NSApp.isActive ? NSApp.keyWindow : nil
            NSApp.setActivationPolicy(preferences.activationPolicy)
            if let frontWindow { frontWindow.makeKeyAndOrderFront(nil); NSApp.activate() }
        }
        if NSApp.appearance?.name != preferences.appAppearance?.name { NSApp.appearance = preferences.appAppearance }
        if preferences.showInMenuBar, statusItem == nil, let menus {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let icon = NSApp.applicationIconImage?.copy() as? NSImage
            icon?.size = NSSize(width: 18, height: 18)
            icon?.isTemplate = false
            item.button?.image = icon
            item.button?.setAccessibilityLabel(AppIdentity.displayName); item.button?.toolTip = AppIdentity.displayName
            item.menu = menus.statusMenu; statusItem = item
        } else if !preferences.showInMenuBar, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item); statusItem = nil
        }
        if let mainWindow {
            mainWindow.level = preferences.windowLevel
            WorkspaceWindowAppearance.apply(to: mainWindow)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showWindow(); return true }
    func applicationDidResignActive(_ notification: Notification) { Task { _ = await model?.flush() } }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        model.stopAI()
        Task {
            let saved = await model.flushForTermination()
            if !saved { model.error = "Some buffers could not be saved. Retry saving or export them before quitting."; showWindow() }
            NSApp.reply(toApplicationShouldTerminate: saved)
        }
        return .terminateLater
    }
    private func createWindow() {
        guard mainWindow == nil, let model else { return }
        let controller = NSHostingController(rootView: AppRoot(model: model, delegate: self, history: history).defaultAppStorage(preferencesDefaults))
        let window = WorkspaceWindowAppearance.makeWindow(contentViewController: controller)
        window.contentMinSize = NSSize(width: 700, height: 450)
        window.setContentSize(NSSize(width: 1180, height: 760))
        if !window.setFrameUsingName("PlainThingsMainWindow") { window.center() }
        window.setFrameAutosaveName("PlainThingsMainWindow")
        mainWindow = window; history.attach(model: model, window: window)
    }
    func showWindow() {
        createWindow()
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    func toggleWindow() {
        if let mainWindow, mainWindow.isVisible, NSApp.isActive { mainWindow.orderOut(nil); Task { _ = await model?.flush() } }
        else { showWindow() }
    }
    func registerShortcut(_ value: String) {
        guard value != registeredShortcut else { return }
        guard let shortcut = WorkspaceShortcut(value) else {
            if let hotkey { UnregisterEventHotKey(hotkey); self.hotkey = nil }
            registeredShortcut = "Disabled"
            model?.globalShortcutActive = false
            return
        }
        if let registeredShortcut, WorkspaceShortcut(registeredShortcut) == shortcut { return }
        if handler == nil {
            var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let pointer = Unmanaged.passUnretained(self).toOpaque()
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, pointer in
                guard let pointer else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<AppDelegate>.fromOpaque(pointer).takeUnretainedValue()
                Task { @MainActor in owner.toggleWindow() }
                return noErr
            }, 1, &event, pointer, &handler)
            if status != noErr { model?.error = "The global shortcut handler could not be installed (\(status))."; return }
        }
        let identity = EventHotKeyID(signature: 0x50544847, id: 1)
        var replacement: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.code, shortcut.carbonFlags, identity, GetApplicationEventTarget(), 0, &replacement)
        guard status == noErr else {
            if let registeredShortcut, hotkey != nil {
                preferencesDefaults.set(registeredShortcut, forKey: "globalShortcut")
            } else {
                registeredShortcut = value
            }
            model?.error = "The global shortcut \(shortcut.label) is unavailable. Choose another in Settings (\(status))."
            return
        }
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = replacement
        registeredShortcut = value
        model?.globalShortcutActive = true
    }
}
