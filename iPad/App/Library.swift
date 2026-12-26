import CryptoKit
import PlainThingsCore
import SwiftUI

typealias AppModel = Library

@Observable @MainActor
final class Library {
  let keys: any LibraryKeyProvider
  let sessions = EditorSessions()
  let drive: DriveController
  var panel: Panel?
  var settings: SettingsPage?

  func openSettings(_ page: SettingsPage = .root) {
    if let current { sessions.views[current.id]?.resignFirstResponder() }
    panel = nil
    settings = page
  }

  var header: LibraryProtection?
  var history = VersionHistoryState()
  var locked = false
  var busy = false
  var backgrounded = false
  var closing = false
  var pins: [UUID] = []
  var generation = UUID()
  var work: Task<Void, Never>?
  private var delayed: [UUID: Task<Void, Never>] = [:]
  private var unsaved: Data?
  let store: BufferStore
  let defaults: UserDefaults
  private(set) var searchRevision = 0
  private(set) var notes: [NoteBuffer] = []
  private(set) var ready = false
  private(set) var dirty: Set<UUID> = []
  private(set) var saveFailures = Set<UUID>()
  var notice: String?
  var selection: UUID? {
    didSet {
      if let selection { defaults.set(selection.uuidString, forKey: "selection") }
      if ready, let oldValue, dirty.contains(oldValue) { Task { await save(oldValue) } }
    }
  }
  var current: NoteBuffer? { notes.first { $0.id == selection } }
  @ObservationIgnored private var pending: [UUID: Task<Void, Never>] = [:]

  init(testID: UUID? = nil, keys: any LibraryKeyProvider = SystemLibraryKeys()) {
    self.keys = keys
    var root = URL.applicationSupportDirectory.appending(path: "PlainThings")
    var preferences = UserDefaults.standard
    #if DEBUG
      let hostedTest = NSClassFromString("XCTestCase") != nil
      if let key = testID?.uuidString ?? ProcessInfo.processInfo.environment["PAD_TEST_LIBRARY"]
        ?? (hostedTest ? UUID().uuidString : nil), let id = UUID(uuidString: key)
      {
        root = URL.temporaryDirectory.appending(path: id.uuidString)
        preferences = UserDefaults(suiteName: id.uuidString)!
      }
    #endif
    pins = (preferences.stringArray(forKey: "pins") ?? []).compactMap(UUID.init(uuidString:))
    store = BufferStore(root: root)
    defaults = preferences
    drive = DriveController(defaults:preferences)
  }

  func open(recovery: String? = nil, unlock: Bool = false, requireAuthentication: Bool? = nil) async
  {
    guard !ready, !busy, !closing else { return }
    busy = true
    defer {
      busy = false
      keys.cancel()
      if closing { Task { await lock() } }
    }
    do {
      try await store.beginWriting()
      let result: LibraryLoad
      if let recovery {
        let rescue = try LibraryRecoveryKey(text: recovery)
        let old = try await store.recoveryCandidate(rescue)
        let key = try rescue.unwrap(old)
        try await reprotect(
          key, old: old, authenticate: requireAuthentication ?? old.requiresAuthentication,
          recovering: true)
        result = try await store.unlockAndLoad(key: key)
      } else if let value = try await store.protectionStatus() {
        header = value
        locked = true
        guard unlock else { return }
        let key = try await keys.read(value)
        result = try await store.unlockAndLoad(key: key)
      } else {
        result = try await store.load()
      }
      header = try await store.protectionStatus()
      if await store.pendingRotationCopy() != nil {
        notice = "An interrupted rotation left a separate encrypted copy that may still be accessible with the old key."
      }
      do { history = try await store.versionHistoryState() } catch {
        history = .init()
        notice = error.localizedDescription
      }
      var loaded = result.buffers
      if let unsaved {
        let drafts = try JSONDecoder().decode(
          [NoteBuffer].self, from: await store.openSession(unsaved))
        for draft in drafts {
          if let index = loaded.firstIndex(where: { $0.id == draft.id }) {
            loaded[index] = draft
          } else {
            loaded.append(draft)
          }
        }
      }
      guard !backgrounded || header == nil else {
        await store.lock()
        locked = true
        return
      }
      notes = loaded
      searchRevision &+= 1
      if defaults.object(forKey: "pins") == nil {
        pins = notes.map(\.id)
        defaults.set(pins.map(\.uuidString), forKey: "pins")
      }
      unsaved = nil
      if !result.notices.isEmpty { notice = result.notices.joined(separator: "\n") }
      locked = false
      ready = true
      let resume = defaults.object(forKey: "resumeBuffer") as? Bool ?? true
      let saved = resume ? defaults.string(forKey: "selection") : nil
      selection = notes.first { $0.id.uuidString == saved }?.id ?? notes.first?.id
      if notes.isEmpty { create() }
      for id in dirty { schedule(id, immediate: true) }
      if history.settings.enabled {
        do { try await store.retainVersions() } catch { notice = error.localizedDescription }
      }
    } catch {
      await store.lock()
      locked = true
      notice = error.localizedDescription
    }
  }

