import SwiftUI
import PlainThingsCore
import UniformTypeIdentifiers

struct LibraryStorageControls: View {
    @Bindable var model: AppModel
    @State private var confirmDisable = false
    @State private var rotating = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Buffer protection").font(.headline)
            SettingsRow("Encrypt buffers on this Mac") {
                Toggle("Encrypt buffers on this Mac", isOn: Binding(get: { model.protection != nil }, set: { enabled in
                    if enabled { Task { await model.prepareEncryption() } } else { confirmDisable = true }
                })).labelsHidden().toggleStyle(.switch).disabled(model.securityBusy)
                    .accessibilityIdentifier("storage.encrypt")
                    .disabled(model.versionState.exists || model.versionBusy || model.protection?.retiringKeyIDs != nil)
            }
            if let protection = model.protection {
                SettingsRow("Require authentication") {
                    Toggle("Require authentication", isOn: Binding(get: { protection.requiresAuthentication }, set: { enabled in
                        Task { await model.changeAuthentication(enabled) }
                    })).labelsHidden().toggleStyle(.switch).disabled(model.securityBusy)
                        .disabled(protection.retiringKeyIDs != nil)
                        .accessibilityIdentifier("storage.authentication")
                }
                if protection.retiringKeyIDs != nil {
                    Text("An older Keychain entry may still protect a copy of your library key under its previous settings. You can use your buffers. Rotate the encryption key to keep these entries in place and change protection settings again.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Button("Retry Removing Previous Keys") { Task { await model.retryKeyCleanup() } }
                        .disabled(model.securityBusy)
                }
                Button("Rotate Encryption Key…") { rotating = true }
                    .disabled(model.securityBusy || model.versionBusy || !model.canEdit)
                    .sheet(isPresented: $rotating) { RotationView(model: model) }
                Text(protection.requiresAuthentication
                     ? "Authentication is required at launch and after Lock Buffers, sleep, screen lock or switching users. Use your Mac password, Touch ID or another method supported by macOS."
                     : "Authentication is off. Buffers reopen automatically after launch, wake or returning to your unlocked session. Lock Buffers can be opened without an authentication prompt.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack { Button("Lock Buffers") { Task { await model.lockBuffers() } }.disabled(model.securityBusy); Spacer(); Text("Recovery key configured").font(.caption).foregroundStyle(.secondary) }
                Text("Your recovery key was shown during setup. Keep it separately from your encrypted library. Locking clears Undo history and the unsent AI draft.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Encrypts buffer text, titles, AI history, previous saves, Recently Deleted and Recovery files. You will save a recovery key before conversion begins.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.securityBusy { ProgressView("Updating library protection…").controlSize(.small) }
            if !model.securityStatus.isEmpty { Text(model.securityStatus).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            Divider()
            VersionStorageControls(model: model)
        }
        .confirmationDialog("Turn off buffer encryption?", isPresented: $confirmDisable, titleVisibility: .visible) {
            Button(model.protection?.requiresAuthentication == true ? "Authenticate and Decrypt Buffers" : "Decrypt Buffers", role: .destructive) { Task { await model.disableEncryption() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(model.protection?.requiresAuthentication == true ? "Managed buffer files will become readable on disk. Existing data is preserved; authentication is required before conversion." : "Managed buffer files will become readable on disk. Existing data is preserved; no authentication prompt is required while Require authentication is off.") }
    }
}

private struct RotationView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var recovery = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rotate encryption key").font(.title2.bold())
            Text("Enter your current recovery key. Plain Things will keep it and your authentication setting, then re-encrypt buffers, previous saves, Recently Deleted, Recovery and version history with a new library key.")
            Text("You’ll need space for a second encrypted copy during rotation. Old Keychain entries will stay in place. They may still unlock earlier backups.")
            SecureField("Current recovery key (PT1-…)", text: $recovery)
                .textFieldStyle(.roundedBorder).privacySensitive()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Rotate Key") {
                    let value = recovery
                    recovery = ""
                    dismiss()
                    Task { await model.rotateLibraryKey(recoveryText: value) }
                }.disabled(recovery.isEmpty || model.securityBusy)
            }
        }.padding(24).frame(width: 490).fixedSize(horizontal: false, vertical: true)
            .onDisappear { recovery = "" }
    }
}

