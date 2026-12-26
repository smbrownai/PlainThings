import PlainThingsCore
import SwiftUI

struct UnlockView: View {
  let library: Library
  @State private var recovery = ""
  @State private var rescue = false
  @State private var authentication = false

  var body: some View {
    VStack(spacing: 18) {
      Image(systemName: "lock.fill").font(.largeTitle)
      Text("Plain Things is locked").font(.title2.bold())
      if library.busy {
        ProgressView()
      } else if library.ready {
        Button("Retry Lock") { Task { await library.lock() } }
      } else if rescue {
        Text(
          "Recovery replaces this iPad’s local key. With authentication off, anyone using the unlocked iPad can open the library."
        )
        Toggle("Require device authentication", isOn: $authentication).disabled(
          !library.keys.authenticationAvailable)
        SecureField("Recovery key", text: $recovery).textFieldStyle(.roundedBorder)
          .textInputAutocapitalization(.never)
        Button("Recover Library") {
          let value = recovery
          recovery = ""
          Task { await library.open(recovery: value, requireAuthentication: authentication) }
        }.disabled(recovery.isEmpty)
        Button("Cancel") {
          recovery = ""
          rescue = false
        }
      } else {
        Button("Unlock") { Task { await library.open(unlock: true) } }.buttonStyle(
          .borderedProminent)
        Button("Use Recovery Key") {
          authentication = library.keys.authenticationAvailable
          rescue = true
        }
      }
    }.frame(maxWidth: 420).padding()
  }
}

struct StorageView: View {
  let library: Library
  @State private var recovery: LibraryRecoveryKey?
  @State private var confirmed = false
  @State private var authenticate = false
  @State private var action = ""
  @State private var export = false
  @State private var rotating = false
  @State private var rotationKey = ""

