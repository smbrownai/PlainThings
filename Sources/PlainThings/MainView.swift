import SwiftUI
import PlainThingsCore

struct MainView: View {
    @AppStorage("openAIAuthentication") private var openAIAuthentication = OpenAIAuthentication.apiKey.rawValue
    @Bindable var model: AppModel
    @AppStorage(SidebarOrder.preferenceKey) private var sidebarOrder = SidebarOrder.createdAscending
    @AppStorage("alwaysOnTop") private var alwaysOnTop = false
    @AppStorage("showSidebar") private var sidebar = true
    @AppStorage("showTabs") private var tabs = true
    @AppStorage("fontSize") private var fontSize = 14.0
    @AppStorage("wordWrap") private var wrap = true
    @AppStorage("appearance") private var appearance = "System"
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var search = ""
    @AppStorage("groupBuffersByHashtag") private var grouped = false
    @State private var matches = Set<UUID>()
    private struct FilterKey: Equatable { let query: String; let revision: Int }
    @State private var fileDropTargeted=false
    @State private var fileDropToken:UUID?
    private var colors: WorkspaceColors { WorkspaceColors(theme: .saved(appearance), highContrast: contrast == .increased) }

    var body: some View {
        VStack(spacing: 0) {
            if model.isLocked || model.isShielded || !model.loaded {
                LockedLibraryView(model: model)
            } else if model.showSettings {
                SettingsView(page: $model.settingsPage, onBack: model.closeSettings, chatGPT: model.chatGPT, model: model)
            } else if model.showVersionCatalog {
                VersionCatalogView(model: model)
            } else if let id = model.versionTarget {
                VersionHistoryView(model: model, bufferID: id)
            } else { workspace }
        }
        .disabled(model.applyingDrive)
        .driveChecks(model)
        .frame(minWidth: 700, minHeight: 450)
        .preferredColorScheme(ColorTheme.saved(appearance).scheme)
        .toolbarBackground(Color(nsColor: WorkspacePalette.toolbar), for: .windowToolbar)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .toolbar {
            if !model.showVersionCatalog && model.versionTarget == nil && model.loaded && !model.isLocked && !model.isShielded {
                workspaceToolbar
            }
        }
        .onChange(of: openAIAuthentication) { _, _ in if model.requestProvider == .openAI { model.stopAI() } }
        .onChange(of: model.chatGPT.epoch) { _, _ in if model.requestProvider == .openAI { model.stopAI() } }
        .onChange(of: model.chatGPT.vault.selectedID) { _, _ in if model.requestProvider == .openAI { model.stopAI() } }
        .onChange(of: model.chatGPT.selected?.accessToken.isEmpty) { _, empty in if empty != false && model.requestProvider == .openAI { model.stopAI() } }
        .alert("You’re using your ChatGPT plan", isPresented: Binding(get: { model.chatGPT.showWelcome }, set: { if !$0 { model.chatGPT.acknowledgeWelcome() } })) {
            Button("Got it") { model.chatGPT.acknowledgeWelcome() }
        } message: { Text("Eligible requests use your ChatGPT plan or credits. You can manage usage and access in ChatGPT settings.") }

        .onChange(of: model.isShielded) { _, value in if value { search = "" } }
        .sheet(isPresented: Binding(get: { model.encryptionSetup != nil && !model.isShielded }, set: { if !$0 { model.cancelEncryptionSetup() } })) { EncryptionRecoverySetupView(model: model) }
        .sheet(item: $model.renameTarget) { note in RenameView(model: model, buffer: note) }
        .sheet(isPresented: $model.showSwitcher) { BufferSwitcher(model: model) }
        .sheet(isPresented: $model.showGitHub) { GitHubView(model: model) }
        .sheet(isPresented: $model.showTrash) { RecentlyDeletedView(model: model) }
        .alert("Move buffer to Recently Deleted?", isPresented: Binding(get: { model.deleteTarget != nil }, set: { if !$0 { model.deleteTarget = nil } })) {
            Button("Delete", role: .destructive) { if let note = model.deleteTarget { Task { await model.delete(note) } }; model.deleteTarget = nil }
            Button("Cancel", role: .cancel) { model.deleteTarget = nil }
        } message: { Text("You can restore it later. Its GitHub file or Gist will remain unchanged.") }
        .alert(AppIdentity.displayName, isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }
    private var workspace: some View {
        VStack(spacing: 0) {
            if tabs { tabStrip; WorkspaceDivider() }
            HStack(spacing: 0) {
                if sidebar { bufferList.frame(width: 215); WorkspaceDivider(vertical: true) }
                VStack(spacing: 0) {
                    if let buffer = model.current {
                        HStack {
                            Menu {
                                BufferContextActions(model: model, buffer: buffer)
                            } label: { Text(buffer.title).font(.headline).lineLimit(1) }
                            .menuStyle(.borderlessButton).frame(maxWidth: 260, alignment: .leading)
                            .accessibilityLabel("Actions for \(buffer.title)")
                            .contextMenu { BufferContextActions(model: model, buffer: buffer) }
                            if !model.isPinned(buffer.id) {
                                Text("Not pinned").font(.caption).foregroundStyle(colors.secondary)
                                    .help("Use the buffer menu to pin it to Quick Access.")
                            }
                            BufferTagControls(note: buffer, notes: model.buffers) { tags in
                                model.mutate(buffer.id) { $0.setHashtags(tags) }
                            } filter: { tag in
                                search = "#" + tag + " "
                                sidebar = true
                            }.id(buffer.id)
                            Spacer()
                            Picker("Language", selection: Binding(get: { model.current?.language ?? .plainText }, set: { language in model.mutate(buffer.id) { $0.language = language } })) {
                                ForEach(Language.allCases) { Text($0.rawValue).tag($0) }
                            }.labelsHidden().frame(width: 125).accessibilityLabel("Buffer language")
                            if buffer.language == .json { Button("Format JSON") { model.formatJSON() }.controlSize(.small) }
                        }.padding(.horizontal, 20).padding(.vertical, 10)
                        WorkspaceDivider()
                        HStack(spacing: 0) {
                            GeometryReader { pane in
                                NativeEditor(model: model, buffer: buffer, fontSize: fontSize, wrap: wrap)
                                    .frame(width: pane.size.width, height: pane.size.height)
                            }.frame(minWidth: 250, maxWidth: .infinity, maxHeight: .infinity)
                            if model.showPreview && buffer.language.previewTitle != nil {
                                WorkspaceDivider(vertical: true)
                                Group {
                                    if let delimiter = buffer.language.delimiter {
                                        TablePreview(note: buffer, delimiter: delimiter).id(buffer.id)
                                    } else if buffer.language == .jsonLines {
                                        JSONLinesValidation(note: buffer).id(buffer.id)
                                    } else if buffer.language == .html {
                                        HTMLPreview(text: buffer.text).id(buffer.id)
                                    } else {
                                        MarkdownPreview(text: buffer.text)
                                    }
                                }.frame(minWidth: 220, maxWidth: .infinity)
                            }
                        }
                    } else {
                        ContentUnavailableView {
                            Label {
                                Text("Your scratchpad")
                            } icon: {
                                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                            }
                        } description: { Text("Choose a buffer or start a new one.") } actions: {
                            Button("New Buffer") { model.create() }
                            Button("Switch Buffer") { model.showSwitcher = true }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                if model.showAI { WorkspaceDivider(vertical: true); AIPanel(model: model).frame(width: 345) }
            }
            WorkspaceDivider()
            HStack(spacing: 12) {
                Button { model.openSettings() } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.plain).help("Settings (⌘,)").accessibilityLabel("Settings")
                if alwaysOnTop {
                    Image(systemName: "pin.fill").help("Always on Top is on").accessibilityLabel("Always on Top is on")
                }
                Divider().frame(height: 14)
                if model.fileImportBusy {ProgressView().controlSize(.small);Text("Importing documents…").font(.caption).foregroundStyle(colors.secondary)}
                if let note = model.current { status(note) }
                else { Text("\(model.buffers.count) buffers stored locally").font(.caption).foregroundStyle(colors.secondary); Spacer() }
            }.foregroundStyle(colors.statusPrimary).padding(.horizontal, 18).padding(.vertical, 8).background(Color(nsColor: colors.status))
        }.foregroundStyle(colors.primary).background(Color(nsColor: colors.editor))
            .onDrop(of:[.fileURL],delegate:WorkspaceFileDrop(model:model,targeted:$fileDropTargeted,token:$fileDropToken))
            .overlay(alignment:.top){if fileDropTargeted && model.canEdit {Label("Import files as new buffers",systemImage:"doc.badge.plus").font(.callout).padding(10).background(.regularMaterial,in:RoundedRectangle(cornerRadius:8)).padding(12).allowsHitTesting(false)}}
            .onChange(of:model.isShielded){_,value in if value{fileDropTargeted=false;fileDropToken=nil}}
    }
    @ToolbarContentBuilder private var workspaceToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Group {
                Button { sidebar.toggle() } label: { WorkspaceToolbarSymbol(name: "sidebar.left", active: sidebar) }
                    .buttonStyle(.plain).help("Toggle sidebar").accessibilityLabel("Toggle sidebar").accessibilityValue(sidebar ? "Shown" : "Hidden")
                Button { tabs.toggle() } label: { WorkspaceToolbarSymbol(name: "rectangle.topthird.inset.filled", active: tabs) }
                    .buttonStyle(.plain).help("Toggle quick-access bar").accessibilityLabel("Toggle quick-access bar").accessibilityValue(tabs ? "Shown" : "Hidden")
            }.disabled(model.showSettings || !model.canEdit)
        }.sharedBackgroundVisibility(.hidden)
        ToolbarItemGroup(placement: .primaryAction) {
            Group {
                Button { model.create() } label: { WorkspaceToolbarSymbol(name: "plus") }.buttonStyle(.plain).help("New buffer").accessibilityLabel("New buffer")
                Button {
                    guard let id = model.selectedID, let text = model.editorSessions.scrollViews[id]?.documentView as? PlainTextView else { return }
                    text.newBlock()
                } label: { WorkspaceToolbarSymbol(name: "rectangle.split.1x2") }
                    .buttonStyle(.plain).help("New block (⌘ Return)").accessibilityLabel("New block")
                Button { model.showSwitcher = true } label: { WorkspaceToolbarSymbol(name: "magnifyingglass") }.buttonStyle(.plain).help("Switch buffer (⌘P)").accessibilityLabel("Switch buffer")
                Button { model.showPreview.toggle() } label: { WorkspaceToolbarSymbol(name: "doc.text.magnifyingglass", active: model.showPreview && model.current?.language.previewTitle != nil) }
                    .buttonStyle(.plain).help(model.current?.language.previewTitle ?? "Toggle preview").accessibilityLabel(model.current?.language.previewTitle ?? "Toggle preview").disabled(model.current?.language.previewTitle == nil)
                Button { model.showGitHub = true } label: { WorkspaceToolbarSymbol(name: "arrow.up.arrow.down") }.buttonStyle(.plain).help("GitHub transfers").accessibilityLabel("GitHub transfers")
                Button { model.showAI.toggle() } label: { WorkspaceToolbarSymbol(name: "bubble.left.and.text.bubble.right", active: model.showAI) }
                    .buttonStyle(.plain).help("AI assistance").accessibilityLabel("AI assistance").accessibilityValue(model.showAI ? "Shown" : "Hidden")
                Menu {
                    Button("Open / Import…") { model.importFile() }
                    Button("Export Buffer…") { model.exportFile() }.disabled(model.current == nil)
                    Divider()
                    if let buffer = model.current { BufferContextActions(model: model, buffer: buffer) }
                    Button("Recently Deleted…") { model.showTrash = true }
                    Divider()
                    Button("Settings…") { model.openSettings() }
                } label: { WorkspaceToolbarSymbol(name: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).buttonStyle(.plain).help("Buffer actions").accessibilityLabel("Buffer actions")
            }.disabled(model.showSettings || !model.canEdit)
        }.sharedBackgroundVisibility(.hidden)
    }
    private var bufferList: some View {
        VStack(spacing: 12) {
            HStack { Text("BUFFERS").font(.caption.weight(.semibold)).foregroundStyle(colors.sidebarSecondary); Spacer(); Text("\(model.buffers.count)").font(.caption).foregroundStyle(colors.sidebarSecondary) }.padding(.top, 16)
            TextField("Filter buffers", text: $search).textFieldStyle(.roundedBorder)
                .task(id: FilterKey(query:search, revision:model.searchRevision)) {
                    let query = search, revision = model.searchRevision
                    guard !query.isEmpty else { matches = []; return }
                    do { try await Task.sleep(for:.milliseconds(140)) } catch { return }
                    guard let ids = try? await BufferFilter(query).matchingIDs(in: model.buffers) else { return }
                    if !Task.isCancelled, model.searchRevision == revision, search == query { matches = ids }
                }
            TagFilterSuggestions(search: $search, notes: model.buffers)
            Toggle("Group by Hashtag", isOn: $grouped).font(.caption)
            ScrollView {
                LazyVStack(spacing: 3) {
                    let visible = search.isEmpty ? model.buffers : model.buffers.filter { matches.contains($0.id) }
                    let rows = sidebarOrder.rows(visible, pins: model.pinnedIDs, grouped: grouped)
                    if grouped {
                        if !rows.pinned.isEmpty {
                            TagSidebarSection(title: "Pinned") { ForEach(rows.pinned) { sidebarRow($0) } }
                        }
                        ForEach(BufferHashtags.groups(in: rows.others)) { group in
                            TagSidebarSection(title: group.title) { ForEach(group.notes) { sidebarRow($0) } }
                        }
                    } else {
                        ForEach(rows.pinned + rows.others) { sidebarRow($0) }
                    }
                }
            }
            Button { model.showTrash = true } label: {
                Label("Recently Deleted", systemImage: "trash").frame(maxWidth: .infinity, alignment: .center)
            }.buttonStyle(.plain).foregroundStyle(colors.sidebarSecondary).padding(.bottom, 14)
                .accessibilityIdentifier("sidebar.recentlyDeleted")
        }.padding(.horizontal, 12).background(Color(nsColor: colors.sidebar))
    }
    private func sidebarRow(_ note: NoteBuffer) -> some View {
        let detail = note.sidebarDetail
        return Button { model.select(note.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.text").foregroundStyle(colors.sidebarSecondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(note.title).lineLimit(1)
                    Text(detail).font(.caption2).foregroundStyle(model.selectedID == note.id && colors.usesPreset ? colors.activeText : colors.sidebarSecondary)
                }
                Spacer(minLength: 0)
                if model.dirty.contains(note.id) { Circle().fill(model.saveErrors[note.id] == nil ? Color.secondary : .red).frame(width: 5, height: 5) }
            }.padding(9).contentShape(Rectangle())
                .foregroundStyle(model.selectedID == note.id && contrast == .increased ? Color(nsColor: .alternateSelectedControlTextColor) : (model.selectedID == note.id ? colors.activeText : colors.sidebarText))
                .background(model.selectedID == note.id ? Color(nsColor: contrast == .increased ? .selectedContentBackgroundColor : colors.active) : .clear, in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).accessibilityLabel("\(note.title), \(detail)")
            .contextMenu {
                BufferContextActions(model: model, buffer: note)
            }
    }
    private var tabStrip: some View { QuickAccessBar(model: model) }
    private func status(_ note: NoteBuffer) -> some View {
        HStack {
            if let failure = model.saveErrors[note.id] {
                Button("Retry") { Task { await model.save(note.id) } }.help(failure)
                Button("Export…") { model.exportFile() }
            }
            if note.text.utf8.count > SyntaxHighlighter.maximumHighlightBytes && note.language != .plainText {
                Text("Large buffer · coloring paused").foregroundStyle(colors.statusText)
            }
            BufferStatus(note: note, dirty: model.dirty.contains(note.id),
                         failed: model.saveErrors[note.id] != nil, drive: model.drive)
                .foregroundStyle(colors.statusText)
        }.font(.caption)
    }
}

struct RenameView: View {
    var model: AppModel
    var buffer: NoteBuffer
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename Buffer").font(.title2.bold())
            TextField("Name", text: $name).onSubmit { save() }
            HStack { Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction); Button("Rename") { save() }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
        }.padding(24).frame(width: 380).onAppear { name = buffer.title }
    }
    private func save() { let name = name.trimmingCharacters(in: .whitespacesAndNewlines); guard !name.isEmpty else { return }; model.mutate(buffer.id) { $0.title = name }; dismiss() }
}

