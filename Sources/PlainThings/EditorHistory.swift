import AppKit

/// SwiftUI's default Undo commands do not discover an embedded text view's
/// private undo manager. Route the commands to the actual editing destination.
@MainActor final class EditorHistory {
    weak var model: AppModel?
    weak var mainWindow: NSWindow?
    func attach(model: AppModel, window: NSWindow) {
        guard self.model !== model || mainWindow !== window else { return }
        self.model = model; mainWindow = window
    }
    func manager(in window: NSWindow?) -> UndoManager? {
        guard let window, model?.canEdit != false else { return nil }
        if model?.showSettings == true || model?.versionTarget != nil || model?.showVersionCatalog == true {
            if window.firstResponder is PlainTextView { return nil }
            return window.firstResponder?.undoManager ?? window.undoManager
        }
        if window === mainWindow, let model, let id = model.selectedID,
           let scroll = model.editorSessions.scrollViews[id], let text = scroll.documentView as? PlainTextView {
            let responder = window.firstResponder
            let view = responder as? NSView
            let fieldControl = (responder as? NSTextView)?.isFieldEditor == true
                ? (responder as? NSTextView)?.delegate as? NSView : nil
            // Find-bar field editors have their own history; the buffer's Undo
            // command must reverse the replacement rather than the search query.
            if responder === text || view?.isDescendant(of: scroll) == true || fieldControl?.isDescendant(of: scroll) == true {
                return text.undoManager
            }
            // Toolbar/navigation focus still refers to the active buffer. Other
            // text editors (for example the AI prompt) keep their own Undo.
            if !(responder is NSTextView) { return text.undoManager }
        }
        return window.firstResponder?.undoManager ?? window.undoManager
    }
    private var activeManager: UndoManager? { manager(in: NSApp.keyWindow ?? mainWindow) }
    var canUndo: Bool { activeManager?.canUndo ?? false }
    var canRedo: Bool { activeManager?.canRedo ?? false }
    var undoTitle: String { activeManager?.undoMenuItemTitle ?? "Undo" }
    var redoTitle: String { activeManager?.redoMenuItemTitle ?? "Redo" }
    func undo(in window: NSWindow? = nil) {
        guard let manager = window.map({ self.manager(in: $0) }) ?? activeManager, manager.canUndo else { return }
        manager.undo()
    }
    func redo(in window: NSWindow? = nil) {
        guard let manager = window.map({ self.manager(in: $0) }) ?? activeManager, manager.canRedo else { return }
        manager.redo()
    }
}

