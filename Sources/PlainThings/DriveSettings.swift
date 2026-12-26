import PlainThingsCore
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit

extension Library {
  static func keyCopyOptions(now: Date) -> [UIPasteboard.OptionsKey: Any] {
    [.localOnly: true, .expirationDate: now.addingTimeInterval(60)]
  }

  func copyPrivateKey(_ text: String) {
    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]],
      options: Self.keyCopyOptions(now: Date()))
  }
}
#endif

struct DriveSettings: View {
  let host: AppModel
  private var drive: DriveController { host.drive }
  @State private var creating = false
  @State private var pairing = false
  @State private var code = ""
  @State private var saved = false
  @State private var choosing = false
  @State private var disconnecting = false
  @State private var error = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("Encrypted iCloud Drive sync", systemImage: "icloud").font(.headline)
      Text(
        "Sync Quick Access pins and order, buffer titles, text and languages through a dedicated iCloud Drive folder. Each device keeps its local library, protection settings, conversations, GitHub links and version history."
      ).font(.callout)
      if drive.connected {
        Text(
          drive.enabled
            ? "On · Checks every 20 seconds while open and unlocked" : "Paused on this device"
        ).font(.subheadline)
        if let last = drive.lastCheck { Text("Last check \(last.formatted())").font(.caption) }
        HStack {
          if drive.enabled {
            Button("Sync Now") { drive.sync(host, manual: true) }.disabled(drive.running)
          }
          Button(drive.enabled ? "Pause" : "Resume") {
            drive.pause(drive.enabled)
            if drive.enabled { drive.sync(host) }
          }
          Button("Disconnect", role: .destructive) { disconnecting = true }.disabled(drive.running)
        }
        .confirmationDialog(
          "Remove this device’s connection and sync key? Keep your saved key to reconnect. Both local and cloud files will remain.",
          isPresented: $disconnecting, titleVisibility: .visible
        ) {
          Button("Disconnect", role: .destructive) { drive.disconnect() }
        }
      } else if pairing {
        Text(
          "Choose the same private folder in iCloud Drive on both devices. Other folders may stay local or use a different provider. Never put your sync key in this folder."
        ).font(.callout)
        Text(
          "Existing libraries merge by buffer identity. Concurrent edits keep both texts. Deleting a synced buffer moves unchanged copies to Recently Deleted on other devices. Local copies are readable unless you enable local encryption."
        ).font(.callout)
        if creating {
          Text(
            "Save this sync key in your password manager. You’ll need it on your other device. It is separate from your library recovery key."
          )
          Text(code).font(.system(.callout, design: .monospaced)).privacySensitive().textSelection(.disabled).fixedSize(
            horizontal: false, vertical: true)
          Button("Copy Sync Key") {
            #if os(macOS)
            do { try host.copySyncKey(setupCode: code) }
            catch { self.error = error.localizedDescription; return }
            #else
            host.copyPrivateKey(code)
            #endif
            error = "Copied on this device for up to 60 seconds. Clipboard managers may retain copies."
          }
          Toggle("I saved the sync key separately", isOn: $saved)
        } else {
          SecureField("PTS1 sync key", text: $code).textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
          Text("Use the key you saved when creating the folder.").font(.caption)
        }
        VStack(alignment: .leading) {
          Button(creating ? "Choose Empty Folder and Sync" : "Choose Existing Folder and Sync") {
            choosing = true
          }
          .disabled(creating ? !saved : (try? DriveKey(code: code)) == nil)
          .disabled(drive.running)
          Button("Cancel") {
            if drive.running { drive.cancel() }
            reset()
          }
        }
      } else {
        HStack {
          Button("Set Up Sync") {
            code = DriveKey().code
            creating = true
            pairing = true
          }
          Button("Join Existing Sync") {
            pairing = true
            creating = false
          }
        }
      }
      if drive.running { Text("Checking encrypted files…").font(.callout) }
      if !drive.status.isEmpty { Text(drive.status).font(.callout).textSelection(.enabled) }
      if !error.isEmpty { Text(error).font(.callout) }
    }
    .buttonStyle(.bordered)
    .frame(maxWidth: .infinity, alignment: .leading)
    .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
      do {
        let folder = try result.get()
        error = ""
        host.drive.connect(to: folder, code: code, create: creating, host: host)
      } catch { self.error = error.localizedDescription }
    }
    .onChange(of: drive.connected) { _, _ in reset() }
  }

  private func reset() {
    pairing = false
    code = ""
    saved = false
    error = ""
  }
}

extension View {
  func driveChecks(_ host: any DriveHost) -> some View {
    task(id: host.drive.enabled) {
      guard host.drive.enabled else { return }
      while !Task.isCancelled {
        host.drive.sync(host)
        do { try await Task.sleep(for: .seconds(20)) } catch { return }
      }
    }
  }
}