struct BufferSwitcher: View {
    var model: AppModel
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    private var matches: [NoteBuffer] { model.buffers.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) } }
    var body: some View {
        VStack(alignment: .leading) {
            TextField("Switch to buffer…", text: $query).textFieldStyle(.roundedBorder).onSubmit { if let note = matches.first { model.select(note.id); dismiss() } }
            List(matches) { note in Button { model.select(note.id); dismiss() } label: { HStack { Text(note.title); Spacer(); Text(note.language.rawValue).foregroundStyle(.secondary) } }.buttonStyle(.plain) }
            HStack { Text("Return opens the first match").font(.caption).foregroundStyle(.secondary); Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(20).frame(width: 450, height: 350)
    }
}

struct RecentlyDeletedView: View {
    var model: AppModel
    @State private var deleted: [NoteBuffer] = []
    @State private var removal: NoteBuffer?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Recently Deleted").font(.title2.bold())
            if let failure { Text(failure).foregroundStyle(.red) }
            List(deleted) { note in
                HStack {
                    Text(note.title); Spacer()
                    Button("Restore") { Task { await model.restore(note); await reload() } }
                    Button("Delete Forever…", role: .destructive) { removal = note }
                }
            }.disabled(model.deleting != nil).overlay { if deleted.isEmpty { Text("No deleted buffers").foregroundStyle(.secondary) } }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(24).frame(width: 560, height: 350).task { await reload() }
            .alert("Permanently delete this buffer?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })) {
                Button("Delete Forever", role: .destructive) {
                    if let note = removal { Task { do { try await model.permanentlyDelete(note, includingVersions: false); await reload() } catch { failure = error.localizedDescription } } }; removal = nil
                }
                if model.versionState.exists {
                    Button("Delete Buffer and All Saved Versions", role: .destructive) {
                        if let note = removal { Task { do { try await model.permanentlyDelete(note, includingVersions: true); await reload() } catch { failure = error.localizedDescription } } }; removal = nil
                    }
                }
                Button("Cancel", role: .cancel) { removal = nil }
            } message: { Text("This removes its local text and conversation history. Saved versions remain unless you choose to delete them too. External backups are unchanged.") }
    }
    private func reload() async { do { deleted = try await model.store.deleted() } catch { failure = error.localizedDescription } }
}

