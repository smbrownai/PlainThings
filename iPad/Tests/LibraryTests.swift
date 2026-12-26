import CryptoKit
import Observation
import PlainThingsCore
import XCTest
import UIKit

@testable import PlainThingsPad

@MainActor private final class RotationKeys: LibraryKeyProvider {
  var authenticationAvailable = true
  var denyRemoval = true
  var denyAuthentication = false
  var entries: [UUID: SymmetricKey] = [:]
  var attempts = 0
  func cancel() {}
  func prepare(key: SymmetricKey, protection: LibraryProtection, requireAuthentication: Bool) async throws -> LibraryProtection {
    var value = protection
    value.keyID = UUID()
    value.requiresAuthentication = requireAuthentication
    value.keyWrappingPublicKey = requireAuthentication ? Data([1]) : nil
    value.wrappedLibraryKey = requireAuthentication ? Data([2]) : nil
    try value.authenticate(with: key)
    entries[value.keyID] = key
    return value
  }
  func read(_ protection: LibraryProtection) async throws -> SymmetricKey {
    guard !(denyAuthentication && protection.requiresAuthentication), let key = entries[protection.keyID] else {
      throw PlainError("Device authentication denied")
    }
    try protection.validate(with: key)
    return key
  }
  func remove(_ protection: LibraryProtection) throws {
    attempts += 1
    if denyRemoval { throw PlainError("Synthetic cleanup failure") }
    entries[protection.keyID] = nil
  }
}

@MainActor final class LibraryTests: XCTestCase {
  func testSearchRevisionTracksSearchableEdits() async throws {
    let library = Library(testID: UUID())
    await library.open()
    let id = try XCTUnwrap(library.current?.id)
    let start = library.searchRevision
    library.edit(id) { $0.language = .swift }
    XCTAssertEqual(library.searchRevision, start)
    library.edit(id) { $0.title = "Changed title" }
    library.edit(id) { $0.setHashtags(["work"]) }
    library.edit(id, content: true) { $0.text = "Budget" }
    XCTAssertEqual(library.searchRevision, start + 3)
    let ids = try await BufferFilter("#work budget").matchingIDs(in: library.notes)
    XCTAssertEqual(ids, [id])
    await library.flush()
  }

  func testEditorRestylesOnlyForContentLanguageAndAppearance() async throws {
    let view = PairTextView(frame: .zero, textContainer: nil)
    var note = NoteBuffer(text: "let x = 1")
    let sessions = EditorSessions()
    func editor() -> PadEditor {
      PadEditor(sessions: sessions, note: note, theme: .system, pairs: false, quotes: false,
                block: false, underline: false, wrap: true, font: .systemFont(ofSize: 15)) { _, _ in }
    }
    let coordinator = editor().makeCoordinator()
    func update(recolor: Bool = false) {
      coordinator.updateHighlight(view, editor: editor(), palette: nil, recolor: recolor)
    }
    view.text = note.text
    update()
    let initial = try XCTUnwrap(coordinator.work)
    note.title = "New title"
    note.setHashtags(["project"])
    note.touch()
    update()
    XCTAssertEqual(coordinator.work, initial)
    XCTAssertFalse(initial.isCancelled)
    await initial.value
    note.text += "0"
    note.touch(content: true)
    view.insertText("0")
    update()
    XCTAssertNil(coordinator.work)
    note.language = .swift
    update()
    let syntax = try XCTUnwrap(coordinator.work)
    await syntax.value
    note.text = String(repeating: "x", count: SyntaxHighlighter.maximumHighlightBytes + 1)
    note.touch(content: true)
    view.text = note.text
    update()
    let reset = try XCTUnwrap(coordinator.work)
    XCTAssertNotEqual(reset, syntax)
    note.text += "x"
    note.touch(content: true)
    view.text = note.text
    update()
    XCTAssertTrue(reset.isCancelled)
    let replacement = try XCTUnwrap(coordinator.work)
    await replacement.value
    note.text += "x"
    note.touch(content: true)
    view.insertText("x")
    update()
    XCTAssertNil(coordinator.work)
    update(recolor: true)
    XCTAssertNotNil(coordinator.work)
    coordinator.work?.cancel()
    note.text = "let x = 1"
    note.touch(content: true)
    view.text = note.text
    update()
    let resumed = try XCTUnwrap(coordinator.work)
    await resumed.value
    XCTAssertEqual(view.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, .systemPurple)
  }

