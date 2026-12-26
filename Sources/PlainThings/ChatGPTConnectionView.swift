import SwiftUI
import PlainThingsCore

struct ChatGPTConnectionView: View {
    @Bindable var session: ChatGPTSession
    @AppStorage("openAIAuthentication") private var authentication = OpenAIAuthentication.apiKey.rawValue
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("ChatGPT").font(.headline)
            HStack(spacing: 24) {
                Text("Pay for ChatGPT requests with").fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Picker("Pay for ChatGPT requests with", selection: $authentication) {
                    Text("OpenAI API key").tag(OpenAIAuthentication.apiKey.rawValue)
                    Text("ChatGPT plan").tag(OpenAIAuthentication.chatGPTPlan.rawValue)
                }.pickerStyle(.menu).labelsHidden().frame(width: 190, alignment: .trailing).disabled(session.busy)
            }
            Text("Choose a billing method explicitly. Requests never fall back to the other method automatically.").font(.callout).foregroundStyle(.secondary)
            if !session.vault.registrations.isEmpty {
                HStack(spacing: 24) {
                    Text("ChatGPT account").fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    Picker("ChatGPT account", selection: Binding(get: { session.vault.selectedID ?? "" }, set: { session.select($0) })) {
                        ForEach(session.vault.registrations) { account in Text(account.label).tag(account.id) }
                    }.labelsHidden().frame(width: 240, alignment: .trailing).disabled(session.busy)
                }
            }
            if let selected = session.selected {
                Text(selected.accessToken.isEmpty ? "Signed out · registration retained" : selected.canUsePlan ? "ChatGPT plan access enabled" : "Signed in · plan access not granted")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Continue with ChatGPT") { session.signIn() }.disabled(session.busy)
                if !session.vault.registrations.isEmpty { Button("Add Account") { session.signIn(newAccount: true) }.disabled(session.busy) }
                if session.signingIn { Button("Cancel Sign-in") { session.cancelSignIn() } }
            }
            if session.selected?.accessToken.isEmpty == false {
                HStack {
                    if session.selected?.canUsePlan == false { Button("Enable Plan Access") { session.signIn(requestConsent: true) }.disabled(session.busy) }
                    Button("Refresh Models / Test Connection") { Task { await session.refreshModels() } }.disabled(session.busy)
                    Button("Sign Out") { Task { await session.signOut() } }.disabled(session.busy)
                }
            }
            if !session.models.isEmpty {
                HStack(spacing: 24) {
                    Text("ChatGPT plan model").fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    Picker("ChatGPT plan model", selection: Binding(get: { session.model }, set: { session.chooseModel($0) })) {
                        ForEach(session.models) { item in Text(item.displayName).tag(item.slug) }
                    }.labelsHidden().frame(width: 240, alignment: .trailing).disabled(session.busy)
                }
            } else if !session.model.isEmpty { Text("Saved plan model: \(session.model)").font(.caption).foregroundStyle(.secondary) }
            Text("Existing ChatGPT history stays with each buffer. Selecting another account sends nothing; its history is included only on your next explicit request.").font(.caption).foregroundStyle(.secondary)
            if !session.status.isEmpty { Text(session.status).font(.callout).textSelection(.enabled).accessibilityLabel("ChatGPT connection status") }
            Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
            Link("About local-app sign-in", destination: URL(string: "https://developers.openai.com/siwc/token-sharing-open-source")!).font(.caption)
        }.task { session.load() }
    }
}