  func reprotect(_ key: SymmetricKey, old: LibraryProtection, authenticate: Bool, recovering: Bool)
    async throws
  {
    defer { keys.cancel() }
    if !recovering { try checkKeyCleanup() }
    var new = try await keys.prepare(key: key, protection: old, requireAuthentication: authenticate)
    new.retiringKeyIDs = (old.retiringKeyIDs ?? []) + [old.keyID]
    do {
      try new.authenticate(with: key)
      guard !backgrounded, !Task.isCancelled else { throw CancellationError() }
      try await store.replaceProtection(new, key: key, recovering: recovering)
    } catch {
      try await removeUncommittedKey(new)
      throw error
    }
    header = try await store.protectionStatus()
    // The new protector has committed. A cleanup error must not strand a valid recovery.
    if old.retiringKeyIDs == nil {
      do { try await retireKeys(new) }
      catch { notice = "Previous key cleanup is pending. You can continue using your buffers. See Settings → Storage." }
    }
  }

  func checkKeyCleanup() throws {
    if header?.retiringKeyIDs != nil {
      throw PlainError("Retry key cleanup or rotate the encryption key in Settings → Storage.")
    }
  }

  func removeUncommittedKey(_ candidate: LibraryProtection) async throws {
    // A conversion can fail after committing its header. Keep the key if the read fails.
    let current = try await store.protectionStatus()
    header = current
    if current?.keyID != candidate.keyID { try keys.remove(candidate) }
  }

  private func retireKeys(_ active: LibraryProtection) async throws {
    for id in active.retiringKeyIDs ?? [] where id != active.keyID {
      var retired = active
      retired.keyID = id
      try keys.remove(retired)
    }
    header = try await store.finishRetirement()
  }

  func retryKeyCleanup() async throws {
    guard ready, !locked, !closing, !backgrounded, let active = header,
          active.retiringKeyIDs != nil, try await store.protectionStatus() == active else { return }
    try Task.checkCancellation()
    try await retireKeys(active)
  }

