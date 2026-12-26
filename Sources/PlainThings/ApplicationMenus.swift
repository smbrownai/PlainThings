import AppKit
import PlainThingsCore

/// AppKit owns the menu tree. SwiftUI view/toolbar updates must never rebuild
/// the system-managed Window menu or remove its temporary native commands.
@MainActor final class ApplicationMenus: NSObject, NSMenuItemValidation {
    private unowned let owner: AppDelegate
    private var topItem: NSMenuItem?
    let statusMenu = NSMenu(title: AppIdentity.displayName)
    init(owner: AppDelegate) {
        self.owner = owner; super.init()
        let root = NSMenu()
        let application = submenu(AppIdentity.displayName, in: root)
        add("About \(AppIdentity.displayName)", to: application, action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp)
        application.addItem(.separator())
        add("Settings…", key: ",", to: application, action: #selector(settings(_:)))
        application.addItem(.separator())
        let services = submenu("Services", in: application); NSApp.servicesMenu = services
        application.addItem(.separator())
        add("Hide \(AppIdentity.displayName)", key: "h", to: application, action: #selector(NSApplication.hide(_:)), target: NSApp)
        add("Hide Others", key: "h", modifiers: [.command, .option], to: application, action: #selector(NSApplication.hideOtherApplications(_:)), target: NSApp)
        add("Show All", to: application, action: #selector(NSApplication.unhideAllApplications(_:)), target: NSApp)
        application.addItem(.separator())
        add("Quit \(AppIdentity.displayName)", key: "q", to: application, action: #selector(quit(_:)))

        let file = submenu("File", in: root)
        add("New Buffer", key: "n", to: file, action: #selector(newBuffer(_:)))
        add("Open / Import…", key: "o", to: file, action: #selector(importText(_:)))
        add("Close Window", key: "w", to: file, action: #selector(NSWindow.performClose(_:)), target: nil)
        file.addItem(.separator())
        add("Save Now", key: "s", to: file, action: #selector(save(_:)))
        add("Export Buffer…", key: "s", modifiers: [.command, .shift], to: file, action: #selector(exportText(_:)))

        let edit = submenu("Edit", in: root)
        add("Undo", key: "z", to: edit, action: #selector(undo(_:)))
        add("Redo", key: "z", modifiers: [.command, .shift], to: edit, action: #selector(redo(_:)))
        edit.addItem(.separator())
        add("Cut", key: "x", to: edit, action: #selector(NSText.cut(_:)), target: nil)
        add("Copy", key: "c", to: edit, action: #selector(NSText.copy(_:)), target: nil)
        add("Paste", key: "v", to: edit, action: #selector(NSText.paste(_:)), target: nil)
        add("Select All", key: "a", to: edit, action: #selector(NSText.selectAll(_:)), target: nil)
        edit.addItem(.separator())
        let find = submenu("Find", in: edit)
        for (title, key, modifiers, action) in [
            ("Find…", "f", NSEvent.ModifierFlags.command, NSTextFinder.Action.showFindInterface),
            ("Find and Replace…", "f", [.command, .option], .showReplaceInterface),
            ("Find Next", "g", .command, .nextMatch),
            ("Find Previous", "g", [.command, .shift], .previousMatch),
            ("Use Selection for Find", "e", .command, .setSearchString)
        ] { add(title, key: key, modifiers: modifiers, to: find, action: #selector(findText(_:))).tag = action.rawValue }
        add("Indent", key: "]", to: edit, action: #selector(PlainTextView.indentBufferText(_:)), target: nil)
        add("Outdent", key: "[", to: edit, action: #selector(PlainTextView.outdentBufferText(_:)), target: nil)

        let view = submenu("View", in: root)
        add("Show Sidebar", to: view, action: #selector(toggleSidebar(_:)))
        add("Show Quick-access Bar", to: view, action: #selector(toggleTabs(_:)))
        topItem = add("Always on Top", to: view, action: #selector(toggleAlwaysOnTop(_:)))
        updateTopShortcut()
        view.addItem(.separator())
        add("Toggle Preview", to: view, action: #selector(preview(_:)))
        add("Enter Full Screen", key: "f", modifiers: [.command, .control], to: view, action: #selector(NSWindow.toggleFullScreen(_:)), target: nil)

        let buffer = submenu("Buffer", in: root)
        add("Lock Buffers", key: "l", modifiers: [.command, .option], to: buffer, action: #selector(lockBuffers(_:)))
        buffer.addItem(.separator())
        add("New Block", key: "\r", to: buffer, action: #selector(PlainTextView.insertEditorBlock(_:)))
        add("Switch Buffer…", key: "p", to: buffer, action: #selector(switchBuffer(_:)))
        add("Format JSON", key: "j", modifiers: [.command, .shift], to: buffer, action: #selector(formatJSON(_:)))
        add("AI Assistance", key: "a", modifiers: [.command, .option], to: buffer, action: #selector(assistance(_:)))
        add("GitHub Transfers…", to: buffer, action: #selector(github(_:)))
        add("Recently Deleted…", to: buffer, action: #selector(trash(_:)))

        let window = submenu("Window", in: root)
        add("Minimize", key: "m", to: window, action: #selector(NSWindow.performMiniaturize(_:)), target: nil)
        add("Zoom", to: window, action: #selector(NSWindow.performZoom(_:)), target: nil)
        window.addItem(.separator())
        add("Bring All to Front", to: window, action: #selector(NSApplication.arrangeInFront(_:)), target: NSApp)
        NSApp.windowsMenu = window
        NSApp.helpMenu = submenu("Help", in: root)
        NSApp.mainMenu = root

        add("Show / Hide Plain Things", to: statusMenu, action: #selector(showHide(_:)))
        add("New Buffer", to: statusMenu, action: #selector(newBuffer(_:)))
        add("Lock Buffers", to: statusMenu, action: #selector(lockBuffers(_:)))
        statusMenu.addItem(.separator())
        add("Settings…", to: statusMenu, action: #selector(settings(_:)))
        add("Quit Plain Things", key: "q", to: statusMenu, action: #selector(quit(_:)))
    }
    func updateTopShortcut() {
        let shortcut = WorkspaceShortcut(owner.preferencesDefaults.string(forKey: "topShortcut") ?? WorkspaceShortcut.topDefault)
        topItem?.keyEquivalent = shortcut?.key ?? ""
        topItem?.keyEquivalentModifierMask = shortcut?.flags ?? []
    }
    private func submenu(_ title: String, in parent: NSMenu) -> NSMenu {
        let menu = NSMenu(title: title), item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu; parent.addItem(item); return menu
    }
    @discardableResult private func add(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
        to menu: NSMenu, action: Selector, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        // Native responder actions have nil targets; application actions target this controller.
        if [#selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:)), #selector(NSText.selectAll(_:)),
            #selector(NSWindow.performClose(_:)), #selector(NSWindow.performMiniaturize(_:)), #selector(NSWindow.performZoom(_:)),
            #selector(NSWindow.toggleFullScreen(_:)), #selector(PlainTextView.insertEditorBlock(_:)), #selector(PlainTextView.indentBufferText(_:)), #selector(PlainTextView.outdentBufferText(_:))].contains(action) {
            item.target = target
        } else { item.target = target ?? self }
        menu.addItem(item); return item
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let model = owner.model
        switch item.action {
        case #selector(undo(_:)): item.title = owner.history.undoTitle; return owner.history.canUndo
        case #selector(redo(_:)): item.title = owner.history.redoTitle; return owner.history.canRedo
        case #selector(quit(_:)), #selector(showHide(_:)): return true
        case #selector(lockBuffers(_:)): return model?.protection != nil && model?.isLocked == false
        case #selector(formatJSON(_:)): return model?.canEdit == true && model?.current?.language == .json
        case #selector(preview(_:)): return model?.canEdit == true && model?.current?.language.previewTitle != nil
        case #selector(exportText(_:)): return model?.canEdit == true && model?.current != nil
        case #selector(toggleSidebar(_:)): item.state = flag("showSidebar") ? .on : .off; return true
        case #selector(toggleTabs(_:)): item.state = flag("showTabs") ? .on : .off; return true
        case #selector(toggleAlwaysOnTop(_:)):
            item.state = owner.preferencesDefaults.bool(forKey: "alwaysOnTop") ? .on : .off
            return true
        default: return model?.canEdit == true
        }
    }
    private func flag(_ key: String) -> Bool { owner.preferencesDefaults.object(forKey: key) as? Bool ?? true }
    @objc private func settings(_ sender: Any?) { owner.model?.openSettings(); owner.showWindow() }
    @objc private func showHide(_ sender: Any?) { owner.toggleWindow() }
    @objc private func quit(_ sender: Any?) { NSApp.terminate(nil) }
    @objc private func newBuffer(_ sender: Any?) { owner.model?.create(); owner.showWindow() }
    @objc private func importText(_ sender: Any?) { owner.model?.importFile() }
    @objc private func save(_ sender: Any?) { Task { _ = await owner.model?.flush() } }
    @objc private func exportText(_ sender: Any?) { owner.model?.exportFile() }
    @objc private func undo(_ sender: Any?) { owner.history.undo() }
    @objc private func redo(_ sender: Any?) { owner.history.redo() }
    @objc private func findText(_ sender: NSMenuItem) {
        guard let action = NSTextFinder.Action(rawValue: sender.tag) else { return }
        if action == .showFindInterface || action == .showReplaceInterface,
           let model = owner.model, model.canEdit, !model.showSettings, let id = model.selectedID,
           let scroll = model.editorSessions.scrollViews[id], let window = owner.mainWindow,
           scroll.window === window, !scroll.isHiddenOrHasHiddenAncestor,
           let editor = scroll.documentView as? PlainTextView {
            EditorCommands.find(action, target: editor)
        } else {
            EditorCommands.find(action)
        }
    }
    @objc private func toggleSidebar(_ sender: Any?) { owner.preferencesDefaults.set(!flag("showSidebar"), forKey: "showSidebar") }
    @objc private func toggleTabs(_ sender: Any?) { owner.preferencesDefaults.set(!flag("showTabs"), forKey: "showTabs") }
    @objc private func toggleAlwaysOnTop(_ sender: Any?) {
        let defaults = owner.preferencesDefaults
        defaults.set(!defaults.bool(forKey: "alwaysOnTop"), forKey: "alwaysOnTop")
        owner.mainWindow?.level = AppPreferences(defaults: defaults).windowLevel
    }
    @objc private func preview(_ sender: Any?) { guard owner.model?.canEdit == true else { return }; owner.model?.showPreview.toggle() }
    @objc private func lockBuffers(_ sender: Any?) { Task { await owner.model?.lockBuffers() } }
    @objc private func switchBuffer(_ sender: Any?) { guard owner.model?.canEdit == true else { return }; owner.model?.showSwitcher = true; owner.showWindow() }
    @objc private func formatJSON(_ sender: Any?) { owner.model?.formatJSON() }
    @objc private func assistance(_ sender: Any?) { guard owner.model?.canEdit == true else { return }; owner.model?.showAI.toggle() }
    @objc private func github(_ sender: Any?) { guard owner.model?.canEdit == true else { return }; owner.model?.showGitHub = true }
    @objc private func trash(_ sender: Any?) { guard owner.model?.canEdit == true else { return }; owner.model?.showTrash = true }
}
