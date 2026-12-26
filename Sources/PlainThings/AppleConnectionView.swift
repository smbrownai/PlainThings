import SwiftUI
import PlainThingsCore

struct AppleConnectionView: View {
    @State private var status = AppleModelStatus.unchecked
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Apple — On Device", systemImage: "desktopcomputer").font(.headline)
            Text("Chat and text transformations run locally on this Mac, with no API key, per-request API fee or automatic cloud fallback.").foregroundStyle(.secondary)
            Text(status.detail).font(.callout)
            if status.available { Text("\(status.modelName) · \(status.contextTokens.formatted()) token context").font(.caption).foregroundStyle(.secondary) }
            Text("Apple Intelligence must be enabled and its model ready. macOS may first download the model assets. Large inputs are rejected rather than silently trimmed.").font(.caption).foregroundStyle(.secondary)
            Button("Recheck availability") { status = AppleAIClient.status() }
        }.task { status = AppleAIClient.status() }
    }
}
