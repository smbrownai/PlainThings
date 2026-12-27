import PlainThingsCore
import XCTest

#if os(iOS)
  @testable import PlainThingsPad
#else
  import AppKit
  @testable import PlainThings
#endif

@MainActor final class DriveIntegrationTests: XCTestCase {
  private func makeHost() async throws -> AppModel {
    let id = UUID()
    #if os(iOS)
      let model = Library(testID: id)
      await model.open()
      await model.flush()
    #else
      let path = URL.temporaryDirectory.appendingPathComponent(id.uuidString)
      let model = AppModel(root: path, defaults: UserDefaults(suiteName: id.uuidString)!)
      await model.load()
      _ = await model.flush()
    #endif
    let root = model.store.root
    addTeardownBlock {
      try? FileManager.default.removeItem(at: root)
      UserDefaults(suiteName: id.uuidString)?.removePersistentDomain(forName: id.uuidString)
    }
    return model
  }

  private func edit(_ host: AppModel, id: UUID, text: String) async {
    #if os(iOS)
      host.edit(id, content: true) { $0.text = text }
    #else
      host.textChanged(id, text: text)
    #endif
    _ = await host.flush()
  }

  #if os(macOS)
    func testCopySyncKeyBeforeAndAfterPairing() async throws {
      let host = try await makeHost()
      let board = NSPasteboard.withUniqueName()
      let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer {
        board.releaseGlobally()
        host.drive.disconnect()
        try? FileManager.default.removeItem(at: folder)
      }
      let key = DriveKey()
      try host.copySyncKey(setupCode: key.code, to: board)
      XCTAssertTrue(board.string(forType: .string) == key.code)
      board.clearContents()
      host.drive.connect(to: folder, code: key.code, create: true, host: host)
      await host.drive.waitForCurrentPass()
      host.drive.pause(true)
      try host.copySyncKey(to: board)
      XCTAssertTrue(board.string(forType: .string) == key.code)
      host.isLocked = true
      XCTAssertThrowsError(try host.copySyncKey(to: board))
      host.isLocked = false
      board.clearContents()
      board.setString("newer copy", forType: .string)
      _ = await host.flushForTermination()
      XCTAssertEqual(board.string(forType: .string), "newer copy")
      try host.copySyncKey(to: board)
      _ = await host.flushForTermination()
      XCTAssertNil(board.string(forType: .string))
    }
  #endif

