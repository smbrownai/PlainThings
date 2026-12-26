import XCTest
import AppKit
import Carbon
import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers
@testable import PlainThingsCore
@testable import PlainThings

@MainActor final class QuickAccessTests: XCTestCase {
    func testGlobalSpaceShortcutModifiers() {
        XCTAssertEqual(WorkspaceShortcut("Option-Command-Space")?.carbonFlags, UInt32(optionKey | cmdKey))
        XCTAssertEqual(WorkspaceShortcut("Control-Option-Space")?.carbonFlags, UInt32(controlKey | optionKey))
        XCTAssertEqual(WorkspaceShortcut("Command-Shift-Space")?.carbonFlags, UInt32(cmdKey | shiftKey))
        XCTAssertNil(WorkspaceShortcut("Disabled")?.carbonFlags)
        let top = WorkspaceShortcut(WorkspaceShortcut.topDefault)
        XCTAssertEqual(top?.label, "⌃⌥⌘T")
        XCTAssertEqual(top?.carbonFlags, UInt32(controlKey | optionKey | cmdKey))
        XCTAssertTrue(top?.conflicts(with: top?.stored ?? "") == true)
        XCTAssertNil(WorkspaceShortcut("40:0:k"))
        XCTAssertNil(WorkspaceShortcut("invalid"))
    }

    func testUnavailableGlobalShortcutKeepsPreviousRegistration() throws {
        _ = NSApplication.shared
        let (model, _, defaults) = fixture()
        let owner = AppDelegate()
        owner.model = model
        owner.preferencesDefaults = defaults
        let flags: NSEvent.ModifierFlags = [.command, .control, .shift, .option]
        let first = try XCTUnwrap(WorkspaceShortcut("\(kVK_ANSI_7):\(flags.rawValue):7"))
        let second = try XCTUnwrap(WorkspaceShortcut("\(kVK_ANSI_8):\(flags.rawValue):8"))
        var occupied: EventHotKeyRef?
        let identity = EventHotKeyID(signature: 0x54455354, id: 2)
        let status = RegisterEventHotKey(second.code, second.carbonFlags, identity, GetApplicationEventTarget(), 0, &occupied)
        try XCTSkipUnless(status == noErr, "The test shortcut is already in use.")
        defer { if let occupied { UnregisterEventHotKey(occupied) } }
        owner.registerShortcut(first.stored)
        XCTAssertTrue(model.globalShortcutActive)
        defaults.set(second.stored, forKey: "globalShortcut")
        owner.registerShortcut(second.stored)
        XCTAssertNotNil(model.error)
        XCTAssertEqual(defaults.string(forKey: "globalShortcut"), first.stored)
        XCTAssertTrue(model.globalShortcutActive)
        owner.registerShortcut("Disabled")
        XCTAssertFalse(model.globalShortcutActive)
    }

