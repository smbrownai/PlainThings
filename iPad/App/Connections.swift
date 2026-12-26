import PlainThingsCore
import SafariServices
import SwiftUI

private struct Browser: UIViewControllerRepresentable {
  let url: URL
  func makeUIViewController(context: Context) -> SFSafariViewController {
    SFSafariViewController(url: url)
  }
  func updateUIViewController(_ view: SFSafariViewController, context: Context) {}
}

enum Credential: String, CaseIterable {
  case openAI = "OpenAI API key"
  case claude = "Claude API key"
  case gemini = "Gemini API key"
  case grok = "Grok API key"
  case repo = "GitHub repository token"
  case gist = "GitHub Gist token"

  var provider: Provider? {
    switch self {
    case .openAI: .openAI
    case .claude: .claude
    case .gemini: .gemini
    case .grok: .grok
    case .repo, .gist: nil
    }
  }
  static func forProvider(_ provider: Provider) throws -> Self {
    guard let credential = allCases.first(where: { $0.provider == provider }) else {
      throw PlainError("Apple On-Device does not use an API credential.")
    }
    return credential
  }

  func value() throws -> String {
    let secret = try Keychain.read(account: rawValue)
    guard !secret.isEmpty else { throw PlainError("Save your \(rawValue) in Connections first.") }
    return secret
  }
}

struct ConnectionsView: View {
  let library: Library
  @State private var session = ChatGPTSession.shared
  @State private var status = AppleAIClient.status()
  @AppStorage("claudeWorkspace") private var workspace = ""
  @AppStorage("openAIModel") private var openAI = Provider.openAI.defaultModel
  @AppStorage("geminiModel") private var gemini = Provider.gemini.defaultModel
  @AppStorage("grokModel") private var grok = Provider.grok.defaultModel
  @AppStorage("claudeModel") private var claude = Provider.claude.defaultModel
  var body: some View {
    Form {
      Section {
        ChatGPTConnectionView(session: session).buttonStyle(.borderless)
        if session.showWelcome {
          Text("Plan requests use your selected ChatGPT account and count toward its usage limits.")
          Button("Confirm Plan Use") { session.acknowledgeWelcome() }
        }
      }
      Section("OpenAI") {
        CredentialField(kind: .openAI, workspace: "")
        TextField("API model ID", text: $openAI)
      }
      Section("Claude") {
        CredentialField(kind: .claude, workspace: workspace)
        TextField("Model ID", text: $claude)
        TextField("Workspace ID (optional)", text: $workspace)
      }
      Section("Gemini") {
        CredentialField(kind: .gemini, workspace: "")
        TextField("Model ID", text: $gemini)
      }
      Section("Grok") {
        CredentialField(kind: .grok, workspace: "")
        TextField("Model ID", text: $grok)
      }
      Section("Apple Intelligence") {
        Text(status.detail.replacingOccurrences(of: "Mac", with: "iPad"))
        Button("Check Availability") { status = AppleAIClient.status() }
      }
      Section("GitHub") {
        CredentialField(kind: .repo, workspace: "")
        CredentialField(kind: .gist, workspace: "")
      }
    }
    .textInputAutocapitalization(.never).autocorrectionDisabled()
    .sheet(
      isPresented: Binding(
        get: { session.browserURL != nil },
        set: { if !$0 && session.browserURL != nil { session.cancelSignIn() } })
    ) {
      if let url = session.browserURL { Browser(url: url).ignoresSafeArea() }
    }
    .onDisappear { if session.signingIn && session.browserURL == nil { session.cancelSignIn() } }
  }
}

private struct CredentialField: View {
  let kind: Credential
  let workspace: String
  @State private var input = ""
  @State private var status = ""
  @State private var testing = false
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      SecureField(kind.rawValue, text: $input)
      HStack(spacing: 22) {
        Button("Save") {
          do {
            try Keychain.write(
              input.trimmingCharacters(in: .whitespacesAndNewlines), account: kind.rawValue)
            input = ""
            status = "Saved in Keychain"
          } catch { status = error.localizedDescription }
        }.disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button("Test Saved") {
          testing = true
          Task {
            defer { testing = false }
            do {
              let key = try kind.value()
              if let provider = kind.provider {
                try await provider.testAPIKey(key, workspace: workspace)
                status = "Model listing works. Access depends on the selected model."
              } else {
                status = try await GitHubClient(token: key).test()
              }
            } catch { status = error.localizedDescription }
          }
        }
        Button("Remove", role: .destructive) {
          do {
            try Keychain.remove(account: kind.rawValue)
            status = "Removed"
            input = ""
          } catch { status = error.localizedDescription }
        }
      }.buttonStyle(.borderless).disabled(testing)
      Text(testing ? "Checking…" : status).font(.footnote).foregroundStyle(.secondary)
    }.task {
      do {
        status = try Keychain.contains(kind) ? "Saved in Keychain" : "No saved credential available"
      } catch { status = error.localizedDescription }
    }
  }
}
