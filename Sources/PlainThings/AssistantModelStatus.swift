import PlainThingsCore
import SwiftUI

/// Only used for API-key connections. Never read a secret to render the header.
struct AssistantModelStatus: View {
    let provider: Provider
    let model: String
    var statusOnly = false
    var openSettings: (() -> Void)? = nil
    var containsKey: @Sendable (Credential) throws -> Bool = { try Keychain.contains($0) }
    #if os(macOS)
    @State private var activation = 0
    #else
    @Environment(\.scenePhase) private var phase
    #endif
    @State private var status: KeyStatus?

    enum KeyStatus {
        case missing, saved, unavailable

        func label(model: String) -> String {
            switch self {
            case .missing: "No API key · Settings → Connections"
            case .unavailable: "Couldn’t check Keychain"
            case .saved:
                model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "Choose a model in Settings → Connections" : model
            }
        }
    }

    var body: some View {
        Group {
            if case .saved = status, statusOnly {
                EmptyView()
            } else {
                HStack {
                    Text(status?.label(model: model) ?? "Checking Keychain…")
                        .textSelection(.enabled)
                    if status != nil, let openSettings {
                        Button("Open Settings", action: openSettings).buttonStyle(.borderless)
                    }
                }
            }
        }
            #if os(macOS)
            // AppKit hosts this panel outside a SwiftUI scene.
            .task(id: activation) { await refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                activation += 1
            }
            #else
            .task(id: phase) {
                if phase == .active { await refresh() }
            }
            #endif
    }

    private func refresh() async {
        let selected = provider
        let check = containsKey
        let result = await Task.detached(priority: .userInitiated) { () -> KeyStatus in
            do {
                let credential = try Credential.forProvider(selected)
                return try check(credential) ? .saved : .missing
            } catch {
                return .unavailable
            }
        }.value
        if !Task.isCancelled { status = result }
    }
}

extension View {
    func promptSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        return background(Color.white.opacity(0.16), in: shape)
            .overlay(shape.stroke(Color.primary.opacity(0.2), lineWidth: 1).allowsHitTesting(false))
    }
}
