import CryptoKit
import Foundation

/// The sync projection deliberately has no conversation, binding, local revision or security fields.
struct DriveRecord: Codable, Equatable, Sendable {
  let id: UUID
  var content: VersionContent?
  var clock: [UUID: Int]
  var edit: UUID

  func covers(_ other: DriveRecord) -> Bool {
    other.clock.allSatisfy { clock[$0.key, default: 0] >= $0.value }
  }

  func checked() throws -> Self {
    guard !clock.isEmpty, clock.values.allSatisfy({ $0 > 0 && $0 < Int.max }) else {
      throw PlainError("Invalid sync revision. No changes were applied.")
    }
    return self
  }
}

/// A single ordered Quick Access list, versioned independently of buffer contents.
/// Legacy snapshots lack this field. An explicit empty list means "unpin everything".
struct DrivePins: Codable, Equatable, Sendable {
  let ids: [UUID]
  let revision: UInt64
  let author: UUID

  static func resolve(
    writer: UUID, prior: DrivePins?, peers: [DriveSnapshot],
    local: [UUID]?, seed: Bool, live: Set<UUID>
  ) throws -> DrivePins? {
    let latest = peers.compactMap(\.pins).max {
      if $0.revision != $1.revision { return $0.revision < $1.revision }
      return $0.author.uuidString < $1.author.uuidString
    }
    guard let local else { return latest }
    // Never seed the shared order from an older iPad's automatically pinned library.
    if prior == nil && (latest != nil || !seed) { return latest }
    var seen = Set<UUID>()
    let current = local.filter { live.contains($0) && seen.insert($0).inserted }
    if let prior, prior.ids.filter({ live.contains($0) }) == current { return latest }
    var ids = current
    if let prior, let latest, prior != latest {
      // Keep independent additions/removals when a pending local edit meets a newer list.
      let old = Set(prior.ids)
      let remote = Set(latest.ids)
      ids.removeAll { old.contains($0) && !remote.contains($0) }
      ids += latest.ids.filter { !old.contains($0) && !seen.contains($0) }
    }
    if latest?.ids == ids { return latest }
    let revision = latest?.revision ?? 0
    guard revision < UInt64.max else { throw PlainError("Quick Access revision limit reached.") }
    return DrivePins(ids: ids, revision: revision + 1, author: writer)
  }
}

struct DriveSnapshot: Codable, Sendable {
  let format: Int
  let writer: UUID
  let generation: UUID
  let records: [DriveRecord]

  let pins: DrivePins?

  init(writer: UUID, records: [DriveRecord], pins: DrivePins? = nil) {
    self.pins = pins
    if records.contains(where: { $0.content?.language.minimumBufferSchema == 8 }) {
      format = 6
    } else if records.contains(where: { $0.content?.language.minimumBufferSchema == 7 }) {
      format = 5
    } else if records.contains(where: { $0.content?.language.minimumBufferSchema == 6 }) {
      format = 4
    } else if records.contains(where: { $0.content?.hashtags != nil }) {
      format = 3
    } else {
      format = records.contains { $0.content?.blockBreaks != nil } ? 2 : 1
    }
    self.writer = writer
    self.generation = UUID()
    self.records = records
  }

  func index() throws -> [UUID: DriveRecord] {
    guard (1...6).contains(format) else {
      throw PlainError("This sync folder requires a different version of Plain Things.")
    }
    if let pins, pins.revision == 0 || Set(pins.ids).count != pins.ids.count {
      throw PlainError("Invalid Quick Access list in encrypted snapshot.")
    }
    var result = [UUID: DriveRecord]()
    for record in records {
      guard result[record.id] == nil else {
        throw PlainError("Duplicate buffer in encrypted snapshot.")
      }
      result[record.id] = try record.checked()
    }
    return result
  }
}

public struct DriveChange: Sendable {
  public let id: UUID
  public let content: VersionContent?

  public func updated(_ original: NoteBuffer?) throws -> NoteBuffer {
    guard let content else { throw PlainError("This change is a deletion.") }
    var note = original ?? NoteBuffer()
    note.id = id
    note.title = content.title
    note.language = content.language
    note.setHashtags(content.hashtags)
    let changed = note.blockBreaks != content.blockBreaks || !note.text.utf8.elementsEqual(content.text.utf8)
    note.text = content.text
    note.setBlockBreaks(content.blockBreaks)
    note.touch(content: changed)
    return note
  }
}

struct DriveMerge: Sendable {
  var records = [UUID: DriveRecord]()
  var changes = [DriveChange]()
  var conflicts = 0
  var needsWrite = false

  // UUIDs identify concurrent edits. No decision depends on wall clocks or file dates.
  init(
    writer: UUID, local: [NoteBuffer], deleted: Set<UUID>, snapshots: [DriveSnapshot],
    trash: Set<UUID> = []
  ) throws {
    var base = [UUID: DriveRecord]()
    var candidates = [UUID: [DriveRecord]]()
    for snapshot in snapshots {
      let index = try snapshot.index()
      if snapshot.writer == writer {
        base = index
      } else {
        for entry in index.values { candidates[entry.id, default: []].append(entry) }
      }
    }
    var live = [UUID: VersionContent]()
    for note in local { live[note.id] = VersionContent(note) }
    for id in Set(base.keys).union(live.keys) {
      let prior = base[id]
      if let prior, prior.content == live[id] || (live[id] == nil && !deleted.contains(id)) {
        candidates[id, default: []].append(prior)
      } else {
        var clock = prior?.clock ?? [:]
        clock[writer, default: 0] += 1
        candidates[id, default: []].append(
          DriveRecord(id: id, content: live[id], clock: clock, edit: UUID()))
      }
    }

    var copies = [DriveRecord]()
    for (id, entries) in candidates {
      try Task.checkCancellation()
      let tips = entries.filter { current in
        !entries.contains { $0.covers(current) && !current.covers($0) }
      }.sorted { a, b in
        // A simultaneous edit survives a delete.
        if (a.content == nil) != (b.content == nil) { return a.content != nil }
        return a.edit.uuidString < b.edit.uuidString
      }
      guard var winner = tips.first else { continue }
      var seen = [winner.content]
      for tip in tips.dropFirst() {
        winner.clock.merge(tip.clock, uniquingKeysWith: max)
        guard var content = tip.content, !seen.contains(content) else { continue }
        seen.append(content)
        content.title += " (conflict copy)"
        // The losing edit is globally unique. All peers derive the same copy even offline.
        copies.append(DriveRecord(id: tip.edit, content: content, clock: [tip.edit: 1], edit: id))
      }
      records[id] = winner
    }
    for copy in copies where records[copy.id] == nil {
      records[copy.id] = copy
      conflicts += 1
    }
    // Save copies first. An interrupted pass must never overwrite the only copy of an edit.
    for record in records.values where record.content != live[record.id] {
      // Unknown absence is never a deletion. Don't overwrite a pre-existing local trash item.
      if live[record.id] == nil, base[record.id] == nil,
        deleted.contains(record.id) || trash.contains(record.id)
      {
        continue
      }
      if live[record.id] == nil, let prior = base[record.id], prior.content == record.content {
        continue
      }
      changes.append(DriveChange(id: record.id, content: record.content))
    }
    changes.sort { live[$0.id] == nil && live[$1.id] != nil }
    needsWrite = base != records
  }
}
