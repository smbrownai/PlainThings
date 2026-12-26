import Foundation
import XCTest

@testable import PlainThingsCore

final class DriveSyncTests: XCTestCase {
  private var folder: URL!
  private var key: DriveKey!
  private let a = UUID(), b = UUID()
  private var generations = [UUID: UUID]()
  override func setUpWithError() throws {
    folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    key = DriveKey()
    try DriveSync.connect(folder: folder, key: key, create: true)
  }
  override func tearDownWithError() throws {
    if let folder { try FileManager.default.removeItem(at: folder) }
  }

  @discardableResult private func pass(
    _ writer: UUID, _ local: inout [NoteBuffer], deleted: Set<UUID> = []
  ) throws -> DrivePlan {
    let plan = try DriveSync.plan(
      folder: folder, key: key, writer: writer, expected: generations[writer], local: local,
      deleted: deleted)
    for change in plan.changes {
      let previous = local.first { $0.id == change.id }
      local.removeAll { $0.id == change.id }
      if change.content != nil { local.append(try change.updated(previous)) }
    }
    try DriveSync.publish(plan, folder: folder, key: key)
    generations[writer] = plan.generation
    return plan
  }

  func testDownloadStateProtectsMutableSnapshots() {
    for marker in [true, false] {
      XCTAssertTrue(DriveSync.needsDownload(.notDownloaded, marker: marker))
      XCTAssertFalse(DriveSync.needsDownload(.current, marker: marker))
      XCTAssertFalse(DriveSync.needsDownload(nil, marker: marker))
    }
    XCTAssertFalse(DriveSync.needsDownload(.downloaded, marker: true))
    XCTAssertTrue(DriveSync.needsDownload(.downloaded, marker: false))
  }

  func testUnionIsolationRoundTripAndIdle() throws {
    var mac = [
      NoteBuffer(title: "Marker-title-Mac", text: "very secret Mac text", language: .markdown)
    ]
    mac[0].messages = [
      .init(role: "user", text: "private conversation", provider: .claude, model: "local")
    ]
    mac[0].remote = .init(kind: .gist, path: "secret.md", gistID: "abc", version: "abc")
    var pad = [NoteBuffer(title: "iPad", text: "independent")]
    try pass(a, &mac)
    try DriveSync.connect(folder: folder, key: DriveKey(code: key.code), create: false)
    try pass(b, &pad)
    XCTAssertEqual(pad.count, 2)
    XCTAssertNil(pad[1].remote)
    XCTAssertTrue(pad[1].messages.isEmpty)
    try pass(a, &mac)
    XCTAssertEqual(mac.count, 2)
    pad[1].title = "new"
    pad[1].language = .swift
    pad[1].text = "🇫🇷"
    try pass(b, &pad)
    try pass(a, &mac)
    let edited = try XCTUnwrap(mac.first { $0.id == pad[1].id })
    XCTAssertEqual(VersionContent(edited), VersionContent(pad[1]))
    XCTAssertEqual(edited.messages.first?.text, "private conversation")
    XCTAssertEqual(edited.remote?.path, "secret.md")
    XCTAssertFalse(try pass(a, &mac).publishes)
    XCTAssertFalse(try pass(b, &pad).publishes)
    for file in try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    {
      let raw = try Data(contentsOf: file)
      XCTAssertTrue(LibraryCipher.isEncrypted(raw))
      for text in ["very secret Mac text", "Marker-title-Mac", "private conversation", key.code] {
        XCTAssertNil(raw.range(of: Data(text.utf8)))
      }
    }
  }

  func testOfflineDivergenceAndConflictConverge() throws {
    var mac = [NoteBuffer(text: "base")]
    var pad = [NoteBuffer]()
    try pass(a, &mac)
    try pass(b, &pad)
    mac[0].text = "Mac changes"
    pad[0].text = "iPad changes"
    try pass(a, &mac)
    XCTAssertEqual(try pass(b, &pad).conflicts, 1)
    try pass(a, &mac)
    XCTAssertEqual(Set(mac.map(\.id)), Set(pad.map(\.id)))
    XCTAssertEqual(Set(mac.map(\.text)), ["Mac changes", "iPad changes"])
    XCTAssertFalse(try pass(b, &pad).publishes)
    XCTAssertFalse(try pass(a, &mac).publishes)
  }

