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
                            .menuStyle(.borderlessButton).frame(maxWidth: 260, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                            .accessibilityLabel("Actions for \(buffer.title)")
                            .contextMenu { BufferContextActions(model: model, buffer: buffer) }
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
                        }.controlSize(.small).padding(.horizontal, 16).padding(.vertical, 5)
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
    var addingToQuickAccess = false
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    private var matches: [NoteBuffer] { model.buffers.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) } }
    var body: some View {
        VStack(alignment: .leading) {
            if addingToQuickAccess { Text("Add to Quick Access").font(.headline) }
            TextField(addingToQuickAccess ? "Find a buffer to add…" : "Switch to buffer…", text: $query)
                .textFieldStyle(.roundedBorder).onSubmit { if let note = matches.first { choose(note) } }
            List(matches) { note in
                Button { choose(note) } label: {
                    HStack {
                        Text(note.title)
                        Spacer()
                        if addingToQuickAccess && model.isPinned(note.id) {
                            Label("Already added", systemImage: "checkmark").foregroundStyle(.secondary)
                        } else { Text(note.language.rawValue).foregroundStyle(.secondary) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            HStack {
                Text(addingToQuickAccess ? "Return adds the first match" : "Return opens the first match").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width: 450, height: 350)
    }
    private func choose(_ note: NoteBuffer) {
        if addingToQuickAccess { model.pin(note.id) }
        else { model.select(note.id) }
        dismiss()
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
    @State private var showingContextDetails = false
    @State private var refreshingModels = false
    @State private var modelRefreshStatus: String?
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("AI Assistance").font(.headline)
                Spacer()
                Button { model.showAI = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel("Close AI panel")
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
                        if model.current?.messages.contains(where: { $0.provider == model.provider }) != true {
                            Text("Ask about your writing or code.")
                                .font(.callout).foregroundStyle(colors.sidebarSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 12)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).onChange(of: model.current?.messages.last?.text) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
            composer
        }.foregroundStyle(colors.sidebarText).padding(14).background(Color(nsColor: colors.sidebar))
            .task { if model.provider == .apple { model.refreshAppleStatus() } }
            .onChange(of: model.provider) { _, provider in
                modelRefreshStatus = nil
                if provider == .apple { model.refreshAppleStatus() }
            }
            .onChange(of: model.chatGPT.vault.selectedID) { _, _ in modelRefreshStatus = nil }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in if model.provider == .apple { model.refreshAppleStatus() } }
            .onChange(of: hasSelection) { _, selected in if !selected && context == .selection { context = .none } }
            .onChange(of: model.selectedID) { _, _ in if !hasSelection && context == .selection { context = .none } }
            .alert("Clear this buffer's AI history?", isPresented: $clear) {
                Button("Clear History", role: .destructive) { if let id = model.selectedID { Task { await model.clearHistory(id) } } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("This stops generation and removes local history for all providers, including recovery copies. Cloud provider records are unaffected.") }
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Menu {
                    ForEach([AppModel.SendContext.none, .selection, .block, .current], id: \.self) { item in
                        Button { context = item } label: {
                            if context == item { Label(item.rawValue, systemImage: "checkmark") }
                            else { Text(item.rawValue) }
                        }.disabled(item == .selection && !hasSelection)
                    }
                } label: { Text("Send Context: \(context.rawValue)") }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Send Context: \(context.rawValue)")
                Spacer(minLength: 0)
                Button { showingContextDetails = true } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.plain).accessibilityLabel("What will be sent")
                    .popover(isPresented: $showingContextDetails) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("What will be sent").font(.headline)
                            Text(contextDetails).fixedSize(horizontal: false, vertical: true)
                            if model.usesChatGPTPlan, model.provider == .openAI, let account = model.chatGPT.selected {
                                Text("Account: \(account.label)").font(.caption)
                            }
                        }.padding(16).frame(width: 280)
                    }
            }.font(.caption)
            if context != .none, let note = model.current {
                HStack(spacing: 5) {
                    Image(systemName: "doc.text")
                    Text(note.title).lineLimit(1).truncationMode(.middle)
                    Button { context = .none } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Remove buffer context")
                }.font(.caption).padding(.horizontal, 7).padding(.vertical, 4)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            }
            TextEditor(text: $model.aiPrompt).font(.body).frame(height: 68)
                .scrollContentBackground(.hidden)
                .overlay(alignment: .topLeading) {
                    if model.aiPrompt.isEmpty {
                        Text("Ask about your writing or code…").foregroundStyle(colors.sidebarSecondary)
                            .padding(.leading, 5).padding(.top, 1).allowsHitTesting(false)
                    }
                }.accessibilityLabel("AI prompt")
            HStack(spacing: 6) {
                Picker("Service", selection: $model.provider) {
                    ForEach(Provider.allCases) { provider in
                        Text(provider == .apple ? "Apple" : provider.rawValue).tag(provider)
                    }
                }.labelsHidden().pickerStyle(.menu).fixedSize()
                    .accessibilityLabel("AI service").disabled(model.activeRequest != nil)
                modelControl.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Menu {
                    Button("AI Settings…") { model.openSettings(.connections) }
                    Button("Clear History…", role: .destructive) { clear = true }
                        .disabled(model.current?.messages.isEmpty != false)
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("AI actions")
                if model.activeRequest != nil {
                    Button { model.stopAI() } label: { Image(systemName: "stop.fill").frame(width: 22, height: 22) }
                        .accessibilityLabel("Stop generating").help("Stop generating")
                } else {
                    Button {
                        model.send(prompt: model.aiPrompt, context: context)
                        if model.error == nil && model.provider.authentication(useChatGPTPlan: model.usesChatGPTPlan) == .apiKey { model.aiPrompt = "" }
                    } label: { Image(systemName: "arrow.up").frame(width: 22, height: 22) }
                    .buttonStyle(.borderedProminent).accessibilityLabel("Send prompt").help("Send prompt")
                    .disabled(model.aiPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.current == nil || appleUnavailable)
                }
            }.controlSize(.small)
            connectionStatus
            if model.provider == .openAI && model.usesChatGPTPlan {
                if refreshingModels {
                    Label("Refreshing models…", systemImage: "arrow.clockwise").font(.caption2)
                } else if let modelRefreshStatus {
                    Text(modelRefreshStatus).font(.caption2).foregroundStyle(colors.sidebarSecondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            if model.activeRequest != nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(model.requestBuffer != model.selectedID ? "Generating in another buffer" : model.requestProvider == .apple ? "Generating on this Mac…" : "Generating…")
                        .font(.caption).foregroundStyle(colors.sidebarSecondary)
                }
            }
        }.padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(colors.sidebarSecondary.opacity(0.2)) }
    }

    @ViewBuilder private var modelControl: some View {
        switch model.provider.authentication(useChatGPTPlan: model.usesChatGPTPlan) {
        case .onDevice:
            Text(model.appleStatus.modelName).font(.caption).lineLimit(1).help(model.appleStatus.modelName)
        case .chatGPTPlan:
            Menu {
                ForEach(model.chatGPT.models) { item in
                    Button {
                        model.chatGPT.chooseModel(item.slug)
                        modelRefreshStatus = nil
                    } label: {
                        if model.chatGPT.model == item.slug { Label(item.displayName, systemImage: "checkmark") }
                        else { Text(item.displayName) }
                    }
                }
                Divider()
                Button("Refresh Models") { refreshPlanModels() }
                    .disabled(model.chatGPT.busy || refreshingModels || model.chatGPT.selected?.canUsePlan != true || model.chatGPT.selected?.accessToken.isEmpty != false)
            } label: { Text(model.chatGPT.model.isEmpty ? "Choose model" : model.chatGPT.model).lineLimit(1).truncationMode(.middle) }
            .menuStyle(.borderlessButton).disabled(model.activeRequest != nil || model.chatGPT.busy || refreshingModels)
                .accessibilityLabel("AI model").help(model.chatGPT.model)
        case .apiKey:
            ComposerModelControl(provider: model.provider).id(model.provider).disabled(model.activeRequest != nil)
        }
    }

    private func refreshPlanModels() {
        guard !model.chatGPT.busy, !refreshingModels else { return }
        refreshingModels = true
        modelRefreshStatus = nil
        let accountID = model.chatGPT.vault.selectedID
        Task { @MainActor in
            await model.chatGPT.refreshModels()
            refreshingModels = false
            if model.provider == .openAI, model.chatGPT.vault.selectedID == accountID {
                modelRefreshStatus = model.chatGPT.status
            }
        }
    }

    @ViewBuilder private var connectionStatus: some View {
        switch model.provider.authentication(useChatGPTPlan: model.usesChatGPTPlan) {
        case .apiKey:
            HStack {
                AssistantModelStatus(provider: model.provider, model: model.modelName(model.provider), statusOnly: true,
                                     openSettings: { model.openSettings(.connections) })
                    .id(model.provider)
            }.font(.caption2).foregroundStyle(colors.sidebarSecondary)
        case .chatGPTPlan:
            if model.chatGPT.selected?.canUsePlan != true || model.chatGPT.selected?.accessToken.isEmpty != false {
                statusLink("ChatGPT plan sign-in required")
            }
        case .onDevice:
            if appleUnavailable { statusLink("Apple AI unavailable on this Mac") }
        }
    }

    private func statusLink(_ title: String) -> some View {
        HStack {
            Text(title).font(.caption2)
            Spacer(minLength: 0)
            Button("Open Settings") { model.openSettings(.connections) }.font(.caption2).buttonStyle(.borderless)
        }.foregroundStyle(colors.sidebarSecondary)
    }

    private var contextDetails: String {
        let local = model.provider == .apple
        let included = context == .none ? "your prompt" : "your prompt and \(context.rawValue.lowercased()) from “\(model.current?.title ?? "")”"
        return "\(local ? "Uses locally" : "Sends") \(included), plus this service’s conversation for this buffer. Earlier quoted text remains in that conversation, including after account changes.\(local ? " Nothing is sent to a cloud service." : " The selected account is used only when you send a request.")"
    }

    private var hasSelection: Bool { model.hasSelection }
    private var appleUnavailable: Bool { model.provider == .apple && !model.appleStatus.available }
}

/// Uses the same saved model ID as Connections; opening the control makes no network request.
private struct ComposerModelControl: View {
    @AppStorage private var modelID: String
    @State private var editing = false
    @State private var draft = ""
    init(provider: Provider) {
        _modelID = AppStorage(wrappedValue: provider.defaultModel, "model.\(provider.rawValue)")
    }
    var body: some View {
        Button { draft = modelID; editing = true } label: {
            HStack(spacing: 3) {
                Text(modelID.isEmpty ? "Choose model" : modelID).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 8))
            }
        }.buttonStyle(.plain).font(.caption).accessibilityLabel("AI model").help(modelID)
            .popover(isPresented: $editing) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Model").font(.headline)
                    TextField("Model ID", text: $draft).onSubmit { save() }
                    HStack {
                        Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
                        Spacer()
                        Button("Use Model") { save() }.keyboardShortcut(.defaultAction)
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }.padding(16).frame(width: 260)
            }
    }
    private func save() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        modelID = value
        editing = false
    }
}