  func testPrivateKeyClipboardPolicy() {
    let now = Date()
    let options = Library.keyCopyOptions(now: now)
    XCTAssertEqual(options[.localOnly] as? Bool, true)
    XCTAssertEqual(options[.expirationDate] as? Date, now.addingTimeInterval(60))
  }

  func testMarkdownLinkPolicy() throws {
    for scheme in ["https", "HTTP", "mailto", "file", "custom", "javascript", "data"] {
      let url = try XCTUnwrap(URL(string: scheme + ":example"))
      XCTAssertEqual(allowsMarkdownLink(url), ["https", "HTTP", "mailto"].contains(scheme))
    }
  }

  func testProtectionCleanupKeepsCommittedKeyAndBlocksPendingChanges() async throws {
    let library = Library(testID: UUID())
    await library.open()
    await library.flush()
    try await library.encrypt(LibraryRecoveryKey(), authenticate: false)
    let active = try XCTUnwrap(library.header)
    defer { try? library.keys.remove(active) }
    let key = try await library.keys.read(active)
    let staged = try await library.keys.prepare(key: key, protection: active, requireAuthentication: false)
    defer { try? library.keys.remove(staged) }
    try await library.removeUncommittedKey(staged)
    XCTAssertTrue(try Keychain.read(account: staged.keychainAccount).isEmpty)
    try await library.removeUncommittedKey(active)
    _ = try await library.keys.read(active)
    XCTAssertNoThrow(try library.checkKeyCleanup())
    library.header?.retiringKeyIDs = [staged.keyID]
    XCTAssertThrowsError(try library.checkKeyCleanup())
    do {
      try await library.reprotect(key, old: active, authenticate: false, recovering: false)
      XCTFail("Changed protection with cleanup pending")
    } catch {}
    XCTAssertEqual(library.header?.keyID, active.keyID)
  }

