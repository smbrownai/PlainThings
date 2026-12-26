import Foundation
import Observation
import PlainThingsCore

@MainActor protocol DriveHost: AnyObject {
  var store: BufferStore { get }
  var drive: DriveController { get }
  var syncableNotes: [NoteBuffer]? { get }
  var drivePins: [UUID] { get }
  func applyDriveChanges(_ changes: [DriveChange], pins: [UUID]?) async throws
}

private struct DriveConnection: Codable {
  var bookmark: Data
  var writer: UUID
  var generation: UUID?
  var inFlight: UUID?
  var paused = false
  var lastCheck: Date?
  var account: String { "iCloudDrive.1." + writer.uuidString }
}

enum BufferSyncState: String {
  case checking = "Checking sync…"
  case pending = "Sync pending"
  case uploading = "Upload pending"
  case synced = "iCloud synced"
  case folder = "Synced to folder"
  case paused = "Sync paused"
  case failed = "Sync failed"
}

// Track the projection sent to Drive without retaining plaintext or hashing the editor on every keystroke.
struct DriveStamp: Equatable {
  let contentRevision: Int
  let language: Language
  let titleHash: Int
  init(_ note: NoteBuffer) {
    contentRevision = note.contentRevision
    language = note.language
    var hasher = Hasher()
    for byte in note.title.utf8 { hasher.combine(byte) }
    titleHash = hasher.finalize()
  }
}

struct BufferSyncProgress {
  private var confirmed = [UUID: DriveStamp]()
  private var published = [UUID: DriveStamp]()
  private var confirmation: BufferSyncState = .checking
  private var outstanding: BufferSyncState = .checking

  mutating func record(_ stamps: [UUID: DriveStamp], delivery: DriveSync.Delivery) {
    published = stamps
    switch delivery {
    case .uploaded, .folder:
      confirmed = stamps
      confirmation = delivery == .uploaded ? .synced : .folder
      outstanding = .pending
    case .pending:
      outstanding = .uploading
    case .failed:
      outstanding = .failed
    }
  }

  mutating func interrupted(waitingForDownload: Bool) {
    outstanding = waitingForDownload ? .pending : .failed
  }

  func state(of note: NoteBuffer) -> BufferSyncState {
    if outstanding == .failed || outstanding == .checking { return outstanding }
    let stamp = DriveStamp(note)
    if confirmed[note.id] == stamp { return confirmation }
    return published[note.id] == stamp ? outstanding : .pending
  }
}

/// The local snapshot receipt is metadata only. The pairing key never goes in preferences.
@MainActor @Observable final class DriveController {
  private static let preference = "drive.connection.v1"
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var task: Task<Void, Never>?
  private var connection: DriveConnection?
  private(set) var running = false
  private(set) var status = ""
  private(set) var conflictCount = 0
  private var progress = BufferSyncProgress()

  func bufferState(_ note: NoteBuffer) -> BufferSyncState? {
    guard connected else { return nil }
    return enabled ? progress.state(of: note) : .paused
  }

  var connected: Bool { connection != nil }
  var enabled: Bool { connection?.paused == false }
  var lastCheck: Date? { connection?.lastCheck }

  init(defaults: UserDefaults) {
    self.defaults = defaults
    if let data = defaults.data(forKey: Self.preference) {
      connection = try? JSONDecoder().decode(DriveConnection.self, from: data)
      if connection == nil {
        status = "Could not read the sync connection. Local storage is unchanged."
      }
    }
  }

  private func store(_ next: DriveConnection?) throws {
    if let next {
      defaults.set(try JSONEncoder().encode(next), forKey: Self.preference)
    } else {
      defaults.removeObject(forKey: Self.preference)
    }
    connection = next
  }

  func pause(_ value: Bool) {
    guard var config = connection else { return }
    if value { cancel() }
    config.paused = value
    do {
      try store(config)
      status = value ? "Paused on this device." : ""
    } catch { status = error.localizedDescription }
  }

  func connectedKey() throws -> DriveKey {
    guard let config = connection else { throw PlainError("Sync is disconnected.") }
    return try DriveKey(code: Keychain.read(account: config.account, allowUserInteraction: false))
  }

  func disconnect() {
    guard !running, let config = connection else { return }
    do {
      try Keychain.remove(account: config.account)
      try store(nil)
      defaults.removeObject(forKey: config.account)
      conflictCount = 0
      progress = BufferSyncProgress()
      status = "Disconnected. Local buffers and encrypted iCloud files were kept."
    } catch { status = error.localizedDescription }
  }

  func deleted(_ id: UUID) {
    guard let config = connection else { return }
    var values = Set(defaults.stringArray(forKey: config.account) ?? [])
    values.insert(id.uuidString)
    defaults.set(Array(values), forKey: config.account)
  }

  func cancel() { task?.cancel() }