  var body: some View {
    Form {
      Section { DriveSettings(host:library) }
      if let value = library.header {
        Section("Library protection") {
          Label("Encrypted on this iPad", systemImage: "lock.shield")
          Text(value.requiresAuthentication
            ? "Device authentication required"
            : "Keychain only · anyone using this unlocked iPad can open the library.")
          if value.retiringKeyIDs != nil {
            Text("Older Keychain entries may still protect a copy of your key. You can use your buffers. Rotate the key or finish cleanup before changing protection settings.")
              .font(.footnote)
            Button("Retry Removing Previous Keys") { library.run { try await library.retryKeyCleanup() } }
          }
          Button("Rotate Encryption Key…") { rotating = true }
            .alert("Rotate encryption key", isPresented: $rotating) {
              SecureField("Current recovery key (PT1-…)", text: $rotationKey)
                .privacySensitive().textInputAutocapitalization(.never).autocorrectionDisabled()
              Button("Cancel", role: .cancel) { rotationKey = "" }
              Button("Rotate Key") {
                let text = rotationKey
                rotationKey = ""
                library.run { try await library.rotateLibraryKey(recoveryText: text) }
              }.disabled(rotationKey.isEmpty)
            } message: {
              Text("Enter your current recovery key to re-encrypt buffers, deleted items, recovery files and version history. Allow space for a second copy. Your recovery key and device authentication settings stay the same. Old Keychain entries may still unlock earlier backups.")
            }
            .onDisappear { rotationKey = ""; rotating = false }
          Button(
            value.requiresAuthentication
              ? "Remove Authentication" : "Require Face ID, Touch ID or Passcode"
          ) {
            library.run {
              defer { library.keys.cancel() }
              let key = try await library.keys.read(value)
              try await library.reprotect(
                key, old: value, authenticate: !value.requiresAuthentication, recovering: false)
            }
          }.disabled(value.retiringKeyIDs != nil || (!value.requiresAuthentication && !library.keys.authenticationAvailable))
          Button("Lock Now") { Task { await library.lock() } }
          Button("Turn Off Encryption", role: .destructive) { action = "Turn Off Encryption" }
            .disabled(library.history.exists || value.retiringKeyIDs != nil)
        }
        Section("Encrypted version history") {
          Toggle(
            "Save Versions",
            isOn: Binding(
              get: { library.history.settings.enabled },
              set: { configure($0, library.history.settings.retentionDays) }))
          if library.history.exists {
            Picker(
              "Keep automatic versions",
              selection: Binding(
                get: { library.history.settings.retentionDays },
                set: { configure(library.history.settings.enabled, $0) })
            ) {
              ForEach([7, 30, 90, 365], id: \.self) { Text("\($0) days") }
            }
            Text(
              "Named versions are kept until deleted. Pausing leaves the archive in place. Delete it before turning off encryption."
            ).font(.footnote)
            Button("Delete All Versions", role: .destructive) { action = "Delete All Versions" }
          }
        }
      } else if let recovery {
        Section("Keep this recovery key somewhere safe") {
          Text(
            "You need it to recover an encrypted library if the device key is lost. Store it separately from the app and any library backups."
          )
          Text(recovery.text).monospaced().privacySensitive().textSelection(.disabled)
          Button("Copy Recovery Key") { library.copyPrivateKey(recovery.text) }
          Text("Copies stay on this iPad for up to 60 seconds.").font(.footnote)
          Button("Export Recovery Key") { export = true }
          Toggle("I saved my recovery key", isOn: $confirmed)
          Toggle("Require device authentication", isOn: $authenticate).disabled(
            !library.keys.authenticationAvailable)
          Button("Encrypt Library") {
            library.run {
              try await library.encrypt(recovery, authenticate: authenticate)
              self.recovery = nil
            }
          }.disabled(!confirmed)
        }
        .fileExporter(
          isPresented: $export, document: TextExport(text: recovery.text), contentType: .plainText,
          defaultFilename: "Plain Things Recovery Key.txt"
        ) { result in
          if case .failure(let error) = result { library.notice = error.localizedDescription }
        }
      } else {
        Section("Local library") {
          Text(
            "Buffers, conversations and deleted items are stored on this iPad. Encryption also enables optional version history."
          )
          Button("Set Up Encryption") {
            confirmed = false
            recovery = LibraryRecoveryKey()
          }
        }
      }
      Section { LibraryStorageView(root: library.store.root, libraryBusy: library.busy) }
    }
    .confirmationDialog(
      action, isPresented: Binding(get: { !action.isEmpty }, set: { if !$0 { action = "" } }),
      titleVisibility: .visible
    ) {
      if action == "Delete All Versions" {
        Button("Permanently Delete All Versions", role: .destructive) {
          library.run {
            try await library.store.deleteAllVersions()
            library.history = try await library.store.versionHistoryState()
          }
        }
      } else if let value = library.header {
        Button("Decrypt All Local Buffers", role: .destructive) {
          library.run {
            defer { library.keys.cancel() }
            try library.checkKeyCleanup()
            _ = try await library.keys.read(value)
            do { try await library.store.disableEncryption() } catch {
              library.closing = true
              throw error
            }
            library.header = nil
            try library.keys.remove(value)
          }
        }
      }
    }
  }

  func configure(_ enabled: Bool, _ days: Int) {
    library.run {
      let starting = enabled && !library.history.settings.enabled
      try await library.store.configureVersionHistory(.init(enabled: enabled, retentionDays: days))
      library.header = try await library.store.protectionStatus()
      library.history = try await library.store.versionHistoryState()
      if starting {
        for note in library.notes {
          try Task.checkCancellation()
          try await library.checkpoint(note, reason: .initial)
        }
      }
      if enabled { try await library.store.retainVersions() }
    }
  }
}

struct VersionsView: View {
  let library: Library
  let note: NoteBuffer
  @State private var label = ""
  @State private var records = [SavedVersion]()
  @State private var chosen: SavedVersion?
  @State private var version: VersionContent?
  @State private var diff: String?
  @State private var comparison: Task<Void, Never>?
  @State private var deleting = false
  @State private var restoring = false

  private var isCurrent: Bool {
    library.panel == .versions && library.current == note && !library.closing
  }

