import SwiftUI
import PlainThingsCore

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General", appearance = "Appearance", editor = "Editor", connections = "Connections", storage = "Storage"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "sun.max"
        case .editor: "text.cursor"
        case .connections: "key"
        case .storage: "internaldrive"
        }
    }
    var subtitle: String {
        switch self {
        case .general: "Make Plain Things fit the way you work."
        case .appearance: "Choose how your workspace looks."
        case .editor: "Adjust typing, text and cursor behavior."
        case .connections: "Manage your AI and GitHub connections."
        case .storage: "Manage your local library and optional encrypted sync."
        }
    }
    @MainActor var terms: String {
        switch self {
        case .general: "Show in Dock Show in Menu Bar Always on Top Global shortcut Quick access"
        case .appearance: "Color Theme System Light Dark Novel Man Page Homebrew Pro Ocean Red Sands Grass Sidebar buffer order sort date created modified name size ascending descending Text width Full Medium Narrow 100% 75% 50% Show buffer sidebar Show quick-access bar"
        case .editor: "\(EditorFontChoice.choices.map(\.title).joined(separator: " ")) Monospaced Font family size Check spelling as you type Wrap long lines Show line numbers Auto-close Brackets Quotation Marks Cursor Shape Line Block Underline horizontal underscore Blink Rate Off Slow Normal Fast"
        case .connections: "Apple On Device local offline ChatGPT OpenAI Claude Gemini Google Grok xAI GitHub repository Gist API keys tokens models workspace subscription login sign in account OAuth registration"
        case .storage: "Local Library Finder iCloud Drive autosave history versions checkpoints retention archive Git buffers sync export encryption encrypt authentication Touch ID password recovery lock sleep wake session users"
        }
    }
    @MainActor func matches(_ query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        return words.allSatisfy { (rawValue + " " + terms).localizedCaseInsensitiveContains(String($0)) }
    }
}