  func rotateLibraryKey(recoveryText: String) async throws {
    guard ready, !locked, !closing, !backgrounded, dirty.isEmpty, unsaved == nil,
          let current = header, current.mode == .encrypted else {
      throw PlainError("Unlock the library and save pending edits before rotating its key.")
    }
    let session = generation
    defer { keys.cancel() }
    let recovery = try LibraryRecoveryKey(text: recoveryText)
    let existing = try recovery.unwrap(current)
    guard try await keys.read(current) == existing else {
      throw PlainError("The current device key could not be verified.")
    }
    try Task.checkCancellation()
    guard session == generation, !closing, !backgrounded else { throw CancellationError() }
    let key = SymmetricKey(size: .bits256)
    var proposed = LibraryProtection(libraryID: current.libraryID,
      recoveryWrappedKey: try recovery.wrap(key, libraryID: current.libraryID))
    proposed.version = current.version
    let replacement = try await keys.prepare(key: key, protection: proposed,
      requireAuthentication: current.requiresAuthentication)
    let leftover: URL?
    do {
      try Task.checkCancellation()
      guard try recovery.unwrap(replacement) == key, try await keys.read(replacement) == key else {
        throw PlainError("The replacement key could not be verified.")
      }
      try Task.checkCancellation()
      guard session == generation, !closing, !backgrounded, dirty.isEmpty else { throw CancellationError() }
      leftover = try await store.rotateKey(from: current, to: replacement, key: key)
    } catch {
      try await removeUncommittedKey(replacement)
      throw error
    }
    header = replacement
    notice = leftover == nil
      ? "Encryption key rotated. Your recovery key still works. Earlier backups retain their original protection."
      : "Key rotated, but a separate encrypted copy remains accessible with the previous key."
    do { history = try await store.versionHistoryState() }
    catch { notice = (notice ?? "") + " Could not refresh version history." }
  }

  func encrypt(_ recovery: LibraryRecoveryKey, authenticate: Bool) async throws {
    defer { keys.cancel() }
    let key = SymmetricKey(size: .bits256)
    let id = UUID()
    let original = LibraryProtection(
      libraryID: id, recoveryWrappedKey: try recovery.wrap(key, libraryID: id))
    let value = try await keys.prepare(
      key: key, protection: original, requireAuthentication: authenticate)
    guard !backgrounded else {
      try keys.remove(value)
      throw CancellationError()
    }
    header = value
    do {
      try await store.enableEncryption(value, key: key)
      header = try await store.protectionStatus()
    } catch {
      closing = true
      try await removeUncommittedKey(value)
      throw error
    }
  }

  func lock() async {
    drive.cancel()
    guard ready, header != nil else {
      closing = false
      return
    }
    closing = true
    panel = nil
    generation = UUID()
    work?.cancel()
    keys.cancel()
    guard !busy else { return }
    busy = true
    defer {
      busy = false
      closing = false
    }
    await flush()
    if !dirty.isEmpty {
      do {
        let drafts = try JSONEncoder().encode(notes.filter { dirty.contains($0.id) })
        unsaved = try await store.sealSession(drafts)
      } catch {
        // Never discard edits or expose a failed lock on return.
        locked = true
        notice = "Saving failed. Retry locking to protect pending edits."
        return
      }
    }
    delayed.values.forEach { $0.cancel() }
    delayed.removeAll()
    ready = false
    locked = true
    settings = nil
    sessions.views.removeAll()
    notes = []
    searchRevision &+= 1
    selection = nil
    notice = nil
    await store.lock()
  }

  func run(_ body: @escaping @MainActor () async throws -> Void) {
    guard ready, !busy, !closing, !locked else { return }
    busy = true
    work = Task {
      do {
        await flush()
        guard dirty.isEmpty else { throw PlainError("Save pending edits before continuing.") }
        try Task.checkCancellation()
        try await body()
      } catch is CancellationError {
        if panel == .github {
          notice =
            "Transfer stopped. Check GitHub before retrying any upload that may have reached the server."
        }
      } catch {
        notice = error.localizedDescription.replacingOccurrences(of: "this Mac", with: "this iPad")
      }
      work = nil
      busy = false
      if closing || (backgrounded && header != nil) {
        await lock()
      } else if backgrounded {
        await flush()
      }
    }
  }

  func togglePin(_ id: UUID) {
    if pins.contains(id) { pins.removeAll { $0 == id } } else { pins.append(id) }
    defaults.set(pins.map(\.uuidString), forKey: "pins")
  }

  func movePin(_ id: UUID, by step: Int) {
    guard let i = pins.firstIndex(of: id), pins.indices.contains(i + step) else { return }
    pins.swapAt(i, i + step)
    defaults.set(pins.map(\.uuidString), forKey: "pins")
  }