  func testBlockInsertionSelectionAndUndo() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let view = PairTextView(frame: CGRect(x: 0, y: 0, width: 380, height: 500), textContainer: nil)
    window.addSubview(view)
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    view.text = "🌍 first\nlast"
    view.blocks.set([8])
    view.selectedRange = NSRange(location: 2, length: 0)
    view.newBlock()
    XCTAssertEqual(view.text, "🌍 first\n\nlast")
    XCTAssertEqual(view.selectedRange, NSRange(location: 9, length: 0))
    XCTAssertEqual(view.blocks.breaks, [8, 9])
    let undo = try XCTUnwrap(view.undoManager)
    undo.undo()
    XCTAssertEqual(view.text, "🌍 first\nlast")
    XCTAssertEqual(view.blocks.breaks, [8])
    undo.redo()
    XCTAssertEqual(view.blocks.breaks, [8, 9])
    view.selectedRange = NSRange(location: 10, length: 0)
    view.selectAll(nil)
    XCTAssertEqual(view.selectedRange, NSRange(location: 10, length: 4))
    view.selectAll(nil)
    XCTAssertEqual(view.selectedRange.length, view.text.utf16.count)
  }

  func testLineNumbersForWrappedAndEmptyLines() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let view = PairTextView(frame: CGRect(x: 0, y: 0, width: 380, height: 500), textContainer: nil)
    window.addSubview(view)
    let font = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
    view.font = font
    let source = String(repeating: "wrapped text ", count: 10) + "\n\nthree\n"
    view.text = source
    view.configureNumbers(true, font: font, palette: nil, highContrast: false)
    view.selectedRange = NSRange(location: view.textStorage.length, length: 0)
    view.layoutIfNeeded()
    let numbers = try XCTUnwrap(view.numbers)
    let rows = numbers.visibleRows()
    XCTAssertEqual(rows.map(\.number), [1, 2, 3, 4])
    XCTAssertEqual(rows.filter(\.current).map(\.number), [4])
    let firstBreak = (source as NSString).range(of: "\n").location
    view.blocks.set([firstBreak, source.utf16.count - 1])
    let storage = view.textStorage
    view.blocks.applySpacing(to: storage)
    let spaced = numbers.visibleRows()
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(spaced.last).middle - (try XCTUnwrap(rows.last)).middle, EditorBlocks.gap - 1)
    XCTAssertEqual(numbers.visibleRows().map(\.number), [1, 1, 2, 1])
    XCTAssertEqual(numbers.visibleRows().filter(\.current).map(\.number), [1])
    view.blocks.set([])
    view.blocks.applySpacing(to: storage)
    if rows.count == 4 { XCTAssertGreaterThan(rows[1].middle - rows[0].middle, rows[2].middle - rows[1].middle) }
    XCTAssertGreaterThanOrEqual(view.textContainerInset.left, numbers.gutterWidth)
    view.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "first\n")
    XCTAssertEqual(numbers.index.starts.count, 5)
    view.setWrapping(false)
    view.layoutIfNeeded()
    view.contentOffset.x = 60
    view.layoutIfNeeded()
    XCTAssertEqual(numbers.frame.minX, view.bounds.minX)
    view.configureNumbers(false, font: font, palette: nil, highContrast: false)
    view.layoutIfNeeded()
    XCTAssertNil(view.numbers)
    XCTAssertEqual(view.text, "first\n" + source)
  }

  func testMonospacedFontChoices() throws {
    EditorFont.refresh()
    let choices = EditorFontChoice.choices
    XCTAssertEqual(choices.prefix(2).map(\.title), ["JetBrains Mono", "Source Code Pro"])
    XCTAssertEqual(Set(choices.map(\.title)).count, choices.count)
    XCTAssertEqual(EditorFontChoice.saved(nil), .jetBrainsMono)
    XCTAssertEqual(EditorFontChoice.saved("missing font"), .jetBrainsMono)
    XCTAssertEqual(EditorFontChoice.saved("System Mono"), .system)
    for choice in choices {
      XCTAssertEqual(EditorFontChoice.saved(choice.title), choice)
      XCTAssertEqual(EditorFontChoice.saved(choice.rawValue), choice)
      let font = EditorFont.font(size: 17, choice: choice)
      if choice != .system { XCTAssertEqual(font.fontName, choice.rawValue) }
      XCTAssertEqual(("iiii" as NSString).size(withAttributes: [.font: font]).width,
                     ("WWWW" as NSString).size(withAttributes: [.font: font]).width, accuracy: 0.1)
    }
    for family in UIFont.familyNames where !family.hasPrefix(".") {
      let fonts = UIFont.fontNames(forFamilyName: family).compactMap { UIFont(name: $0, size: 14) }
      if fonts.contains(where: { $0.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) }) {
        XCTAssertTrue(choices.contains { $0.title == family }, family)
      }
    }
  }

  func testTextWidthUsesWindowAndKeepsFullScrollArea() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let view = PairTextView(frame: .zero, textContainer: nil)
    window.addSubview(view)
    let original = String(repeating: "A long line of text. ", count: 20)
    view.text = original
    let range = NSRange(location: 2, length: 4)
    view.selectedRange = range
    XCTAssertEqual(view.editorWidth, .full)
    let padding = view.textContainer.lineFragmentPadding
    for (choice, fraction) in [(EditorWidth.threeQuarters, 0.75), (.half, 0.5), (.full, 1.0)] {
      view.editorWidth = choice
      for width in [window.bounds.width, window.bounds.width - 100, 360.0] {
        view.frame = CGRect(x: 0, y: 0, width: width, height: 500)
        view.layoutIfNeeded()
        let inset = view.textContainerInset
        XCTAssertEqual(inset.left, inset.right)
        let expected = min(width - 2 * (19 + padding), window.bounds.width * fraction)
        XCTAssertEqual(width - 2 * (padding + inset.left), expected, accuracy: 0.5)
        XCTAssertEqual(view.verticalScrollIndicatorInsets.right, 0)
        XCTAssertEqual(view.bounds.width, width)
        XCTAssertEqual(view.selectedRange, range)
        XCTAssertEqual(view.text, original)
      }
    }
  }

  func testWrappingPreservesTextAndSelection() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let view = PairTextView(frame: CGRect(x: 0, y: 0, width: 340, height: 200), textContainer: nil)
    window.addSubview(view)
    let text = String(repeating: "word ", count: 80)
    view.text = text
    let range = NSRange(location: 5, length: 4)
    view.selectedRange = range
    view.layoutIfNeeded()
    let start = view.caretRect(for: view.beginningOfDocument)
    view.setWrapping(false)
    view.layoutIfNeeded()
    let end = view.caretRect(for: view.endOfDocument)
    XCTAssertEqual(end.minY, start.minY, accuracy: 1)
    XCTAssertGreaterThan(end.minX, view.bounds.width)
    XCTAssertGreaterThanOrEqual(view.contentSize.width, end.minX,
      "Bounds \(String(describing: view.textLayoutManager?.usageBoundsForTextContainer))")
    view.setWrapping(true)
    view.layoutIfNeeded()
    XCTAssertGreaterThan(view.caretRect(for: view.endOfDocument).minY, start.minY)
    XCTAssertEqual(view.contentOffset.x, 0)
    XCTAssertEqual(view.selectedRange, range)
    XCTAssertEqual(view.text, text)
  }

  func testRotationWithFailedRetirement() async throws {
    let keys = RotationKeys()
    let library = Library(testID: UUID(), keys: keys)
    await library.open()
    let id = try XCTUnwrap(library.selection)
    library.edit(id, content: true) { $0.text = "saved text" }
    await library.flush()
    let recovery = LibraryRecoveryKey()
    try await library.encrypt(recovery, authenticate: true)
    let first = try XCTUnwrap(library.header)
    let old = try XCTUnwrap(keys.entries[first.keyID])
    try await library.store.configureVersionHistory(.init(enabled: true))
    let saved = try await library.store.checkpoint(XCTUnwrap(library.current), label: "Before", reason: .saved)
    library.edit(id, content: true) { $0.text = "live text" }
    await library.lock()
    await library.open(recovery: recovery.text)
    XCTAssertTrue(library.ready)
    XCTAssertEqual(library.header?.retiringKeyIDs, [first.keyID])
    await library.lock()
    keys.denyAuthentication = true
    await library.open(unlock: true)
    XCTAssertTrue(library.locked)
    XCTAssertTrue(library.notes.isEmpty)
    keys.denyAuthentication = false
    await library.open(unlock: true)
    XCTAssertEqual(library.current?.text, "live text")
    XCTAssertEqual(keys.attempts, 1)
    do {
      try await library.rotateLibraryKey(recoveryText: LibraryRecoveryKey().text)
      XCTFail("Accepted wrong recovery key")
    } catch {}
    XCTAssertEqual(keys.entries.count, 2)
    library.run { try await library.rotateLibraryKey(recoveryText: recovery.text) }
    await library.work?.value
    let rotated = try XCTUnwrap(library.header)
    XCTAssertNil(rotated.retiringKeyIDs, library.notice ?? "")
    XCTAssertTrue(rotated.requiresAuthentication)
    XCTAssertEqual(keys.attempts, 1)
    XCTAssertEqual(keys.entries[first.keyID], old)
    let fresh = try recovery.unwrap(rotated)
    XCTAssertNotEqual(old, fresh)
    XCTAssertThrowsError(try rotated.validate(with: old))
    let path = "Buffers/\(id.uuidString).json"
    let bytes = try Data(contentsOf: library.store.root.appending(path: path))
    XCTAssertThrowsError(try LibraryCipher.open(bytes, key: old, libraryID: first.libraryID, path: path))
    await library.lock()
    await library.open(unlock: true)
    XCTAssertEqual(library.current?.text, "live text")
    let versions = try await library.store.versions(id)
    let record = try XCTUnwrap(versions.first { $0.id == saved?.id })
    let content = try await library.store.versionContent(record)
    XCTAssertEqual(content.text, "saved text")
    await library.lock()
    await library.open(recovery: recovery.text)
    XCTAssertEqual(library.current?.text, "live text")
  }

  func testExplicitCleanupRetry() async throws {
    let keys = RotationKeys()
    let library = Library(testID: UUID(), keys: keys)
    await library.open()
    await library.flush()
    let recovery = LibraryRecoveryKey()
    try await library.encrypt(recovery, authenticate: false)
    await library.lock()
    await library.open(recovery: recovery.text)
    await library.lock()
    await library.open(recovery: recovery.text)
    XCTAssertEqual(library.header?.retiringKeyIDs?.count, 2)
    XCTAssertEqual(keys.attempts, 1)
    keys.denyRemoval = false
    try await library.retryKeyCleanup()
    XCTAssertNil(library.header?.retiringKeyIDs)
    XCTAssertEqual(keys.entries.count, 1)
    XCTAssertTrue(library.ready)
  }

  func testEncryptedLifecycle() async throws {
    let library = Library(testID: UUID())
    await library.open()
    let note = try XCTUnwrap(library.current)
    library.edit(note.id, content: true) { $0.text = "private test string" }
    await library.flush()
    let rescue = LibraryRecoveryKey()
    try await library.encrypt(rescue, authenticate: false)
    let header = try XCTUnwrap(library.header)
    defer { try? library.keys.remove(header) }
    try await library.store.configureVersionHistory(.init(enabled: true))
    library.history = try await library.store.versionHistoryState()
    let saved = try await library.store.checkpoint(
      XCTUnwrap(library.current), label: "Original", reason: .saved)
    library.edit(note.id, content: true) { $0.text = "last edit" }
    await library.lock()
    XCTAssertTrue(library.locked)
    XCTAssertTrue(library.notes.isEmpty)
    XCTAssertTrue(library.sessions.views.isEmpty)
    let file = library.store.root.appending(path: "Buffers/\(note.id.uuidString).json")
    XCTAssertTrue(LibraryCipher.isEncrypted(try Data(contentsOf: file)))
    await library.open(unlock: true)
    XCTAssertEqual(library.current?.text, "last edit", library.notice ?? "")
    let previous = try await library.store.versionContent(XCTUnwrap(saved))
    XCTAssertEqual(previous.text, "private test string")
    try await library.replace(
      XCTUnwrap(library.current), text: previous.text, reason: .beforeRestore, metadata: previous)
    try await library.delete(XCTUnwrap(library.current))
    let trash = try await library.store.deleted()
    XCTAssertEqual(trash.first?.text, previous.text)
    library.add(try await library.store.restore(XCTUnwrap(trash.first)).buffer)
    await library.lock()
    try library.keys.remove(header)
    await library.open(recovery: LibraryRecoveryKey().text)
    XCTAssertTrue(library.locked)
    await library.open(recovery: rescue.text)
    let updated = try XCTUnwrap(library.header)
    defer { try? library.keys.remove(updated) }
    XCTAssertNotEqual(header.keyID, updated.keyID)
    XCTAssertEqual(library.current?.text, previous.text, library.notice ?? "")
    try await library.store.deleteAllVersions()
    try await library.store.disableEncryption()
    XCTAssertFalse(LibraryCipher.isEncrypted(try Data(contentsOf: file)))
  }

  func testCurrentBlockPromptIncludesOnlyTheActiveBlock() throws {
    let note = NoteBuffer(text: "🌍\ninside\nnext\n", blockBreaks: [2, 9, 14])
    func prompt(at offset: Int, in buffer: NoteBuffer) throws -> String {
      try Library.prompt(note: buffer, provider: .apple, model: "test", instruction: "Review",
        selection: NSRange(location: offset, length: 0), context: .block, transform: false).0.text
    }
    let middle = try prompt(at: 5, in: note)
    XCTAssertTrue(middle.hasSuffix("<buffer-text>\ninside\n</buffer-text>"))
    XCTAssertFalse(middle.contains("🌍"))
    XCTAssertFalse(middle.contains("next"))
    XCTAssertEqual(try prompt(at: 15, in: note), "Review")
    XCTAssertTrue(try prompt(at: 1, in: NoteBuffer(text: "whole")).contains("\nwhole\n"))
  }

  func testStreamingAndStaleEdits() async throws {
    let library = Library(testID: UUID())
    await library.open()
    let source = NoteBuffer(text: "one two")
    library.add(source)
    let request = try Library.prompt(
      note: source, provider: .claude, model: "mock", instruction: "Edit",
      selection: NSRange(location: 4, length: 3), context: .none, transform: true)
    XCTAssertFalse(request.0.text.contains("one "))
    XCTAssertTrue(request.0.text.contains("two"))
    let stream = AIStream { c in
      c.yield(.text("old"))
      c.yield(.snapshot("new"))
      c.yield(.text("!"))
      c.yield(.completed)
      c.finish()
    }
    try await library.consume(stream, note: source, request: request)
    let reply = try XCTUnwrap(library.current?.messages.last)
    XCTAssertTrue(reply.complete)
    XCTAssertEqual(reply.text, "new!")
    let snap = try XCTUnwrap(reply.source)
    XCTAssertEqual(
      try Library.ApplyAction.selection.edit(reply, source: snap, in: source).text, "one new!")
    library.edit(source.id, content: true) { $0.text = "modified" }
    let changed = try XCTUnwrap(library.current)
    XCTAssertThrowsError(try Library.ApplyAction.selection.edit(reply, source: snap, in: changed))
    let block = try Library.ApplyAction.newBlock.edit(reply, source: snap, in: changed)
    try await library.replace(changed, text: block.text, reason: .beforeAI, blockBreaks: block.blockBreaks)
    let withBlock = try XCTUnwrap(library.current)
    XCTAssertEqual(withBlock.blockBreaks, [8])
    let appended = try Library.ApplyAction.append.edit(reply, source: snap, in: withBlock)
    try await library.replace(withBlock, text: appended.text, reason: .beforeAI, blockBreaks: appended.blockBreaks)
    XCTAssertEqual(library.current?.blockBreaks, [8])
    XCTAssertEqual(library.current?.text, "modified\nnew!\nnew!")
    try await library.clearChat(XCTUnwrap(library.current))
    let load = try await library.store.load()
    XCTAssertTrue(load.buffers.allSatisfy { $0.messages.isEmpty })
  }

  func testCancellationReachesRunningPreview() async throws {
    let (started, signal) = AsyncStream<Void>.makeStream()
    let gate = DispatchSemaphore(value: 0)
    let preview = Task {
      try await workspaceResult {
        signal.yield()
        guard gate.wait(timeout: .now() + 5) == .success else { throw PlainError("Timed out") }
        XCTAssertTrue(Task.isCancelled)
        return MarkdownDocument.parse("# Old preview")
      }
    }
    for await _ in started { break }
    preview.cancel()
    gate.signal()
    do {
      _ = try await preview.value
      XCTFail("Cancelled preview returned a result")
    } catch is CancellationError {}
  }

  func testDismissedComparisonRejectsFinishedDiff() async throws {
    let library = Library(testID: UUID())
    await library.open()
    library.panel = .versions
    let (finished, signal) = AsyncStream<Void>.makeStream()
    let gate = DispatchSemaphore(value: 0)
    let comparison = Task {
      try await workspaceResult(whileCurrent: { library.panel == .versions }) {
        let diff = VersionComparison.unified(old: "before", new: "after")
        signal.yield()
        guard gate.wait(timeout: .now() + 5) == .success else { throw PlainError("Timed out") }
        return diff
      }
    }
    for await _ in finished { break }
    library.panel = nil
    gate.signal()
    do {
      _ = try await comparison.value
      XCTFail("Comparison returned a result for a closed panel")
    } catch is CancellationError {}
  }

  func testCancelledImportKeepsCompletedFileAndSkipsNextError() async throws {
    let library = Library(testID: UUID())
    await library.open()
    await library.flush()
    let base = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "WordImport", withExtension: nil))
    let first = base.appending(path: "expected.txt")
    let count = library.notes.count
    // Cancel at the first insertion, before the next file is read.
    withObservationTracking {
      _ = library.notes.count
    } onChange: {
      MainActor.assumeIsolated { library.work?.cancel() }
    }
    library.importFiles([first, base.appending(path: "missing.txt")])
    let work = try XCTUnwrap(library.work)
    await work.value
    XCTAssertTrue(work.isCancelled)
    XCTAssertFalse(library.busy)
    XCTAssertEqual(library.notes.count, count + 1)
    XCTAssertEqual(library.current?.text, try String(contentsOf: first, encoding: .utf8))
    XCTAssertNil(library.notice)
    await library.flush()
  }

  func testSupersededJSONDoesNotReportAnOldError() async throws {
    let library = Library(testID: UUID())
    await library.open()
    let note = NoteBuffer(text: "[", language: .json)
    library.add(note)
    library.formatJSON(note)
    library.edit(note.id, content: true) { $0.text = "[42]" }
    await library.work?.value
    XCTAssertEqual(library.current?.text, "[42]")
    XCTAssertNil(library.notice)
    XCTAssertFalse(library.busy)
    library.edit(note.id, content: true) { $0.text = "[" }
    library.formatJSON(try XCTUnwrap(library.current))
    await library.work?.value
    XCTAssertNotNil(library.notice)
  }

  func testFilesAndJSON() async throws {
    let base = try XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "WordImport", withExtension: nil))
    let expected = try String(contentsOf: base.appending(path: "expected.txt"), encoding: .utf8)
    let library = Library(testID: UUID())
    await library.open()
    library.importFiles([base.appending(path: "body.docx")])
    await library.work?.value
    XCTAssertEqual(library.current?.text, expected)
    XCTAssertThrowsError(try DocumentImport.read(base.appending(path: "macro.docx")))
    let note = NoteBuffer(text: #"{"test":12345678901234567890}"#, language: .json)
    library.add(note)
    library.formatJSON(note)
    await library.work?.value
    XCTAssertEqual(library.current?.text, try JSONFormatter.format(note.text))
    let exported = TextExport(text: expected)
    XCTAssertEqual(exported.text, expected)
  }
}