struct SettingsView: View {
    @Binding var page: SettingsPage
    var onBack: () -> Void
    var chatGPT: ChatGPTSession = .shared
    var model: AppModel? = nil
    @State private var search = ""
    @AppStorage("showLineNumbers") private var showLineNumbers = false
    @AppStorage(SidebarOrder.preferenceKey) private var sidebarOrder = SidebarOrder.createdAscending
    @AppStorage(EditorWidth.preferenceKey) private var editorWidth = EditorWidth.full
    @AppStorage("showSidebar") private var sidebar = true
    @AppStorage("showTabs") private var tabs = true
    @AppStorage("wordWrap") private var wrap = true
    @AppStorage("fontSize") private var font = 14.0
    @AppStorage("editorFont") private var fontChoice = EditorFontChoice.jetBrainsMono.rawValue
    @AppStorage("appearance") private var appearance = "System"
    @AppStorage("globalShortcut") private var shortcut = "Control-Option-Space"
    @AppStorage("showInDock") private var showInDock = true
    @AppStorage("showInMenuBar") private var showInMenuBar = true
    @AppStorage("topShortcut") private var topShortcut = WorkspaceShortcut.topDefault
    @AppStorage("alwaysOnTop") private var alwaysOnTop = false
    @AppStorage("checkSpelling") private var checkSpelling = false
    @AppStorage("autoCloseBrackets") private var autoCloseBrackets = true
    @AppStorage("autoCloseQuotes") private var autoCloseQuotes = true
    @AppStorage("cursorShape") private var cursorShape = CursorShape.line.rawValue
    @AppStorage("cursorBlinkRate") private var cursorBlinkRate = CursorBlinkRate.normal.rawValue
    private var pages: [SettingsPage] { SettingsPage.allCases.filter { $0.matches(search) } }
    var body: some View {
        HStack(spacing: 0) {
            navigation.frame(width: 220)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    if pages.isEmpty {
                        ContentUnavailableView.search(text: search)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(page.rawValue).font(.system(size: 30, weight: .semibold))
                            Text(page.subtitle).font(.body).foregroundStyle(.secondary)
                        }.padding(.bottom, 12)
                        switch page {
                        case .general: general
                        case .appearance: appearanceOptions
                        case .editor: editor
                        case .connections: connections
                        case .storage: storage
                        }
                    }
                }.frame(maxWidth: 860, alignment: .leading).padding(32).frame(maxWidth: .infinity, alignment: .leading)
            }.background(Color(nsColor: WorkspacePalette.editor))
        }.background(Color(nsColor: WorkspacePalette.sidebar))
            .onChange(of: search) { _, _ in if !pages.contains(page), let first = pages.first { page = first } }
            .accessibilityLabel("Settings")
    }
    private var navigation: some View {
        VStack(alignment: .leading, spacing: 24) {
            Button(action: onBack) { Label("Back to app", systemImage: "arrow.left").font(.body) }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction).padding(.vertical, 12)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search settings", text: $search).textFieldStyle(.plain).accessibilityLabel("Search settings")
                if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).accessibilityLabel("Clear settings search") }
            }.padding(10).background(RoundedRectangle(cornerRadius: 18).stroke(Color.secondary.opacity(0.25)))
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    Text("APP").font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 8)
                    ForEach(pages) { item in
                        Button { page = item } label: {
                            Label(item.rawValue, systemImage: item.icon).font(.body).frame(maxWidth: .infinity, alignment: .leading).padding(11)
                                .background(page == item ? Color.primary.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain).accessibilityAddTraits(page == item ? .isSelected : [])
                    }
                }
            }
            Spacer(minLength: 0)
            Text(AppIdentity.displayName).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
        }.padding(16)
    }
    private var general: some View {
        VStack(spacing: 0) {
            SettingsRow("Show in Dock") { Toggle("Show in Dock", isOn: $showInDock).labelsHidden() }
            SettingsRow("Show in Menu Bar") { Toggle("Show in Menu Bar", isOn: $showInMenuBar).labelsHidden() }
            SettingsRow("Always on Top", detail: "Keep the main window above other apps.") { Toggle("Always on Top", isOn: $alwaysOnTop).labelsHidden() }
            SettingsRow("Always on Top shortcut", detail: "Toggle while Plain Things is active.") {
                ShortcutControl(title: "Always on Top", value: $topShortcut, other: shortcut, presets: [WorkspaceShortcut.topDefault])
            }
            SettingsRow("Global shortcut", detail: globalShortcutDetail) {
                ShortcutControl(title: "Global", value: $shortcut, other: topShortcut, presets: WorkspaceShortcut.globalPresets)
            }
            if !showInDock && !showInMenuBar {
                Text("Reopen Plain Things from Finder or use your global shortcut to show the window.").font(.callout).foregroundStyle(.secondary).padding(.top, 16)
            }
        }.toggleStyle(.switch)
    }
    private var globalShortcutDetail: String {
        if shortcut == "Disabled" { return "Show or hide your workspace from any app." }
        return model?.globalShortcutActive == true ? "Active · Show or hide your workspace from any app." : "Unavailable · Choose another shortcut."
    }
    private var appearanceOptions: some View {
        VStack(spacing: 0) {
            SettingsRow("Color Theme") {
                Picker("Color Theme", selection: $appearance) { ForEach(ColorTheme.allCases) { Text($0.rawValue).tag($0.rawValue) } }.labelsHidden().frame(width: ColorTheme.saved(appearance).isImported ? 200 : 140, alignment: .trailing)
            }
            SettingsRow("Text width") {
                Picker("Text width", selection: $editorWidth) {
                    ForEach(EditorWidth.allCases, id: \.self) { Text($0.label) }
                }.labelsHidden().frame(width: 140, alignment: .trailing)
            }
            SettingsRow("Sidebar order", detail: "Pinned buffers keep their manual order.") {
                Picker("Sidebar order", selection: $sidebarOrder) {
                    ForEach(SidebarOrder.allCases, id: \.self) { Text($0.label) }
                }.labelsHidden().frame(width: 225, alignment: .trailing)
            }
            SettingsRow("Show buffer sidebar") { Toggle("Show buffer sidebar", isOn: $sidebar).labelsHidden() }
            SettingsRow("Show quick-access bar") { Toggle("Show quick-access bar", isOn: $tabs).labelsHidden() }
        }.toggleStyle(.switch)
    }
    private var editor: some View {
        VStack(spacing: 0) {
            SettingsRow("Font", detail: "JetBrains Mono and Source Code Pro are included. Other monospaced fonts come from this Mac.") {
                Picker("Buffer font", selection: Binding(get: { EditorFontChoice.saved(fontChoice) }, set: { fontChoice = $0.rawValue })) {
                    ForEach(EditorFontChoice.choices) { choice in
                        Text(choice.title).tag(choice)
                    }
                }.labelsHidden().frame(width: 190, alignment: .trailing).accessibilityLabel("Buffer font")
                .onAppear { EditorFont.refresh() }
            }
            if EditorFontChoice.matching(fontChoice) == nil {
                Text("The saved font is unavailable. Buffers use JetBrains Mono until it is available.")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
            }
            Text("Aa Bb 0123  {} [] ()")
                .font(Font(EditorFont.font(size: font, choice: .saved(fontChoice))))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14)
                .accessibilityLabel("Buffer font preview")
            SettingsRow("Font size", detail: "\(Int(font)) points") { Slider(value: $font, in: 11...24, step: 1).frame(width: 150).accessibilityLabel("Font size") }
            SettingsRow("Show line numbers") { Toggle("Show line numbers", isOn: $showLineNumbers).labelsHidden() }
            SettingsRow("Wrap long lines") { Toggle("Wrap long lines", isOn: $wrap).labelsHidden() }
            SettingsRow("Check spelling as you type") { Toggle("Check spelling as you type", isOn: $checkSpelling).labelsHidden() }
            SettingsRow("Auto-close Brackets", detail: "Pair parentheses, brackets and braces as you type.") { Toggle("Auto-close Brackets", isOn: $autoCloseBrackets).labelsHidden() }
            SettingsRow("Auto-close Quotation Marks") { Toggle("Auto-close Quotation Marks", isOn: $autoCloseQuotes).labelsHidden() }
            SettingsRow("Cursor Shape") { Picker("Cursor Shape", selection: $cursorShape) { ForEach(CursorShape.allCases) { Text($0.rawValue).tag($0.rawValue) } }.labelsHidden().frame(width: 130, alignment: .trailing) }
            SettingsRow("Cursor Blink Rate") {
                Picker("Cursor Blink Rate", selection: $cursorBlinkRate) { ForEach(CursorBlinkRate.allCases) { Text($0 == .off ? "Off (steady)" : $0.rawValue).tag($0.rawValue) } }.labelsHidden().frame(width: 130, alignment: .trailing)
            }
        }.toggleStyle(.switch)
    }
    private var connections: some View {
        VStack(alignment: .leading, spacing: 24) {
            AppleConnectionView()
            Divider()
            Text("Bring your own API keys. API usage is billed separately from consumer chat subscriptions. Credentials are stored in macOS Keychain.").foregroundStyle(.secondary)
            ForEach(Credential.allCases) { credential in
                CredentialView(credential: credential, model: model)
                Divider()
            }
            Text("Account sign-in").font(.headline)
            ChatGPTConnectionView(session: chatGPT)
        }
    }
    private var storage: some View {
        VStack(spacing: 0) {
            if let model { LibraryStorageControls(model: model).padding(.bottom, 28) }
            if let model { DriveSettings(host:model).padding(.bottom,20); Divider() }
            SettingsRow("Local library", detail: "Buffers and AI history autosave locally. GitHub transfers happen only when you request them.") {
                Button("Show in Finder") {
                    let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PlainThings")
                    NSWorkspace.shared.open(root)
                }
            }
            if let model {
                LibraryStorageView(root: model.store.root, libraryBusy: model.securityBusy || model.versionBusy)
                    .padding(.vertical, 16)
            }
        }
    }
}

