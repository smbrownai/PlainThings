import SwiftUI
import AppKit
import PlainThingsCore

struct VersionHistoryView: View {
    @Bindable var model: AppModel
    let bufferID: UUID
    @State private var selected: UUID?
    @State private var name = ""
    @State private var compare = false
    @FocusState private var naming: Bool
    private var current: NoteBuffer? { model.buffers.first { $0.id == bufferID } }
    private var version: SavedVersion? { model.versionEntries.first { $0.id == selected } }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { model.closeVersions() } label: { Label("Back to app", systemImage: "arrow.left") }
                Spacer(); Label("Encrypted local history", systemImage: "lock.fill").foregroundStyle(.secondary)
            }.padding(16)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(current?.title ?? model.versionEntries.first?.title ?? "Buffer").font(.headline).lineLimit(2)
                    HStack {
                        TextField("Version name (optional)", text: $name).textFieldStyle(.roundedBorder).focused($naming)
                        Button("Save") { Task { await model.saveVersion(bufferID, name: name); name = "" } }
                            .disabled(!model.versionState.settings.enabled || model.versionBusy)
                    }
                    List(model.versionEntries, selection: $selected) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.label ?? title(item.reason)).fontWeight(item.isNamed ? .semibold : .regular).lineLimit(2)
                            Text(item.date, format: .dateTime.month().day().hour().minute().second()).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 3).tag(item.id)
                    }.listStyle(.plain)
                    if model.versionEntries.isEmpty { Text("No saved versions. Enable recording in Storage to begin.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    Button("Storage settings") { model.openSettings(.storage) }
                }.padding(16).frame(width: 260)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(version?.label ?? "Saved version").font(.headline).lineLimit(1)
                        Spacer()
                        if version != nil {
                            Menu { Button("Delete Saved Version…", role: .destructive) { confirmDelete = true } }
                            label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).frame(width: 24).accessibilityLabel("Saved version actions")
                        }
                        Toggle("Compare", isOn: $compare).toggleStyle(.checkbox).disabled(model.versionPreview == nil)
                    }
                    if let preview = model.versionPreview {
                        if compare, let current {
                            if let difference = VersionComparison.unified(old: preview.text, new: current.text) {
                                Text("− Saved version   + Current buffer").font(.caption).foregroundStyle(.secondary)
                                HistoryText(text: difference)
                            } else {
                                Text("Large text: saved version on the left, current buffer on the right.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                HStack { HistoryText(text: preview.text); Divider(); HistoryText(text: current.text) }
                            }
                        } else { HistoryText(text: preview.text) }
                        HStack {
                            Button("Restore This Version…") { confirmRestore = true }.disabled(current == nil || model.versionBusy || !model.versionState.settings.enabled)
                            Button("Open as New Buffer") { if let version { Task { await model.restoreVersion(version, asNew: true) } } }.disabled(model.versionBusy)
                        }.controlSize(.small)
                    } else {
                        ContentUnavailableView("Select a version", systemImage: "clock.arrow.circlepath", description: Text("Saved text stays on this Mac and is decrypted only while buffers are unlocked."))
                    }
                    if !model.versionStatus.isEmpty { Text(model.versionStatus).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.background(Color(nsColor: .windowBackgroundColor))
        .task(id: bufferID) { await model.loadVersions(bufferID); naming = model.versionSaveFocus }
        .task(id: selected) { if let version { await model.previewVersion(version) } else { model.versionPreview = nil } }
        .confirmationDialog("Restore this saved version?", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("Save Current Version and Restore") { if let version { Task { await model.restoreVersion(version) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Current text is saved as a checkpoint first. Conversation history and GitHub links are kept. The restored text can be undone in the editor.") }
        .confirmationDialog("Delete this saved version?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Saved Version", role: .destructive) { if let version { Task { await model.removeVersion(version); selected = nil } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Current buffer text and other saved versions are kept. External backups are unchanged.") }
        .onDisappear { name = ""; selected = nil }
    }
    @State private var confirmRestore = false
    @State private var confirmDelete = false
    private func title(_ reason: VersionReason) -> String {
        switch reason { case .automatic: "Automatic version"; case .initial: "History enabled"; case .saved: "Saved version"; case .beforeAI: "Before AI change"; case .beforeRestore: "Before restore"; case .beforeDelete: "Before deletion" }
    }
}

struct HistoryText: NSViewRepresentable {
    let text: String
    @AppStorage("fontSize") private var fontSize = 14.0
    @AppStorage("editorFont") private var font = EditorFontChoice.jetBrainsMono.rawValue
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true
        let view = NSTextView(); view.isEditable = false; view.isSelectable = true; view.isRichText = false; view.allowsUndo = false
        view.isVerticallyResizable = true; view.autoresizingMask = [.width]; view.textContainerInset = .init(width: 12, height: 12)
        view.textContainer?.widthTracksTextView = true; view.setAccessibilityLabel("Read-only saved version")
        scroll.documentView = view; return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        if view.string != text { view.string = text }
        view.font = EditorFont.font(size: fontSize, choice: .saved(font))
        view.textColor = .textColor; view.backgroundColor = .textBackgroundColor
    }
    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) { (scroll.documentView as? NSTextView)?.string = ""; scroll.documentView = nil }
}

struct VersionStorageControls: View {
    @Bindable var model: AppModel
    @State private var removeAll = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Encrypted version history").font(.headline)
            SettingsRow("Record local versions") {
                Toggle("Record local versions", isOn: Binding(get: { model.versionState.settings.enabled }, set: { value in Task { await model.configureVersions(enabled: value) } }))
                    .labelsHidden().toggleStyle(.switch).disabled(model.protection == nil || model.versionBusy)
                    .accessibilityIdentifier("storage.versions")
            }
            Text("Keeps encrypted text, titles and language settings in a local Git archive. No GitHub transfer or developer tools are required. Conversations and credentials are excluded.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.protection == nil { Text("Enable buffer encryption first. Your existing recovery key also recovers saved versions.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if model.versionState.exists {
                SettingsRow("Keep automatic versions") {
                    Picker("Keep automatic versions", selection: Binding(get: { model.versionState.settings.retentionDays }, set: { days in Task { await model.configureVersions(days: days) } })) {
                        ForEach([7,30,90,365], id: \.self) { Text("\($0) days").tag($0) }
                    }.labelsHidden().frame(width: 130).disabled(model.versionBusy)
                }
                Text("Named versions are kept until explicitly removed. Pausing recording keeps all saved versions encrypted. Archive: \(ByteCountFormatter.string(fromByteCount: model.versionState.bytes, countStyle: .file)).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Browse Saved Buffers…") { Task { await model.openVersionCatalog() } }
                HStack {
                    Button("Retry / Check History") { Task { await model.retryVersions() } }
                    Spacer()
                    Button("Delete All Saved Versions…", role: .destructive) { removeAll = true }
                }.disabled(model.versionBusy)
                Text("Before turning off buffer encryption, remove this archive or back up the complete protected library separately, then remove it. Deleting versions does not erase external backups or system snapshots.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.versionBusy { ProgressView().controlSize(.small) }
            if !model.versionStatus.isEmpty { Text(model.versionStatus).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
        }.task { await model.refreshVersionState() }
            .confirmationDialog("Delete all saved versions?", isPresented: $removeAll, titleVisibility: .visible) {
                Button("Delete All Saved Versions", role: .destructive) { Task { await model.removeAllVersions() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("This removes the encrypted local archive and stops recording. Current buffers remain unchanged. External backups are not removed.") }
    }
}


struct VersionCatalogView: View {
    @Bindable var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button { model.closeVersions() } label: { Label("Back to app",systemImage:"arrow.left") }
                Spacer(); Label("Saved buffers",systemImage:"lock.fill").font(.headline)
            }
            Text("Includes retained versions of deleted buffers. Open a saved version as a new buffer to recover its text.").foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            List(model.versionCatalog) { item in
                Button { model.openVersions(item.bufferID) } label: {
                    HStack {
                        Text(item.title).lineLimit(1);Spacer()
                        if !model.buffers.contains(where:{$0.id == item.bufferID}) { Text("Deleted buffer").foregroundStyle(.secondary) }
                        Text(item.date,format:.dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
                        Image(systemName:"chevron.right")
                    }.padding(.vertical,6).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.listStyle(.plain)
            if model.versionCatalog.isEmpty { Text("No saved buffers.").foregroundStyle(.secondary) }
            if !model.versionStatus.isEmpty { Text(model.versionStatus).font(.caption).foregroundStyle(.secondary) }
        }.padding(20).background(Color(nsColor:.windowBackgroundColor))
    }
}