  func add(_ note: NoteBuffer) {
    guard ready, !closing, !locked else { return }
    if !pins.contains(note.id) { togglePin(note.id) }
    notes.append(note)
    searchRevision &+= 1
    selection = note.id
    schedule(note.id, immediate: true)
    panel = nil
  }

  func delete(_ note: NoteBuffer) async throws {
    guard current == note else { throw PlainError("This buffer changed.") }
    try await checkpoint(note, reason: .beforeDelete)
    let messages = try await store.delete(note)
    drive.deleted(note.id)
    if !messages.isEmpty { notice = messages.joined(separator: "\n") }
    delayed[note.id]?.cancel()
    pending.removeValue(forKey: note.id)?.cancel()
    dirty.remove(note.id)
    saveFailures.remove(note.id)
    sessions.views[note.id] = nil
    if pins.contains(note.id) { togglePin(note.id) }
    notes.removeAll { $0.id == note.id }
    searchRevision &+= 1
    selection = notes.first?.id
    if notes.isEmpty { create() }
  }

  func checkpoint(_ note: NoteBuffer, reason: VersionReason) async throws {
    if history.settings.enabled { try await store.checkpoint(note, reason: reason) }
  }

  func automatic(_ id: UUID) async {
    guard ready, !closing, history.settings.enabled, let note = notes.first(where: { $0.id == id })
    else { return }
    let epoch = generation
    do {
      if let due = try await store.automaticCheckpoint(note, now: Date()), epoch == generation,
        history.settings.enabled
      {
        delayed[id]?.cancel()
        delayed[id] = Task {
          do { try await Task.sleep(for: .seconds(max(0.1, due.timeIntervalSinceNow))) } catch {
            return
          }
          await automatic(id)
        }
      }
    } catch { if epoch == generation { notice = error.localizedDescription } }
  }

  func replace(
    _ source: NoteBuffer, text: String, reason: VersionReason? = nil,
    metadata: VersionContent? = nil, blockBreaks: [Int] = []
  ) async throws {
    guard current == source else { throw PlainError("The buffer changed. Review it again.") }
    if let reason { try await checkpoint(source, reason: reason) }
    try Task.checkCancellation()
    guard current == source, !closing else { throw CancellationError() }
    let breaks = metadata?.blockBreaks ?? blockBreaks
    if let view = sessions.views[source.id] as? PairTextView,
      let range = view.textRange(from: view.beginningOfDocument, to: view.endOfDocument)
    {
      view.blocks.replacement = breaks
      view.replace(range, withText: text)
      view.blocks.set(breaks, undoable: true)
      view.blocks.replacement = nil
    }
    if current?.text.utf8.elementsEqual(text.utf8) != true || (current?.blockBreaks ?? []) != breaks {
      edit(source.id, content: true) { $0.text = text; $0.setBlockBreaks(breaks) }
    }
    if let metadata {
      edit(source.id) {
        $0.title = metadata.title
        $0.language = metadata.language
        $0.setHashtags(metadata.hashtags)
      }
    }
    await flush()
    if dirty.isEmpty { panel = nil }
  }

  func acceptPull(_ review: GistPullReview) async throws {
    guard current == review.source,
      let index = notes.firstIndex(where: { $0.id == review.source.id })
    else { throw PlainError("Review this buffer again.") }
    let updated = try await store.applyGistPull(review)
    notes[index] = updated
    searchRevision &+= 1
    sessions.views[updated.id]?.text = updated.text
    (sessions.views[updated.id] as? PairTextView)?.blocks.set(updated.blockBreaks ?? [])
    sessions.views[updated.id]?.undoManager?.removeAllActions()
    panel = nil
  }

  func clearChat(_ source: NoteBuffer) async throws {
    guard current == source, let i = notes.firstIndex(where: { $0.id == source.id }) else {
      throw PlainError("Review this buffer again.")
    }
    var clean = source
    clean.messages = []
    clean.touch()
    try await store.clearHistory(clean)
    notes[i] = clean
  }