struct SettingsRow<Content: View>: View {
    let title: String
    let detail: String?
    let content: Content
    init(_ title: String, detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.detail = detail; self.content = content()
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.body)
                    if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                content
            }.padding(.vertical, 20)
            Divider()
        }
    }
}
private struct CredentialView: View {
    var credential: Credential
    var model: AppModel?
    @State private var connectionTest: Task<Void, Never>?
    private func invalidateRequests() {
        connectionTest?.cancel()
        switch credential {
        case .githubGist, .githubRepository: model?.cancelTransfers()
        case .claude, .openAI, .gemini, .grok: model?.stopAI()
        }
    }
    @State private var key = ""
    @State private var connected = false
    @State private var status = ""
    @State private var busy = false
    @AppStorage("claudeWorkspace") private var claudeWorkspace = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack { Text(credential.title).font(.headline); Spacer(); Text(connected ? "Saved in Keychain" : "Not connected").font(.caption).foregroundStyle(.secondary) }
            SecureField(connected ? "New credential to replace saved value" : "Paste credential", text: $key)
            if let provider = credential.provider { ProviderModelField(provider: provider) }
            if credential == .claude {
                TextField("Workspace ID (if required by your key)", text: $claudeWorkspace)
            }
            if credential == .githubRepository { Text("Use a fine-grained PAT with Contents read/write access to the repositories you choose.").font(.caption).foregroundStyle(.secondary) }
            if credential == .githubGist { Text("Use a token with Gist read/write access (for classic PATs, the gist scope). Tokens may be saved separately for repositories and Gists.").font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("Save") {
                    do {
                        invalidateRequests()
                        let cleaned = try Keychain.write(key, for: credential)
                        key = ""
                        connected = true
                        status = cleaned ? "Saved. Test access before sending text."
                            : "New credential saved and verified. The older Keychain entry could not be removed. Cleanup will retry on the next read."
                    }
                    catch { status = error.localizedDescription }
                }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(busy ? "Testing…" : "Test Connection") { connectionTest = Task { await test() } }.disabled(!connected || busy)
                Button("Disconnect") { do { invalidateRequests(); try Keychain.remove(credential); connected = false; key = ""; status = "Disconnected." } catch { status = error.localizedDescription } }.disabled(!connected)
            }
            if !status.isEmpty { Text(status).font(.caption).textSelection(.enabled) }
        }.textFieldStyle(.roundedBorder).onDisappear { connectionTest?.cancel() }.task { do { connected = try Keychain.contains(credential) } catch { status = error.localizedDescription } }
    }
    private func test() async {
        busy = true; defer { busy = false }
        do {
            try Task.checkCancellation()
            let key = try Keychain.read(credential)
            if credential == .githubRepository || credential == .githubGist {
                let client = GitHubClient(token: key)
                if credential == .githubGist { _ = try await client.listGists(); status = "Gist listing works. Write permission is checked on each transfer." }
                else { let login = try await client.test(); status = "Authenticated as \(login). Repository permissions are checked on each transfer." }
            } else if let provider = credential.provider {
                try await provider.testAPIKey(key, workspace: claudeWorkspace)
                status = "Model listing works. A model must also be enabled for your account. No buffer text was sent."
            }
        } catch { if !Task.isCancelled { status = error.localizedDescription } }
    }
}

private struct ProviderModelField: View {
    @AppStorage private var model: String
    init(provider: Provider) {
        _model = AppStorage(wrappedValue: provider.defaultModel, "model.\(provider.rawValue)")
    }
    var body: some View { TextField("Model ID", text: $model) }
}