struct AIPanel: View {
    @Bindable var model: AppModel
    @AppStorage("appearance") private var appearance = "System"
    @Environment(\.colorSchemeContrast) private var contrast
    private var colors: WorkspaceColors { WorkspaceColors(theme: .saved(appearance), highContrast: contrast == .increased) }
    @State private var context = AppModel.SendContext.none
    @State private var clear = false
    var body: some View {
        GeometryReader { geometry in
            if geometry.size.height < 600 {
                ScrollView { panel(compact: true) }
            } else { panel(compact: false) }
        }
    }
    private func panel(compact: Bool) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text("AI Assistance").font(.headline); Spacer()
                Button { model.showAI = false } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Close AI panel")
            }
            Picker("Provider", selection: $model.provider) {
                ForEach(Provider.allCases) { Text($0 == .apple ? "Apple — On Device" : $0.rawValue).tag($0) }
            }.pickerStyle(.menu)
            switch model.provider.authentication(useChatGPTPlan: model.usesChatGPTPlan) {
            case .apiKey:
                AssistantModelStatus(provider: model.provider, model: model.modelName(model.provider))
                    .id(model.provider)
                    .font(.caption).foregroundStyle(colors.sidebarSecondary)
            case .chatGPTPlan:
                VStack(alignment: .leading, spacing: 4) {
                    Text("Using ChatGPT plan").font(.caption.weight(.medium))
                    if let account = model.chatGPT.selected {
                        Text(account.label).font(.caption2).foregroundStyle(colors.sidebarSecondary)
                        Text(model.chatGPT.model).font(.caption).textSelection(.enabled)
                        Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!).font(.caption)
                    } else {
                        Text("Sign in through Settings → Connections").font(.caption)
                    }
                }
            case .onDevice:
                Text(model.appleStatus.modelName).font(.caption).foregroundStyle(colors.sidebarSecondary)
            }

            if model.provider == .apple {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.appleStatus.detail).font(.caption).foregroundStyle(colors.sidebarSecondary)
                    if model.appleStatus.available { Text("\(model.appleStatus.contextTokens.formatted()) token context · No API key · No cloud fallback").font(.caption2).foregroundStyle(colors.sidebarSecondary) }
                    Button("Recheck availability") { model.refreshAppleStatus() }.font(.caption)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if let note = model.current {
                            ForEach(note.messages.filter { $0.provider == model.provider }) { message in
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack { Text(message.role == "user" ? "You" : message.provider.rawValue).font(.caption.bold()); Spacer(); if !message.complete { Text("Incomplete").font(.caption2).foregroundStyle(colors.sidebarSecondary) } }
                                    if message.role == "user", let boundary = message.text.range(of: "\n\nThe following is quoted text") {
                                        Text(String(message.text[..<boundary.lowerBound])).textSelection(.enabled)
                                        DisclosureGroup("Included context") { Text(String(message.text[boundary.lowerBound...])).font(.caption).textSelection(.enabled) }
                                    } else if message.role == "assistant", !message.text.isEmpty {
                                        ChatMessageContent(text: message.text)
                                    } else { Text(message.text.isEmpty ? "Waiting for response…" : message.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                                    if message.role == "assistant", !message.text.isEmpty {
                                        HStack {
                                            Button("Copy") { AppModel.copy(message.text) }
                                            Menu("Use Result") {
                                                ForEach(AppModel.ApplyAction.allCases, id: \.self) { action in
                                                    Button(action.rawValue) { model.apply(message, action: action) }
                                                        .disabled(!action.isAvailable(for: message, in: note))
                                                }
                                            }.menuOrder(.fixed)
                                        }.controlSize(.small)
                                    }
                                }.padding(12).background(message.role == "user" ? Color.accentColor.opacity(0.07) : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10)).id(message.id)
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                }.frame(height: compact ? 180 : nil).onChange(of: model.current?.messages.last?.text) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
            Divider()
            Picker("Send context", selection: $context) {
                Text("None").tag(AppModel.SendContext.none); Text("Selection").tag(AppModel.SendContext.selection).disabled(!hasSelection)
                Text("Current Block").tag(AppModel.SendContext.block)
                Text("Current Buffer").tag(AppModel.SendContext.current)
            }
            Text(context == .none ? (model.provider == .apple ? "Uses your prompt and Apple conversation on this Mac." : "Sends your prompt and prior conversation, including earlier quoted text, to the selected account even after switching accounts.") : "\(model.provider == .apple ? "Uses locally" : "Sends") \(context.rawValue.lowercased()) from “\(model.current?.title ?? "")” plus this provider’s conversation, including earlier quoted text across account changes.")
                .font(.caption2).foregroundStyle(colors.sidebarSecondary).frame(maxWidth: .infinity, alignment: .leading)
            TextEditor(text: $model.aiPrompt).font(.body).frame(height: 75).scrollContentBackground(.hidden).padding(6).background(.quaternary, in: RoundedRectangle(cornerRadius: 8)).accessibilityLabel("AI prompt")
            HStack {
                Button("Clear History…") { clear = true }
                    .disabled(model.current?.messages.isEmpty != false)
                Spacer()
                if model.activeRequest != nil { Button("Stop") { model.stopAI() } }
                else { Button("Send") { model.send(prompt: model.aiPrompt, context: context); if model.error == nil && model.provider.authentication(useChatGPTPlan: model.usesChatGPTPlan) == .apiKey { model.aiPrompt = "" } }.buttonStyle(.borderedProminent).disabled(model.aiPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.current == nil || appleUnavailable) }
            }
            if model.activeRequest != nil, model.requestBuffer != model.selectedID { Text("Generating in another buffer").font(.caption).foregroundStyle(colors.sidebarSecondary) }
            if model.activeRequest != nil, model.requestProvider == .apple {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Preparing or generating on this Mac…").font(.caption).foregroundStyle(colors.sidebarSecondary) }
            }
        }.foregroundStyle(colors.sidebarText).padding(14).background(Color(nsColor: colors.sidebar))
            .task { if model.provider == .apple { model.refreshAppleStatus() } }
            .onChange(of: model.provider) { _, provider in if provider == .apple { model.refreshAppleStatus() } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in if model.provider == .apple { model.refreshAppleStatus() } }
            .onChange(of: hasSelection) { _, selected in if !selected && context == .selection { context = .none } }
            .onChange(of: model.selectedID) { _, _ in if !hasSelection && context == .selection { context = .none } }
            .alert("Clear this buffer's AI history?", isPresented: $clear) {
                Button("Clear History", role: .destructive) { if let id = model.selectedID { Task { await model.clearHistory(id) } } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("This stops generation and removes local history for all providers, including recovery copies. Cloud provider records are unaffected.") }
    }
    private var hasSelection: Bool { model.hasSelection }
    private var appleUnavailable: Bool { model.provider == .apple && !model.appleStatus.available }
}
