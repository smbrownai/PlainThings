import CryptoKit
import Foundation

/// Separate secret, generated independently of the device's library key and recovery key.
public struct DriveKey: Sendable {
  private let secret: SymmetricKey
  public let code: String
  public let id: UUID

  public init() {
    self.init(bytes: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
  }

  public init(code: String) throws {
    let text = code.filter { !$0.isWhitespace }
    guard text.hasPrefix("PTS1-"), let bytes = Data(base64Encoded: String(text.dropFirst(5))),
      bytes.count == 32
    else { throw PlainError("Enter the complete PTS1 sync key from the first device.") }
    self.init(bytes: bytes)
  }

  private init(bytes: Data) {
    code = "PTS1-" + bytes.base64EncodedString()
    secret = SymmetricKey(data: bytes)
    let bytes = Array(SHA256.hash(data: bytes))
    id = UUID(
      uuid: (
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
        bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
      ))
  }

  func seal(_ data: Data, name: String) throws -> Data {
    try LibraryCipher.seal(data, key: secret, libraryID: id, path: "drive/v1/" + name)
  }
  func open(_ data: Data, name: String) throws -> Data {
    do {
      return try LibraryCipher.open(data, key: secret, libraryID: id, path: "drive/v1/" + name)
    } catch {
      throw PlainError("Incorrect sync key or damaged iCloud data. No files were replaced.")
    }
  }
}

public struct DrivePlan: Sendable {
  public let changes: [DriveChange]
  public let pins: [UUID]?
  public let conflicts: Int
  public let total: Int
  public let generation: UUID?
  fileprivate let previous: UUID?
  fileprivate let writer: UUID
  fileprivate let payload: Data?
  fileprivate let identity: UUID
  public var publishes: Bool { payload != nil }
}

public struct DriveDownloadPending: LocalizedError, Sendable {
  let file: URL
  let request: Bool
  public var errorDescription: String? {
    let item = file.pathExtension == "ptsync" ? "PlainThings.ptsync" : "a device snapshot"
    return
      "Waiting for iCloud Drive to update \(item). Check the sync folder in Files or Finder and download its contents."
  }
}

/// One encrypted file per installation. A peer never rewrites another peer's file.
/// Run file coordination away from the main actor. The caller holds the folder security scope.
public enum DriveSync {
  private static let marker = "PlainThings.ptsync"
  private static let markerBytes = Data("Plain Things encrypted sync v1".utf8)
  private static let limit = 128 * 1024 * 1024
  private static func filename(_ writer: UUID) -> String { writer.uuidString + ".ptdevice" }

  private static func coordinated<T>(_ url: URL, writing: Bool, _ body: (URL) throws -> T) throws
    -> T
  {
    let coordinator = NSFileCoordinator()
    var issue: NSError?
    var result: Result<T, any Error>?
    func access(_ location: URL) {
      result = Result {
        try Task.checkCancellation()
        return try body(location)
      }
    }
    if writing {
      coordinator.coordinate(writingItemAt: url, options: [], error: &issue, byAccessor: access)
    } else {
      coordinator.coordinate(readingItemAt: url, options: [], error: &issue, byAccessor: access)
    }
    if let issue { throw issue }
    guard let result else {
      throw PlainError("The sync folder is unavailable. Try again when online.")
    }
    do {
      return try result.get()
    } catch let pending as DriveDownloadPending {
      // Release the folder coordination before asking the provider to change its contents.
      if pending.request {
        do {
          try FileManager.default.startDownloadingUbiquitousItem(at: pending.file)
        } catch {
          throw PlainError(
            "iCloud Drive could not start the download. \(error.localizedDescription) Download the folder in Files or Finder and retry."
          )
        }
      }
      throw pending
    }
  }

  private static func validateFolder(_ url: URL) throws {
    guard url.isFileURL else { throw PlainError("Choose a dedicated folder in iCloud Drive.") }
    let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard values.isDirectory == true, values.isSymbolicLink != true else {
      throw PlainError("Choose a folder, not a link.")
    }
  }

