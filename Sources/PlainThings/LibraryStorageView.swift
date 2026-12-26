import PlainThingsCore
import SwiftUI

struct LibraryStorageView: View {
    let root: URL
    let libraryBusy: Bool
    @State private var usage: LibraryStorageUsage?
    @State private var measuring = false
    @State private var failed = false
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Local storage").font(.headline)
                Spacer()
                Button {
                    refresh += 1
                } label: {
                    Label("Refresh storage usage", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Refresh storage usage")
                .disabled(measuring || libraryBusy)
            }
            if let usage {
                LabeledContent("Buffers", value: BufferCounts.fileSize(usage.buffers))
                LabeledContent("Version history", value: BufferCounts.fileSize(usage.versions))
                LabeledContent("Recovery files", value: BufferCounts.fileSize(usage.recovery))
                LabeledContent("Recently Deleted", value: BufferCounts.fileSize(usage.deleted))
                LabeledContent("Other library files", value: BufferCounts.fileSize(usage.other))
                Divider()
                LabeledContent("Total on disk", value: BufferCounts.fileSize(usage.total)).bold()
                Text("Estimated space used by local library files, including conversations and previous saves. iCloud copies are excluded.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if failed {
                Text("Couldn’t calculate storage usage. Try refreshing.").foregroundStyle(.secondary)
            } else {
                ProgressView("Calculating storage…").controlSize(.small)
            }
        }
        .monospacedDigit()
        .onChange(of: libraryBusy) {
            if !libraryBusy { refresh += 1 }
        }
        .task(id: refresh) {
            measuring = true
            failed = false
            defer { if !Task.isCancelled { measuring = false } }
            do {
                let snapshot = try await LibraryStorageUsage.measure(at: root)
                if !Task.isCancelled { usage = snapshot }
            } catch {
                guard !Task.isCancelled else { return }
                usage = nil
                failed = true
            }
        }
    }
}