  func connect(to url: URL, code: String, create: Bool, host: any DriveHost) {
    guard !running, !connected else { return }
    let scoped = url.startAccessingSecurityScopedResource()
    status = ""
    running = true
    task = Task {
      defer {
        if scoped { url.stopAccessingSecurityScopedResource() }
        task = nil
        running = false
      }
      do {
        let key = try DriveKey(code: code)
        let root = host.store.root
        let bookmark = try await Self.background {
          guard PrivateFiles.outside(url, root: root), PrivateFiles.outside(root, root: url) else {
            throw PlainError("Keep the sync folder separate from the local library.")
          }
          let bookmark = try url.bookmarkData(
            options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
          return bookmark
        }
        // The regular timer only runs after pairing. Keep the selected folder's scope
        // open while waiting for the first marker, without persisting an unverified key.
        for attempt in 0...30 {
          try Task.checkCancellation()
          do {
            try await Self.background {
              try DriveSync.connect(folder: url, key: key, create: create)
            }
            break
          } catch let pending as DriveDownloadPending {
            guard !create, attempt < 30 else {
              throw PlainError(
                "Could not verify PlainThings.ptsync. Download the original sync folder in Files or Finder, then choose it again."
              )
            }
            status = pending.localizedDescription + " Retrying setup in 2 seconds."
            try await Task.sleep(for: .seconds(2))
          }
        }
        try Task.checkCancellation()
        let config = DriveConnection(bookmark: bookmark, writer: UUID())
        try Keychain.write(key.code, account: config.account)
        try store(config)
        status = "Connected. Waiting for local changes to finish saving."
        try await checkDelivery(host)
      } catch is CancellationError { status = "Sync interrupted. Local data was kept." } catch {
        status = error.localizedDescription
      }
    }
  }

  func sync(_ host: any DriveHost, manual: Bool = false) {
    guard enabled, !running else { return }
    guard host.syncableNotes != nil else {
      if manual { status = "Finish editing or saving, then retry." }
      return
    }
    running = true
    task = Task {
      defer {
        running = false
        task = nil
      }
      do { try await checkDelivery(host) } catch is CancellationError {
        status = "Sync interrupted. Changes will be checked again."
      } catch { status = error.localizedDescription }
    }
  }

  private static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T)
    async throws -> T
  {
    let job = Task.detached(priority: .utility, operation: work)
    return try await withTaskCancellationHandler {
      try await job.value
    } onCancel: {
      job.cancel()
    }
  }

  private func checkDelivery(_ host: any DriveHost) async throws {
    do {
      try await exchange(host)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      progress.interrupted(waitingForDownload: error is DriveDownloadPending)
      throw error
    }
  }

  private func exchange(_ host: any DriveHost) async throws {
    guard let config = connection, let local = host.syncableNotes else { return }
    let pins = host.drivePins
    #if os(macOS)
      let seedPins = true
    #else
      let seedPins = false
    #endif
    let key = try connectedKey()
    let pending = Set(
      (defaults.stringArray(forKey: config.account) ?? []).compactMap(UUID.init(uuidString:)))
    let url = try await Self.background {
      var stale = false
      let folder = try URL(
        resolvingBookmarkData: config.bookmark, options: .withoutUI, relativeTo: nil,
        bookmarkDataIsStale: &stale)
      guard !stale else {
        throw PlainError("The sync folder moved. Reconnect with your saved key.")
      }
      return folder
    }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let trash = try await host.store.driveTrashIDs()
    let plan = try await Self.background {
      try DriveSync.plan(
        folder: url, key: key, writer: config.writer, expected: config.generation,
        inFlight: config.inFlight, local: local, deleted: pending, trash: trash, pins: pins,
        seedPins: seedPins)
    }
    try Task.checkCancellation()
    guard let current = host.syncableNotes, current.count == local.count, host.drivePins == pins,
      zip(current, local).allSatisfy({ $0.id == $1.id && $0.revision == $1.revision })
    else {
      status = "Local changes detected. Sync will retry."
      return
    }
    if !plan.changes.isEmpty || (plan.pins != nil && plan.pins != pins) {
      try await host.applyDriveChanges(plan.changes, pins: plan.pins)
    }
    try Task.checkCancellation()
    // Capture the exact applied revisions before yielding to file I/O. Edits made during
    // publication must remain pending. Exclude any auto-created replacement scratchpad.
    let ids = Set(local.map(\.id)).union(plan.changes.map(\.id))
    let stamps = (host.syncableNotes ?? []).reduce(into: [UUID: DriveStamp]()) { result, note in
      if ids.contains(note.id) { result[note.id] = DriveStamp(note) }
    }
    if plan.publishes {
      var intended = config
      intended.inFlight = plan.generation
      try store(intended)
      try await Self.background { try DriveSync.publish(plan, folder: url, key: key) }
    }
    // Once the file was committed, retain its receipt even if the app just went inactive.
    var updated = connection ?? config
    updated.inFlight = nil
    updated.generation = plan.generation
    updated.lastCheck = Date()
    try store(updated)
    let values = (defaults.stringArray(forKey: config.account) ?? []).filter { value in
      guard let id = UUID(uuidString: value) else { return false }
      return !pending.contains(id)
    }
    defaults.set(values, forKey: config.account)
    conflictCount += plan.conflicts
    let result = try await Self.background { DriveSync.delivery(of: plan, folder: url) }
    progress.record(stamps, delivery: result)
    switch result {
    case .uploaded, .folder:
      status =
        result == .uploaded
        ? "Checked \(plan.total) buffers. Uploaded to iCloud Drive."
        : "Checked \(plan.total) buffers. Saved to the sync folder."
    case .pending:
      status = "Waiting for iCloud Drive to confirm the upload."
    case .failed:
      status = "Could not verify the upload. Check the sync folder and retry."
    }
    if conflictCount > 0 { status += " Created \(conflictCount) conflict copies this session." }
  }
}

extension DriveController {
  func waitForCurrentPass() async { await task?.value }
}