  func testDeletionRestorationAndConcurrentEdit() throws {
    let note = NoteBuffer(text: "base")
    var mac = [note]
    var pad = [NoteBuffer]()
    try pass(a, &mac)
    try pass(b, &pad)
    mac = []
    try pass(a, &mac, deleted: [note.id])
    try pass(b, &pad)
    XCTAssertTrue(pad.isEmpty)
    pad = [note]
    try pass(b, &pad)
    try pass(a, &mac, deleted: [note.id])
    XCTAssertEqual(mac.first?.text, note.text)
    mac = []
    pad[0].text = "keep"
    try pass(a, &mac, deleted: [note.id])
    try pass(b, &pad)
    try pass(a, &mac, deleted: [note.id])
    XCTAssertEqual(mac.first?.text, "keep")
  }

  func testWrongKeyCorruptionMissingFileAndStaleCommit() throws {
    XCTAssertThrowsError(try DriveSync.connect(folder: folder, key: DriveKey(), create: false))
    XCTAssertThrowsError(try DriveSync.connect(folder: folder, key: key, create: true))
    var local = [NoteBuffer(text: "original")]
    let original = try pass(a, &local)
    local[0].text = "new"
    let stale = try DriveSync.plan(
      folder: folder, key: key, writer: a, expected: original.generation, local: local, deleted: [])
    try pass(a, &local)
    XCTAssertThrowsError(try DriveSync.publish(stale, folder: folder, key: key))
    let url = folder.appendingPathComponent(a.uuidString + ".ptdevice")
    let bytes = try Data(contentsOf: url)
    var damaged = bytes
    damaged[damaged.count - 1] ^= 1
    try damaged.write(to: url)
    XCTAssertThrowsError(try pass(b, &local))
    XCTAssertEqual(try Data(contentsOf: url), damaged)
    try FileManager.default.removeItem(at: url)
    XCTAssertThrowsError(try pass(a, &local))
    XCTAssertEqual(local.first?.text, "new")
  }

  func testInterruptedReceiptAndReplayedSnapshot() throws {
    let note = NoteBuffer(text: "first")
    let start = try DriveSync.plan(
      folder: folder, key: key, writer: a, expected: nil, local: [note], deleted: [])
    try DriveSync.publish(start, folder: folder, key: key)
    let retry = try DriveSync.plan(
      folder: folder, key: key, writer: a, expected: nil, inFlight: start.generation, local: [note],
      deleted: [])
    XCTAssertFalse(retry.publishes)
    XCTAssertEqual(retry.generation, start.generation)
    XCTAssertThrowsError(
      try DriveSync.plan(
        folder: folder, key: key, writer: a, expected: nil, inFlight: UUID(), local: [note],
        deleted: []))
  }

  func testConcurrentFirstPublishAndSameTitle() throws {
    let first = NoteBuffer(title: "Shared name", text: "1")
    let second = NoteBuffer(title: "Shared name", text: "2")
    var mac = [first]
    var pad = [second]
    let x = try DriveSync.plan(
      folder: folder, key: key, writer: a, expected: nil, local: mac, deleted: [])
    let y = try DriveSync.plan(
      folder: folder, key: key, writer: b, expected: nil, local: pad, deleted: [])
    try DriveSync.publish(x, folder: folder, key: key)
    try DriveSync.publish(y, folder: folder, key: key)
    generations[a] = x.generation
    generations[b] = y.generation
    try pass(a, &mac)
    try pass(b, &pad)
    XCTAssertEqual(Set(mac.map(\.id)), [first.id, second.id])
    XCTAssertEqual(Set(pad.map(\.id)), [first.id, second.id])
  }

  #if os(macOS)
    func testReadEncryptedIPadResponse() throws {
      let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures/DriveSync")
      let first = try JSONDecoder().decode(
        [String: String].self, from: Data(contentsOf: base.appendingPathComponent("mac.json")))
      let result = try JSONDecoder().decode(
        [String: Data].self, from: Data(contentsOf: base.appendingPathComponent("ipad.json")))
      let root = folder.appendingPathComponent("fixture")
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      for (name, blob) in result {
        guard name == (name as NSString).lastPathComponent,
          name.hasSuffix(".ptdevice") || name == "PlainThings.ptsync"
        else { throw PlainError("Unexpected test fixture.") }
        try blob.write(to: root.appendingPathComponent(name))
      }
      let sync = try DriveSync.plan(
        folder: root, key: DriveKey(code: XCTUnwrap(first["testKey"])), writer: UUID(),
        expected: nil, local: [], deleted: [])
      let edited = try XCTUnwrap(sync.changes.first { $0.content?.title == "Mac test" })
      XCTAssertEqual(edited.content?.text, "From iPad · café 🖊️")
    }
  #endif
}