  func create() {
    guard ready else { return }
    var number = notes.count + 1
    while notes.contains(where: { $0.title == "Buffer \(number)" }) { number += 1 }
    let note = NoteBuffer(title: "Buffer \(number)")
    add(note)
  }

  func edit(_ id: UUID, content: Bool = false, _ change: (inout NoteBuffer) -> Void) {
    guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
    let title = notes[i].title, tags = notes[i].hashtags
    change(&notes[i])
    if content || notes[i].title != title || notes[i].hashtags != tags { searchRevision &+= 1 }
    notes[i].touch(content: content)
    schedule(id)
  }

  private func schedule(_ id: UUID, immediate: Bool = false) {
    saveFailures.remove(id)
    dirty.insert(id)
    pending[id]?.cancel()
    pending[id] = Task {
      if !immediate { try? await Task.sleep(for: .milliseconds(300)) }
      guard !Task.isCancelled else { return }
      pending[id] = nil
      await save(id)
    }
  }

  private func save(_ id: UUID) async {
    pending[id]?.cancel()
    pending[id] = nil
    guard dirty.contains(id), let note = notes.first(where: { $0.id == id }) else { return }
    do {
      let written = try await store.save(note)
      guard notes.first(where: { $0.id == id })?.revision == note.revision else { return }
      guard written else { throw PlainError("A newer revision prevented saving.") }
      dirty.remove(id)
      saveFailures.remove(id)
      await automatic(id)
    } catch {
      guard notes.first(where: { $0.id == id })?.revision == note.revision else { return }
      saveFailures.insert(id)
      notice = "Could not save \(note.title). \(error.localizedDescription)"
    }
  }

  func flush() async {
    for id in dirty { await save(id) }
  }

  func cycle(_ delta: Int) {
    guard let i = notes.firstIndex(where: { $0.id == selection }) else { return }
    selection = notes[(i + delta + notes.count) % notes.count].id
  }
}

extension Library: DriveHost {
  var syncableNotes: [NoteBuffer]? {
    guard ready, !locked, !closing, !backgrounded, !busy, dirty.isEmpty,
          panel == nil, !sessions.views.values.contains(where: { $0.markedTextRange != nil }) else { return nil }
    return notes
  }

  var drivePins: [UUID] { pins }

  func applyDriveChanges(_ changes: [DriveChange], pins incoming: [UUID]?) async throws {
    busy = true
    defer {
      busy = false
      if !closing {
        if notes.isEmpty { create() }
        if current == nil { selection = notes.first?.id }
      }
      if closing { Task { await lock() } }
    }
    for change in changes {
      try Task.checkCancellation()
      let id = change.id
      let existing = notes.first { $0.id == id }
      if let updated = try await store.installDriveChange(change,replacing:existing) {
        if let index = notes.firstIndex(where: { $0.id == id }) {
          notes[index] = updated
          searchRevision &+= 1
          if let view = sessions.views[id] as? PairTextView, !view.text.utf8.elementsEqual(updated.text.utf8) || view.blocks.breaks != (updated.blockBreaks ?? []) {
            let range = view.selectedRange
            view.text = updated.text
            view.blocks.set(updated.blockBreaks ?? [])
            view.selectedRange = TextRange.clamped(range,length:updated.text.utf16.count)
            view.undoManager?.removeAllActions()
          }
        } else {
          notes.append(updated)
          searchRevision &+= 1
        }
        await automatic(id)
      } else {
        delayed[id]?.cancel()
        sessions.views[id] = nil
        if pins.contains(id) { togglePin(id) }
        notes.removeAll { $0.id == id }
        searchRevision &+= 1
      }
    }
    try Task.checkCancellation()
    if let incoming {
      let live = Set(notes.map(\.id))
      pins = incoming.filter { live.contains($0) }
      defaults.set(pins.map(\.uuidString), forKey: "pins")
    }
  }
}