    private func fixture() -> (AppModel, URL, UserDefaults) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsQuickAccess-\(UUID())")
        let suite = "PlainThingsQuickAccess.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        return (AppModel(root: root, defaults: defaults), root, defaults)
    }
    func testQuickAccessAppearancePreservesSelectionAndPinOrder() async throws {
        _ = NSApplication.shared
        let (model, _, defaults) = fixture()
        await model.load()
        model.create(title: "Second")
        let pins = model.pinnedIDs
        let active = try XCTUnwrap(model.selectedID)
        XCTAssertGreaterThan(pins.count, 1)
        defaults.set(ColorTheme.ocean.rawValue, forKey: "appearance")
        let host = NSHostingView(rootView: QuickAccessBar(model: model).defaultAppStorage(defaults))
        for name in [NSAppearance.Name.aqua, .accessibilityHighContrastDarkAqua] {
            host.appearance = NSAppearance(named: name)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.height, 0)
            XCTAssertEqual(model.selectedID, active)
            XCTAssertEqual(model.pinnedIDs, pins)
        }
        _ = await model.flush()
    }

    func testNewDuplicateAndRemoteImportsPinAtEndWithoutDuplicatingPins() async throws {
        let (model, _, _) = fixture(); await model.load()
        let scratch = try XCTUnwrap(model.current)
        XCTAssertEqual(model.pinnedIDs, [scratch.id])
        model.create(title: "New", text: "literal", language: .swift)
        let new = try XCTUnwrap(model.current)
        model.duplicateBuffer(new.id)
        let copy = try XCTUnwrap(model.current)
        XCTAssertEqual(copy.text, "literal"); XCTAssertEqual(copy.language, .swift)
        let binding = RemoteBinding(kind: .gist, path: "remote.md", version: "fixture")
        model.importRemote(RemoteText(text: "# Imported", binding: binding))
        let imported = try XCTUnwrap(model.current)
        XCTAssertEqual(imported.remote, binding)
        XCTAssertEqual(model.pinnedIDs, [scratch.id, new.id, copy.id, imported.id])
        model.pin(new.id); XCTAssertEqual(model.pinnedIDs.count, 4)
        let saved = await model.flush(); XCTAssertTrue(saved)
    }
    func testUnpinActiveRetainsBufferHistorySelectionAndDoesNotSelectAnotherBuffer() async throws {
        let (model, _, _) = fixture(); await model.load()
        let id = try XCTUnwrap(model.selectedID)
        model.textChanged(id, text: "keep me")
        model.mutate(id) { $0.messages = [ChatMessage(role: "assistant", text: "saved reply", provider: .apple, model: "fixture")] }
        model.selections[id] = NSRange(location: 2, length: 3)
        model.aiPrompt = "unsent draft"
        let before = try XCTUnwrap(model.current)
        let session = model.editorSessions.scrollView(for: before)
        model.unpin(id)
        XCTAssertEqual(model.current, before); XCTAssertEqual(model.buffers.count, 1)
        XCTAssertTrue(model.pinnedIDs.isEmpty)
        XCTAssertEqual(model.selections[id], NSRange(location: 2, length: 3))
        XCTAssertEqual(model.aiPrompt, "unsent draft")
        XCTAssertTrue(model.editorSessions.scrollView(for: before) === session)
        model.select(id); XCTAssertTrue(model.pinnedIDs.isEmpty)
        let saved = await model.flush(); XCTAssertTrue(saved)
    }
    func testOpeningAndApplyingExistingResultDoNotRepinOrReorder() async throws {
        let (model, _, _) = fixture(); await model.load()
        let source = try XCTUnwrap(model.current)
        model.unpin(source.id)
        model.create(title: "Pinned 1"); model.create(title: "Pinned 2")
        let order = model.pinnedIDs
        model.select(source.id); XCTAssertEqual(model.pinnedIDs, order)
        let result = ChatMessage(role: "assistant", text: "reply", provider: .claude, model: "fixture", source: SourceSnapshot(buffer: source, range: NSRange(location: 0, length: 0)))
        model.select(order[0]); model.apply(result, action: .append)
        XCTAssertEqual(model.current?.id, source.id); XCTAssertEqual(model.current?.text, "reply")
        XCTAssertEqual(model.pinnedIDs, order)
        model.pin(source.id); XCTAssertEqual(model.pinnedIDs, order + [source.id])
        let saved = await model.flush(); XCTAssertTrue(saved)
    }
    func testDragAndMenuMovesKeepActiveBufferAndTextRevisions() async throws {
        let (model, _, defaults) = fixture(); await model.load()
        model.create(title: "B"); model.create(title: "C"); model.create(title: "D")
        let ids = model.pinnedIDs, selected = model.selectedID
        let revisions = model.buffers.map(\.revision)
        XCTAssertTrue(model.movePinned(ids[0], relativeTo: ids[2], after: true))
        XCTAssertEqual(model.pinnedIDs, [ids[1], ids[2], ids[0], ids[3]])
        XCTAssertTrue(model.movePinned(ids[3], relativeTo: ids[1], after: false))
        XCTAssertEqual(model.pinnedIDs, [ids[3], ids[1], ids[2], ids[0]])
        model.shiftPin(ids[1], by: 1)
        XCTAssertEqual(model.pinnedIDs, [ids[3], ids[2], ids[1], ids[0]])
        model.shiftPin(ids[1], by: -1)
        XCTAssertTrue(model.movePinnedToEnd(ids[3]))
        XCTAssertEqual(model.pinnedIDs, [ids[1], ids[2], ids[0], ids[3]])
        XCTAssertEqual(defaults.stringArray(forKey: "pinnedBuffers"), model.pinnedIDs.map(\.uuidString))
        XCTAssertEqual(model.selectedID, selected); XCTAssertEqual(model.buffers.map(\.revision), revisions)
        let saved = await model.flush(); XCTAssertTrue(saved)
    }
    func testInvalidMovesAndSelectionCannotPinOrLoseAnEntry() async throws {
        let (model, _, _) = fixture(); await model.load()
        let first = try XCTUnwrap(model.selectedID)
        model.create(title: "Unpinned"); let unpinned = try XCTUnwrap(model.selectedID); model.unpin(unpinned)
        let invalid = UUID()
        XCTAssertFalse(model.movePinned(invalid, relativeTo: first, after: true))
        XCTAssertFalse(model.movePinned(first, relativeTo: unpinned, after: true))
        XCTAssertFalse(model.movePinnedToEnd(unpinned))
        XCTAssertTrue(model.movePinned(first, relativeTo: first, after: false))
        XCTAssertFalse(model.canShiftPin(first, by: -1)); XCTAssertFalse(model.canShiftPin(first, by: 1))
        model.shiftPin(first, by: -1); model.shiftPin(first, by: 8); model.pin(invalid); model.select(invalid)
        XCTAssertEqual(model.selectedID, unpinned); XCTAssertEqual(model.pinnedIDs, [first])
        model.unpin(first); XCTAssertFalse(model.movePinnedToEnd(first))
        let saved = await model.flush(); XCTAssertTrue(saved)
    }
    func testPinOrderAndActiveUnpinnedBufferSurviveRelaunch() async throws {
        let (model, root, defaults) = fixture(); await model.load()
        let first = try XCTUnwrap(model.selectedID)
        model.create(title: "Second"); let second = try XCTUnwrap(model.selectedID)
        model.create(title: "Third"); let third = try XCTUnwrap(model.selectedID)
        model.shiftPin(second, by: -1); model.unpin(third)
        let saved = await model.flush(); XCTAssertTrue(saved)
        await model.store.closeProtectedLibrary()
        let relaunched = AppModel(root: root, defaults: defaults); await relaunched.load()
        XCTAssertEqual(relaunched.pinnedIDs, [second, first]); XCTAssertEqual(relaunched.selectedID, third)
        XCTAssertEqual(relaunched.buffers.count, 3)
        _ = await relaunched.flush()
    }
    func testEmptyQuickAccessBarSurvivesRelaunchAndDoesNotAdoptLegacyTabsAgain() async throws {
        let (model, root, defaults) = fixture(); await model.load()
        let id = try XCTUnwrap(model.selectedID); model.unpin(id)
        defaults.set([id.uuidString], forKey: "openBuffers")
        let saved = await model.flush(); XCTAssertTrue(saved)
        await model.store.closeProtectedLibrary()
        let relaunched = AppModel(root: root, defaults: defaults); await relaunched.load()
        XCTAssertTrue(relaunched.pinnedIDs.isEmpty); XCTAssertEqual(relaunched.selectedID, id)
        XCTAssertEqual(defaults.stringArray(forKey: "pinnedBuffers"), [])
        _ = await relaunched.flush()
    }
    func testLegacyTabsMigrateOnceInOrderFilteringDuplicatesAndMissingIDs() async throws {
        let (model, root, defaults) = fixture(); await model.load()
        let first = try XCTUnwrap(model.selectedID)
        model.create(title: "Second"); let second = try XCTUnwrap(model.selectedID)
        model.create(title: "Not in legacy tabs"); let third = try XCTUnwrap(model.selectedID)
        let saved = await model.flush(); XCTAssertTrue(saved)
        defaults.removeObject(forKey: "pinnedBuffers")
        defaults.set([second.uuidString, "bad UUID", UUID().uuidString, first.uuidString, second.uuidString], forKey: "openBuffers")
        await model.store.closeProtectedLibrary()
        let upgrade = AppModel(root: root, defaults: defaults); await upgrade.load()
        XCTAssertEqual(upgrade.pinnedIDs, [second, first]); XCTAssertEqual(upgrade.selectedID, third)
        XCTAssertFalse(upgrade.isPinned(third))
        defaults.set([third.uuidString], forKey: "openBuffers")
        await upgrade.store.closeProtectedLibrary()
        let next = AppModel(root: root, defaults: defaults); await next.load()
        XCTAssertEqual(next.pinnedIDs, [second, first]); _ = await next.flush()
    }
    func testLegacyEmptyTabsRemainEmptyAndMissingActiveFallsBackWithoutPinning() async throws {
        let (model, root, defaults) = fixture(); await model.load()
        let saved = await model.flush(); XCTAssertTrue(saved)
        defaults.removeObject(forKey: "pinnedBuffers"); defaults.set([], forKey: "openBuffers")
        defaults.set(UUID().uuidString, forKey: "activeBuffer")
        await model.store.closeProtectedLibrary()
        let upgrade = AppModel(root: root, defaults: defaults); await upgrade.load()
        XCTAssertTrue(upgrade.pinnedIDs.isEmpty); XCTAssertNotNil(upgrade.current)
        _ = await upgrade.flush()
    }
    func testDeleteRemovesShortcutAndRestoreDoesNotPin() async throws {
        let (model, _, _) = fixture(); await model.load()
        let first = try XCTUnwrap(model.current)
        model.unpin(first.id); model.create(title: "Delete", text: "restore me")
        let deleted = try XCTUnwrap(model.current)
        await model.delete(deleted)
        XCTAssertEqual(model.current?.id, first.id); XCTAssertTrue(model.pinnedIDs.isEmpty)
        XCTAssertEqual(model.buffers.count, 1)
        let trash = try await model.store.deleted()
        await model.restore(try XCTUnwrap(trash.first))
        XCTAssertEqual(model.current?.id, deleted.id); XCTAssertEqual(model.current?.text, "restore me")
        XCTAssertTrue(model.pinnedIDs.isEmpty); XCTAssertEqual(model.buffers.count, 2)
        model.pin(first.id); model.pin(deleted.id); model.select(first.id)
        await model.delete(deleted)
        XCTAssertEqual(model.selectedID, first.id); XCTAssertEqual(model.pinnedIDs, [first.id])
        await model.delete(first)
        XCTAssertEqual(model.current?.title, "Scratch"); XCTAssertEqual(model.pinnedIDs, [try XCTUnwrap(model.selectedID)])
        let saved = await model.flush(); XCTAssertTrue(saved)
    }
    func testDragPayloadContainsOnlyIDAndUsesDedicatedType() throws {
        let id = UUID(), payload = QuickAccessDrag(id: id)
        let data = try JSONEncoder().encode(payload)
        XCTAssertEqual(try JSONDecoder().decode(QuickAccessDrag.self, from: data).id, id)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(object, ["id": id.uuidString])
        XCTAssertEqual(UTType.quickAccessBuffer.identifier, "com.plainthings.mac.quick-access-buffer")
        XCTAssertFalse(UTType.quickAccessBuffer.conforms(to: .text))
    }
}