extension LibraryTests {
  func testMacSnapshotRoundTrip() async throws {
    // Fixed synthetic fixture from the Mac build. Never use a real key in this fixture.
    let fixture = try XCTUnwrap(
      Bundle(for: Self.self).url(
        forResource: "mac", withExtension: "json", subdirectory: "DriveSync"))
    var files = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: fixture))
    let key = try XCTUnwrap(files.removeValue(forKey: "testKey"))
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for (name, encoded) in files {
      guard name == (name as NSString).lastPathComponent,
        name.hasSuffix(".ptdevice") || name == "PlainThings.ptsync"
      else { throw PlainError("Unexpected test fixture.") }
      try XCTUnwrap(Data(base64Encoded: encoded)).write(to: root.appendingPathComponent(name))
    }
    let library = Library(testID: UUID())
    await library.open()
    await library.flush()
    let rescue = LibraryRecoveryKey()
    try await library.encrypt(rescue, authenticate: false)
    let header = try XCTUnwrap(library.header)
    defer {
      library.drive.disconnect()
      try? library.keys.remove(header)
    }
    library.drive.connect(to: root, code: key, create: false, host: library)
    await library.drive.waitForCurrentPass()
    let imported = try XCTUnwrap(
      library.notes.first { $0.title == "Mac test" }, library.drive.status)
    XCTAssertEqual(imported.text, "From Mac · 漢字 🍎")
    XCTAssertTrue(imported.messages.isEmpty)
    XCTAssertEqual(imported.language, .markdown)
    library.edit(imported.id, content: true) { $0.text = "From iPad · café 🖊️" }
    await library.flush()
    await library.lock()
    library.drive.sync(library)
    XCTAssertFalse(library.drive.running)
    await library.open(unlock: true)
    library.drive.sync(library)
    await library.drive.waitForCurrentPass()
    var output = [String: Data]()
    for url in try FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: nil)
    {
      output[url.lastPathComponent] = try Data(contentsOf: url)
    }
    let attachment = XCTAttachment(
      data: try JSONEncoder().encode(output), uniformTypeIdentifier: "public.json")
    attachment.name = "PadEncryptedSnapshot"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
