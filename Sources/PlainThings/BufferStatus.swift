import Foundation
import PlainThingsCore
import SwiftUI

struct BufferCounts: Equatable, Sendable {
  let lines: Int
  let words: Int
  let characters: Int

  init(_ text: String) throws {
    var lineCount = 1
    var characterCount = 0
    // Swift counts extended graphemes, including CRLF as one newline.
    for character in text {
      if characterCount.isMultiple(of: 4096) { try Task.checkCancellation() }
      characterCount += 1
      if character.isNewline { lineCount += 1 }
    }
    var wordCount = 0
    text.enumerateSubstrings(
      in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]
    ) {
      _, _, _, stop in
      if Task.isCancelled {
        stop = true
        return
      }
      wordCount += 1
    }
    try Task.checkCancellation()
    lines = lineCount
    characters = characterCount
    words = wordCount
  }

  static func fileSize(_ bytes: Int, compact: Bool = false, locale: Locale = .current) -> String {
    guard bytes >= 1_000 else {
      return compact ? "\(bytes)B" : "\(bytes) \(bytes == 1 ? "byte" : "bytes")"
    }
    let megabytes = bytes >= 1_000_000
    // Round halfway values up in integer bytes before formatting for the device locale.
    let step = megabytes ? 100_000 : 100
    let tenths = bytes / step + (bytes % step >= step / 2 ? 1 : 0)
    let number = (Double(tenths) / 10).formatted(.number.precision(.fractionLength(1)).locale(locale))
    let unit = megabytes ? "M" : "K"
    return compact ? "\(number)\(unit)" : "\(number) \(unit)B"
  }

  var summary: String {
    func count(_ value: Int, _ unit: String) -> String {
      "\(value.formatted()) \(unit)\(value == 1 ? "" : "s")"
    }
    return [
      count(lines, "line"), count(words, "word"), count(characters, "character"),
    ].joined(separator: " · ")
  }
}

extension NoteBuffer {
  var sidebarDetail: String {
    "\(language.rawValue) · \(BufferCounts.fileSize(text.utf8.count, compact: true))"
  }
}

struct BufferStatus: View {
  let note: NoteBuffer
  let dirty: Bool
  let failed: Bool
  let drive: DriveController
  private struct Key: Equatable {
    let id: UUID
    let revision: Int
  }
  @State private var counts: BufferCounts?
  @State private var countedID: UUID?

  private var labels: some View {
    HStack(spacing: 6) {
      if failed {
        Label("Save failed", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
      } else {
        Text(dirty ? "Saving…" : "Saved locally")
      }
      if let state = drive.bufferState(note) {
        Text("·").accessibilityHidden(true)
        Text(state.rawValue).accessibilityIdentifier("bufferSyncState")
      }
    }
  }

  var body: some View {
    let summary = countedID == note.id ? counts?.summary : nil
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        labels.fixedSize()
        Spacer(minLength: 0)
        Text(summary ?? "Counting…").fixedSize()
      }
      VStack(alignment: .leading, spacing: 3) {
        labels
        Text(summary ?? "Counting…")
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
    .font(.caption).monospacedDigit()
    .fixedSize(horizontal: false, vertical: true)
    .task(id: Key(id: note.id, revision: note.contentRevision)) {
      let text = note.text
      let id = note.id
      do {
        if countedID == id { try await Task.sleep(for: .milliseconds(160)) }
        try Task.checkCancellation()
        let worker = Task.detached(priority: .utility) { try BufferCounts(text) }
        let result = try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          worker.cancel()
        }
        try Task.checkCancellation()
        countedID = id
        counts = result
      } catch { /* A newer edit or buffer selection superseded this count. */  }
    }
  }
}