  var body: some View {
    List {
      if !library.history.exists {
        Text("Enable library encryption and Save Versions in Storage to start a local timeline.")
        Button("Open Storage") { library.openSettings(.storage) }
      } else {
        if library.history.settings.enabled {
          Section {
            TextField("Version name", text: $label)
            Button("Save Version") {
              library.run {
                try await library.store.checkpoint(note, label: label, reason: .saved)
                label = ""
                try await reload()
              }
            }
          }
        } else {
          Text("History is paused. Resume it in Storage before restoring in place.")
        }
        if let chosen, let version {
          Section("Preview · \(chosen.date.formatted())") {
            Text(version.title).bold()
            Text(version.text).monospaced().textSelection(.enabled)
            DisclosureGroup("Compare with current buffer") {
              Text(diff ?? note.text).monospaced().textSelection(.enabled)
            }
            Button("Open as New Buffer") {
              library.add(
                NoteBuffer(title: version.title, text: version.text, language: version.language, blockBreaks: version.blockBreaks, hashtags: version.hashtags))
            }
            Button("Restore This Version") { restoring = true }.disabled(
              !library.history.settings.enabled)
            Button("Delete Version", role: .destructive) { deleting = true }
          }
          .confirmationDialog(
            "Replace current text, language and title? A safety version will be saved.",
            isPresented: $restoring, titleVisibility: .visible
          ) {
            Button("Restore") {
              library.run {
                try await library.replace(
                  note, text: version.text, reason: .beforeRestore, metadata: version)
              }
            }
          }
          .confirmationDialog(
            "Permanently delete this version?", isPresented: $deleting, titleVisibility: .visible
          ) {
            Button("Delete", role: .destructive) {
              library.run {
                try await library.store.deleteVersion(chosen)
                try await reload()
              }
            }
          }
        }
        Section("Timeline") {
          ForEach(records) { record in
            Button {
              guard !library.busy, isCurrent else { return }
              library.run {
                let content: VersionContent
                do {
                  content = try await library.store.versionContent(record)
                } catch {
                  guard !Task.isCancelled, isCurrent else { throw CancellationError() }
                  throw error
                }
                let source = note.text
                let difference = try await workspaceResult(whileCurrent: { isCurrent }) {
                  VersionComparison.unified(old: content.text, new: source)
                }
                diff = difference
                version = content
                chosen = record
              }
              comparison = library.work
            } label: {
              VStack(alignment: .leading) {
                Text(record.label ?? record.reason.rawValue.capitalized)
                Text(record.date.formatted()).font(.caption).foregroundStyle(.secondary)
              }
            }
          }
        }
      }
    }.onDisappear { comparison?.cancel() }
    .task(id: note.revision) {
      if library.history.exists {
        do { try await reload() } catch {
          if !Task.isCancelled && isCurrent { library.notice = error.localizedDescription }
        }
      }
    }
  }
  func reload() async throws {
    chosen = nil
    version = nil
    diff = nil
    let next = try await library.store.versions(note.id)
    guard !Task.isCancelled, isCurrent else { return }
    records = next
  }
}

struct TrashView: View {
  let library: Library
  @State private var items: [NoteBuffer] = []
  @State private var removing: NoteBuffer?
  var body: some View {
    List {
      if items.isEmpty { Text("Recently Deleted is empty.") }
      ForEach(items) { note in
        HStack {
          Text(note.title)
          Spacer()
          Button("Restore") {
            library.run {
              let restored = try await library.store.restore(note)
              library.add(restored.buffer)
              if !restored.notices.isEmpty {
                library.notice = restored.notices.joined(separator: "\n")
              }
            }
          }
          Button("Erase", role: .destructive) { removing = note }
        }.buttonStyle(.borderless)
      }
    }.task {
      do {
        let deleted = try await library.store.deleted()
        guard !Task.isCancelled, library.panel == .trash else { return }
        items = deleted
      } catch {
        if !Task.isCancelled && library.panel == .trash { library.notice = error.localizedDescription }
      }
    }
    .confirmationDialog(
      "Erase this buffer and all its saved versions permanently?",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      titleVisibility: .visible, presenting: removing
    ) { item in
      Button("Delete Permanently", role: .destructive) {
        library.run {
          try await library.store.permanentlyDelete(item, includingVersions: true)
          items.removeAll { $0.id == item.id }
        }
      }
    }
  }
}