struct EncryptionRecoverySetupView: View {
    static func copyStatus(_ copied: Bool) -> String {
        copied ? "Copied on this Mac for up to 60 seconds. Clipboard managers may retain copies."
            : "Could not copy the recovery key. Try again or save it to a file."
    }
    @Bindable var model: AppModel
    @State private var saved = false
    @State private var status = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Save your recovery key").font(.title2.bold())
            Text("This key can unlock your encrypted library if this Mac’s local key is lost. Anyone with the key and library files can read them. Save it separately; Plain Things cannot retrieve this secret later.")
                .fixedSize(horizontal: false, vertical: true)
            if let setup = model.encryptionSetup {
                Text(setup.recoveryText).font(.system(.body, design: .monospaced)).privacySensitive()
                    .fixedSize(horizontal: false, vertical: true).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Button("Copy Recovery Key") { status = Self.copyStatus(model.copyRecoveryKey(setup.recoveryText)) }
                    Button("Save Recovery Key…") { save(setup) }
                }
            }
            Toggle("I have saved this recovery key in a safe place", isOn: $saved)
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Cancel") { model.cancelEncryptionSetup() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Enable Encryption") { Task { await model.enableEncryption() } }.keyboardShortcut(.defaultAction).disabled(!saved)
            }
        }.padding(24).frame(width: 520).disabled(model.securityBusy)
    }
    private func save(_ setup: LibraryEncryptionSetup) {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "Plain Things Recovery Key.txt"; panel.allowedContentTypes = [.plainText]
        model.trackSecurityFilePanel(panel); defer { model.trackSecurityFilePanel(nil) }
        guard panel.runModal() == .OK, !model.isLocked, !model.isShielded, model.encryptionSetup === setup, let url = panel.url else { return }
        let root = model.store.root.standardizedFileURL.resolvingSymlinksInPath().path
        guard !url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root + "/") else { status = "Choose a location outside the Plain Things library."; return }
        do {
            let text = "Plain Things Recovery Key\nLibrary: \(setup.protection.libraryID.uuidString)\n\n\(setup.recoveryText)\n\nKeep this key separately from your encrypted library. Anyone with both can read the buffers.\n"
            try RecoveryKeyExport.write(text, to: url, libraryRoot: model.store.root)
            saved = true; status = "Recovery key saved."
        } catch { status = "Could not save the recovery key. Choose another location before continuing." }
    }
}

struct LockedLibraryView: View {
    @Bindable var model: AppModel
    @State private var recover = false
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.fill").font(.system(size: 40)).foregroundStyle(.secondary)
            Text(model.isShielded ? "Locking buffers…" : "Buffers locked").font(.title2.bold())
            Text("Unlock to open your local library.").foregroundStyle(.secondary)
            if model.securityBusy || model.isShielded { ProgressView().controlSize(.small) }
            else {
                Button("Unlock Buffers") { Task { await model.unlockLibrary() } }.keyboardShortcut(.defaultAction)
                Button("Use Recovery Key…") { recover = true }
            }
            if !model.securityStatus.isEmpty { Text(model.securityStatus).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440) }
        }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: WorkspacePalette.editor))
            .accessibilityLabel("Locked library")
            .sheet(isPresented: $recover) { RecoverLibraryView(model: model) }
            .onChange(of: model.isShielded) { _, value in if value { recover = false } }
    }
}

private struct RecoverLibraryView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var requireAuthentication = true
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Recover your buffers").font(.title2.bold())
            Text("Enter the recovery key saved during encryption setup. This restores a new local key protector; it does not replace the buffer files with an empty library.").fixedSize(horizontal: false, vertical: true)
            SecureField("Recovery key (PT1-…)", text: $text).textFieldStyle(.roundedBorder).privacySensitive()
            Toggle("Require authentication on this Mac", isOn: $requireAuthentication)
            Text("When on, native authentication is required to protect the key and for every unlock. When off, launch and wake/session return reopen buffers through this Mac’s Keychain without a Plain Things authentication prompt.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.securityStatus.isEmpty { Text(model.securityStatus).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Cancel") { text = ""; dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Recover Library") { let value = text; text = ""; Task { await model.recoverLibrary(text: value, requireAuthentication: requireAuthentication); if !model.isLocked { dismiss() } } }
                    .keyboardShortcut(.defaultAction).disabled(text.isEmpty || model.securityBusy)
            }
        }.padding(24).frame(width: 500).disabled(model.securityBusy)
            .onDisappear { text = "" }
    }
}