  func testQuickAccessUpgradeAndPinOnlySync() async throws {
    let host = try await makeHost()
    let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
      host.drive.disconnect()
      try? FileManager.default.removeItem(at: folder)
    }
    let key = DriveKey()
    let peer = UUID()
    try DriveSync.connect(folder: folder, key: key, create: true)
    host.create()
    host.create()
    _ = await host.flush()
    let notes = try XCTUnwrap(host.syncableNotes)
    let ids = notes.map(\.id)
    XCTAssertEqual(ids.count, 3)
    let order = [ids[2], ids[0]]
    let legacy = try DriveSync.plan(
      folder: folder, key: key, writer: peer, expected: nil,
      local: notes, deleted: [])
    try DriveSync.publish(legacy, folder: folder, key: key)
    #if os(macOS)
      host.unpin(ids[1])
      host.shiftPin(ids[2], by: -1)
    #endif
    host.drive.connect(to: folder, code: key.code, create: false, host: host)
    await host.drive.waitForCurrentPass()
    XCTAssertNotNil(host.drive.lastCheck, host.drive.status)
    #if os(iOS)
      XCTAssertEqual(host.pins, ids)
      let seed = try DriveSync.plan(
        folder: folder, key: key, writer: peer, expected: legacy.generation,
        local: notes, deleted: [], pins: order, seedPins: true)
    #else
      let seed = try DriveSync.plan(
        folder: folder, key: key, writer: peer, expected: legacy.generation,
        local: notes, deleted: [], pins: ids)
    #endif
    XCTAssertEqual(seed.pins, order)
    XCTAssertTrue(seed.changes.isEmpty)
    try DriveSync.publish(seed, folder: folder, key: key)
    host.drive.sync(host)
    await host.drive.waitForCurrentPass()
    XCTAssertEqual(host.drivePins, order)
    #if os(iOS)
      XCTAssertEqual(host.defaults.stringArray(forKey: "pins"), order.map(\.uuidString))
      host.movePin(ids[0], by: -1)
    #else
      host.shiftPin(ids[0], by: -1)
    #endif
    host.drive.sync(host)
    await host.drive.waitForCurrentPass()
    let moved = try DriveSync.plan(
      folder: folder, key: key, writer: peer, expected: seed.generation,
      local: notes, deleted: [], pins: order)
    XCTAssertEqual(moved.pins, [ids[0], ids[2]])
    try DriveSync.publish(moved, folder: folder, key: key)
    let empty = try DriveSync.plan(
      folder: folder, key: key, writer: peer, expected: moved.generation,
      local: notes, deleted: [], pins: [])
    XCTAssertEqual(empty.pins, [])
    try DriveSync.publish(empty, folder: folder, key: key)
    host.drive.sync(host)
    await host.drive.waitForCurrentPass()
    XCTAssertEqual(host.drivePins, [])
    XCTAssertEqual(host.syncableNotes, notes)
    let idle = try DriveSync.plan(
      folder: folder, key: key, writer: peer, expected: empty.generation,
      local: notes, deleted: [], pins: [])
    XCTAssertFalse(idle.publishes)
  }

  func testDelayedMarkerRetriesBeforePairing() async throws {
    let host = try await makeHost()
    let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
      host.drive.disconnect()
      try? FileManager.default.removeItem(at: folder)
    }
    let key = DriveKey()
    host.drive.connect(to: folder, code: key.code, create: false, host: host)
    for _ in 0..<100 {
      if host.drive.status.contains("Retrying setup") { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(host.drive.connected)
    XCTAssertTrue(host.drive.status.contains("Retrying setup"), host.drive.status)
    host.drive.cancel()
    await host.drive.waitForCurrentPass()
    XCTAssertFalse(host.drive.connected)
    host.drive.connect(to: folder, code: key.code, create: false, host: host)
    for _ in 0..<100 {
      if host.drive.status.contains("Retrying setup") { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(host.drive.running)
    try DriveSync.connect(folder: folder, key: key, create: true)
    await host.drive.waitForCurrentPass()
    XCTAssertNotNil(host.drive.lastCheck, host.drive.status)
    XCTAssertTrue(host.drive.connected)
  }

  func testRejoinPreservesLocalTrash() async throws {
    let a = try await makeHost()
    let b = try await makeHost()
    let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
      a.drive.disconnect()
      b.drive.disconnect()
      try? FileManager.default.removeItem(at: folder)
    }
    let key = DriveKey()
    let first = try XCTUnwrap(a.current)
    await edit(a, id: first.id, text: "kept in trash")
    a.drive.connect(to: folder, code: key.code, create: true, host: a)
    await a.drive.waitForCurrentPass()
    b.drive.connect(to: folder, code: key.code, create: false, host: b)
    await b.drive.waitForCurrentPass()
    b.drive.disconnect()
    let shared = try XCTUnwrap(b.syncableNotes?.first { $0.id == first.id })
    #if os(iOS)
      b.selection = shared.id
      try await b.delete(shared)
    #else
      await b.delete(shared)
    #endif
    b.drive.connect(to: folder, code: key.code, create: false, host: b)
    await b.drive.waitForCurrentPass()
    XCTAssertNotNil(b.drive.lastCheck, b.drive.status)
    XCTAssertEqual(b.syncableNotes?.count, 1)
    let trash = try await b.store.deleted()
    XCTAssertEqual(trash.first?.text, "kept in trash")
  }

  func testPerBufferUploadConfirmation() {
    var progress = BufferSyncProgress()
    var edited = NoteBuffer(text: "first")
    let unchanged = NoteBuffer(text: "second")
    XCTAssertEqual(progress.state(of: edited), .checking)
    var snapshot = [edited.id: DriveStamp(edited), unchanged.id: DriveStamp(unchanged)]
    progress.record(snapshot, delivery: .uploaded)
    XCTAssertEqual(progress.state(of: edited), .synced)
    edited.text += " edit"
    edited.touch(content: true)
    XCTAssertEqual(progress.state(of: edited), .pending)
    snapshot[edited.id] = DriveStamp(edited)
    progress.record(snapshot, delivery: .pending)
    XCTAssertEqual(progress.state(of: edited), .uploading)
    XCTAssertEqual(progress.state(of: unchanged), .synced)
    edited.text += " during upload"
    edited.touch(content: true)
    progress.record(snapshot, delivery: .uploaded)
    XCTAssertEqual(progress.state(of: edited), .pending)
    progress.record(snapshot, delivery: .failed)
    XCTAssertEqual(progress.state(of: edited), .failed)
    snapshot[edited.id] = DriveStamp(edited)
    progress.record(snapshot, delivery: .uploaded)
    XCTAssertEqual(progress.state(of: edited), .synced)
  }

  func testAssistantHeaderOnlyShowsModelForSavedKey() {
    typealias Status = AssistantModelStatus.KeyStatus
    XCTAssertEqual(Status.saved.label(model: "custom-model"), "custom-model")
    XCTAssertEqual(Status.missing.label(model: "default-model"), "No API key · Settings → Connections")
    XCTAssertEqual(Status.unavailable.label(model: "default-model"), "Couldn’t check Keychain")
    XCTAssertTrue(Status.saved.label(model: "  ").contains("Choose a model"))
  }

  func testSidebarOrdersAllVisibleBuffers() throws {
    var a = NoteBuffer(title: "Note 10", text: "éé")
    var b = NoteBuffer(title: "Note 2", text: "abc")
    var c = NoteBuffer(title: "Alpha", text: "abcde")
    a.created = Date(timeIntervalSince1970: 1)
    b.created = Date(timeIntervalSince1970: 2)
    c.created = Date(timeIntervalSince1970: 3)
    a.modified = b.created
    b.modified = c.created
    c.modified = a.created
    let notes = [c, a, b]
    let cases: [(SidebarOrder.Field, [NoteBuffer])] = [
      (.created, [a,b,c]), (.modified, [c,a,b]), (.name, [c,b,a]), (.size, [b,a,c])
    ]
    XCTAssertEqual(SidebarOrder.Field.allCases.map(\.label),
                   ["Date Created", "Date Modified", "Buffer Name", "Buffer Size"])
    for (field, expected) in cases {
      var order = SidebarOrder(field: field)
      XCTAssertEqual(order.rows(notes), expected)
      XCTAssertEqual(SidebarOrder(rawValue: order.rawValue), order)
      order.ascending.toggle()
      XCTAssertEqual(order.rows(notes), Array(expected.reversed()))
      XCTAssertEqual(SidebarOrder(rawValue: order.rawValue), order)
    }
    var saved = try XCTUnwrap(SidebarOrder(rawValue: "modifiedDescending"))
    saved.field = .name
    XCTAssertEqual(saved.rawValue, "nameDescending")
    XCTAssertNil(SidebarOrder(rawValue: "unknownAscending"))
    XCTAssertEqual(EditorWidth.allCases.map(\.label), ["Full", "Medium", "Narrow"])
    XCTAssertEqual(EditorWidth(rawValue: "Three-quarters")?.label, "Medium")
    XCTAssertEqual(EditorWidth(rawValue: "Half")?.label, "Narrow")
  }

  func testDecimalFileSizes() throws {
    let locale = Locale(identifier: "en_US")
    for (bytes, label) in [
      (0, "0B"), (1, "1B"), (999, "999B"), (1_000, "1.0K"),
      (1_024, "1.0K"), (1_050, "1.1K"), (1_500, "1.5K"), (999_999, "1,000.0K"),
      (1_000_000, "1.0M"), (1_250_000, "1.3M"), (1_048_576, "1.0M"),
    ] {
      XCTAssertEqual(BufferCounts.fileSize(bytes, compact: true, locale: locale), label)
    }
    XCTAssertEqual(BufferCounts.fileSize(2_200, locale: locale), "2.2 KB")
    let note = NoteBuffer(text: String(repeating: "é", count: 1_100))
    XCTAssertEqual(note.sidebarDetail, "Plain Text · " + BufferCounts.fileSize(2_200, compact: true))
  }

  func testBufferCounts() throws {
    XCTAssertEqual(try BufferCounts("").summary, "1 line · 0 words · 0 characters")
    XCTAssertEqual(try BufferCounts("a").summary, "1 line · 1 word · 1 character")
    XCTAssertEqual(
      try BufferCounts("Second note").summary, "1 line · 2 words · 11 characters")
    let text = "One, two!\r\nCafe\u{301} 👩🏽‍💻\n"
    let counts = try BufferCounts(text)
    XCTAssertEqual(counts.lines, 3)
    XCTAssertEqual(counts.words, 3)
    XCTAssertEqual(counts.characters, 17)
    XCTAssertEqual(try BufferCounts("a\rb\u{2028}c\n\n").lines, 5)
  }

  func testTwoLibrariesPauseDisconnectAndOfflineEdits() async throws {
    let a = try await makeHost()
    let b = try await makeHost()
    let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
      a.drive.disconnect()
      b.drive.disconnect()
      try? FileManager.default.removeItem(at: folder)
    }
    let key = DriveKey()
    let first = try XCTUnwrap(a.current)
    let second = try XCTUnwrap(b.current)
    await edit(a, id: first.id, text: "from A")
    await edit(b, id: second.id, text: "from B")
    XCTAssertFalse(a.drive.enabled)
    XCTAssertNil(a.drive.bufferState(first))
    a.drive.connect(to: folder, code: key.code, create: true, host: a)
    await a.drive.waitForCurrentPass()
    XCTAssertNotNil(a.drive.lastCheck, a.drive.status)
    b.drive.connect(to: folder, code: key.code, create: false, host: b)
    await b.drive.waitForCurrentPass()
    XCTAssertNotNil(b.drive.lastCheck, b.drive.status)
    XCTAssertEqual(b.syncableNotes?.count, 2, b.drive.status)
    a.drive.sync(a)
    await a.drive.waitForCurrentPass()
    XCTAssertEqual(a.syncableNotes?.count, 2, a.drive.status)
    XCTAssertEqual(a.current?.id, first.id)
    XCTAssertEqual(b.current?.id, second.id)
    let other = try XCTUnwrap(a.syncableNotes?.first { $0.id == second.id })
    let saved = try XCTUnwrap(a.current)
    XCTAssertEqual(a.drive.bufferState(saved), .folder, a.drive.status)
    XCTAssertEqual(a.drive.bufferState(other), .folder)
    var changed = saved
    changed.title += " changed"
    XCTAssertEqual(a.drive.bufferState(changed), .pending)
    changed = saved
    changed.language = .swift
    XCTAssertEqual(a.drive.bufferState(changed), .pending)
    changed = saved
    changed.touch()
    XCTAssertEqual(a.drive.bufferState(changed), .folder)
    b.drive.pause(true)
    XCTAssertEqual(b.drive.bufferState(second), .paused)
    await edit(a, id: first.id, text: "online")
    XCTAssertEqual(a.drive.bufferState(try XCTUnwrap(a.current)), .pending)
    XCTAssertEqual(a.drive.bufferState(other), .folder)
    a.drive.sync(a)
    await a.drive.waitForCurrentPass()
    XCTAssertEqual(a.drive.bufferState(try XCTUnwrap(a.current)), .folder)
    await edit(b, id: first.id, text: "offline")
    b.drive.sync(b)
    await b.drive.waitForCurrentPass()
    XCTAssertEqual(b.syncableNotes?.count, 2)
    b.drive.pause(false)
    b.drive.sync(b)
    await b.drive.waitForCurrentPass()
    a.drive.sync(a)
    await a.drive.waitForCurrentPass()
    let texts = Set(try XCTUnwrap(a.syncableNotes).map(\.text))
    XCTAssertEqual(texts, ["online", "offline", "from B"], a.drive.status)
    let shared = try XCTUnwrap(a.syncableNotes?.first { $0.id == second.id })
    #if os(iOS)
      a.selection = shared.id
      try await a.delete(shared)
    #else
      await a.delete(shared)
    #endif
    a.drive.sync(a)
    await a.drive.waitForCurrentPass()
    b.drive.sync(b)
    await b.drive.waitForCurrentPass()
    let removed = try await b.store.deleted()
    XCTAssertEqual(removed.first?.text, "from B", b.drive.status)
    XCTAssertEqual(b.syncableNotes?.count, 2)
    b.drive.disconnect()
    XCTAssertFalse(b.drive.connected)
    XCTAssertNil(b.drive.bufferState(first))
    await edit(a, id: first.id, text: "local only")
    let stored = try await b.store.load()
    XCTAssertEqual(Set(stored.buffers.map(\.text)), ["offline", "online"])
  }
}