  static func needsDownload(_ status: URLUbiquitousItemDownloadingStatus?, marker: Bool) -> Bool {
    // The authenticated marker is immutable. A cached snapshot, in contrast, may be obsolete.
    status == .notDownloaded || (status == .downloaded && !marker)
  }

  private static func read(_ location: URL, isMarker: Bool = false) throws -> Data {
    var url = location
    url.removeAllCachedResourceValues()
    let values = try url.resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey,
      .ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemDownloadingErrorKey,
      .ubiquitousItemIsDownloadingKey,
    ])
    if needsDownload(values.ubiquitousItemDownloadingStatus, marker: isMarker) {
      if let issue = values.ubiquitousItemDownloadingError {
        throw PlainError(
          "iCloud Drive download failed. \(issue.localizedDescription) Check the folder in Files or Finder and retry."
        )
      }
      throw DriveDownloadPending(file: url, request: values.ubiquitousItemIsDownloading != true)
    }
    guard values.isRegularFile == true, values.isSymbolicLink != true,
      values.ubiquitousItemHasUnresolvedConflicts != true, (values.fileSize ?? Int.max) <= limit
    else {
      throw PlainError(
        "A sync file is conflicted, unsupported or over 128 MiB. Local buffers were kept.")
    }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let data = try handle.boundedRead(limit: limit)
    guard data.count == values.fileSize, data.count <= limit else {
      throw PlainError("A sync file changed. Retry sync.")
    }
    return data
  }

  public static func connect(folder: URL, key: DriveKey, create: Bool) throws {
    try coordinated(folder, writing: create) { root in
      try validateFolder(root)
      if create {
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        guard names.allSatisfy({ $0 == ".DS_Store" }) else {
          throw PlainError(
            "Choose an empty folder for a new sync library, or join the existing one.")
        }
        let data = try key.seal(markerBytes, name: marker)
        try data.write(to: root.appendingPathComponent(marker), options: .withoutOverwriting)
      } else {
        try checkMarker(root, key)
      }
    }
  }

  private static func checkMarker(_ root: URL, _ key: DriveKey) throws {
    let url = root.appendingPathComponent(marker)
    if !FileManager.default.fileExists(atPath: url.path) {
      let placeholder = root.appendingPathComponent("." + marker + ".icloud")
      throw DriveDownloadPending(
        file: url, request: FileManager.default.fileExists(atPath: placeholder.path))
    }
    guard try key.open(read(url, isMarker: true), name: marker) == markerBytes
    else {
      throw PlainError("Choose the original Plain Things sync folder.")
    }
  }

  private static func decode(_ url: URL, key: DriveKey) throws -> DriveSnapshot {
    let plain = try key.open(read(url), name: url.lastPathComponent)
    let value = try JSONDecoder().decode(DriveSnapshot.self, from: plain)
    guard filename(value.writer) == url.lastPathComponent else {
      throw PlainError("A sync file has an unexpected name.")
    }
    return value
  }

  public static func plan(
    folder: URL, key: DriveKey, writer: UUID, expected: UUID?, inFlight: UUID? = nil,
    local: [NoteBuffer], deleted: Set<UUID>, trash: Set<UUID> = [],
    pins: [UUID]? = nil, seedPins: Bool = false
  ) throws -> DrivePlan {
    let (peers, otherBytes) = try coordinated(folder, writing: false) { root in
      try validateFolder(root)
      try checkMarker(root, key)
      let files = try FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: nil)
      var peers = [DriveSnapshot]()
      var bytes = 0
      var otherBytes = 0
      for file in files {
        try Task.checkCancellation()
        if file.lastPathComponent == marker || file.lastPathComponent == ".DS_Store" { continue }
        if file.pathExtension == "icloud" {
          let name = file.deletingPathExtension().lastPathComponent
          guard name.hasPrefix("."), name.hasSuffix(".ptdevice"),
            UUID(uuidString: String(name.dropFirst().dropLast(".ptdevice".count))) != nil
          else { throw PlainError("Unexpected placeholder in the sync folder.") }
          throw DriveDownloadPending(
            file: root.appendingPathComponent(String(name.dropFirst())), request: true)
        }
        guard file.pathExtension == "ptdevice" else {
          throw PlainError(
            "Unexpected file in the dedicated sync folder. Check it before retrying.")
        }
        let fileBytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard fileBytes <= limit else { throw PlainError("A device snapshot exceeds 128 MiB.") }
        bytes += fileBytes
        if file.lastPathComponent != filename(writer) { otherBytes += fileBytes }
        guard bytes <= 384 * 1024 * 1024 else {
          throw PlainError("Sync folder exceeds the 384 MiB safety limit.")
        }
        peers.append(try decode(file, key: key))
      }
      return (peers, otherBytes)
    }
    let prior = peers.first { $0.writer == writer }
    guard prior?.generation == expected || (inFlight != nil && prior?.generation == inFlight) else {
      throw PlainError(
        "The last device snapshot is missing or changed. Wait for iCloud Drive or reconnect as a new device."
      )
    }
    let merge = try DriveMerge(
      writer: writer, local: local, deleted: deleted, snapshots: peers, trash: trash)
    let quickAccess = try DrivePins.resolve(
      writer: writer, prior: prior?.pins, peers: peers,
      local: pins, seed: seedPins, live: Set(local.map(\.id)))
    var data: Data?
    var generation = prior?.generation
    if merge.needsWrite || quickAccess != prior?.pins {
      let snapshot = DriveSnapshot(
        writer: writer, records: Array(merge.records.values), pins: quickAccess)
      let bytes = try key.seal(JSONEncoder().encode(snapshot), name: filename(writer))
      guard bytes.count <= limit else {
        throw PlainError("The encrypted snapshot exceeds 128 MiB. Local editing is unaffected.")
      }
      guard otherBytes + bytes.count <= 384 * 1024 * 1024 else {
        throw PlainError("This update would exceed the 384 MiB sync folder limit.")
      }
      data = bytes
      generation = snapshot.generation
    }
    return DrivePlan(
      changes: merge.changes, pins: quickAccess?.ids.filter { merge.records[$0]?.content != nil },
      conflicts: merge.conflicts,
      total: merge.records.values.filter { $0.content != nil }.count, generation: generation,
      previous: prior?.generation, writer: writer, payload: data, identity: key.id)
  }

  public enum Delivery: Sendable {
    case folder, pending, uploaded, failed
  }

  /// A committed file can still be waiting for the provider to upload it.
  public static func delivery(of plan: DrivePlan, folder: URL) -> Delivery {
    guard plan.generation != nil else { return .pending }
    let file = folder.appendingPathComponent(filename(plan.writer))
    do {
      let values = try file.resourceValues(forKeys: [
        .isUbiquitousItemKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey,
        .ubiquitousItemUploadingErrorKey, .ubiquitousItemHasUnresolvedConflictsKey,
      ])
      if values.ubiquitousItemUploadingError != nil
        || values.ubiquitousItemHasUnresolvedConflicts == true
      {
        return .failed
      }
      if values.ubiquitousItemIsUploading == true { return .pending }
      if let uploaded = values.ubiquitousItemIsUploaded { return uploaded ? .uploaded : .pending }
      if values.isUbiquitousItem == true || FileManager.default.isUbiquitousItem(at: folder) {
        return .pending
      }
      return .folder
    } catch { return .failed }
  }

  public static func publish(_ plan: DrivePlan, folder: URL, key: DriveKey) throws {
    guard let payload = plan.payload else { return }
    guard plan.identity == key.id else { throw PlainError("The sync key changed.") }
    try coordinated(folder, writing: true) { root in
      try validateFolder(root)
      try checkMarker(root, key)
      let url = root.appendingPathComponent(filename(plan.writer))
      if let expected = plan.previous {
        guard try decode(url, key: key).generation == expected else {
          throw PlainError("This snapshot changed. Sync again.")
        }
        try payload.write(to: url, options: .atomic)
      } else {
        try payload.write(to: url, options: .withoutOverwriting)
      }
    }
  }
}
