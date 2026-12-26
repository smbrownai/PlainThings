import SwiftUI
import PlainThingsCore

struct GitHubView: View {
    var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var kind: RemoteBinding.Kind = .repository
    @State private var repository = ""
    @State private var branch = "main"
    @State private var path = ""
    @State private var commit = "Update note with Plain Things"
    @State private var gistID = ""
    @State private var newGist = false
    @State private var description = ""
    @State private var isPublic = false
    @State private var gists: [GistSummary] = []
    @State private var files: [String] = []
    @State private var page = 1
    @State private var busy = false
    @State private var status = ""
    @State private var confirmWrite = false
    @State private var confirmPull = false
    @State private var captured: NoteBuffer?
    @State private var pendingBinding: RemoteBinding?
    @State private var pendingPublic = false
    @State private var pendingDescription = ""
    @State private var pendingCommit = ""
    @State private var pendingDestination: RemoteDestination?

    init(model: AppModel, initialGists: [GistSummary] = [], initialKind: RemoteBinding.Kind = .repository, initialGistID: String = "", creatingNew: Bool = false) {
        self.model = model; _gists = State(initialValue: initialGists); _kind = State(initialValue: initialKind)
        _gistID = State(initialValue: initialGistID); _newGist = State(initialValue: creatingNew)
        _files = State(initialValue: initialGists.first(where: { $0.id == initialGistID })?.files.keys.sorted() ?? [])
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("GitHub Transfers").font(.title2.bold()); Spacer(); Button("Tokens…") { model.showGitHub = false; model.openSettings(.connections) } }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Transfers are manual. Import creates a separate buffer; a linked Gist pull saves a version before updating its buffer.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Picker("Destination", selection: $kind) {
                        Text("Repository file").tag(RemoteBinding.Kind.repository); Text("Gist").tag(RemoteBinding.Kind.gist)
                    }.pickerStyle(.segmented)
                    if kind == .repository {
                        row("Repository") { TextField("owner/name", text: $repository) }
                        row("Branch") { TextField("Branch", text: $branch) }
                        row("File path") { TextField("File path", text: $path) }
                        row("Commit message") { TextField("Commit message", text: $commit) }
                    } else {
                        Picker("Gist action", selection: $newGist) {
                            Text("Existing Gist").tag(false); Text("New Gist").tag(true)
                        }.pickerStyle(.segmented).onChange(of: newGist) { _, value in
                            if value { gistID = ""; files = []; isPublic = false; description = model.current?.title ?? "Plain Things buffer" }
                        }
                        if !newGist {
                            HStack {
                                Button("List My Gists") { model.remoteOperation { page = 1; await list() } }
                                if !gists.isEmpty { Button("Load More") { model.remoteOperation { page += 1; await list() } } }
                            }
                            if !gists.isEmpty {
                                row("Choose Gist") {
                                    Menu {
                                        ForEach(gists) { gist in
                                            Button(String(gist.displayName.prefix(100)) + (gist.public ? " · Public" : " · Secret")) { choose(gist) }
                                        }
                                    } label: {
                                        HStack {
                                            Text(gists.first(where: { $0.id == gistID })?.displayName ?? "Choose a Gist").lineLimit(1).truncationMode(.middle)
                                            Spacer(minLength: 4)
                                        }.frame(maxWidth: .infinity)
                                    }.menuStyle(.borderlessButton).help(gists.first(where: { $0.id == gistID })?.displayName ?? "Choose a Gist")
                                }
                            }
                            row("Gist ID") {
                                HStack { TextField("Paste an ID", text: $gistID); Button("Load Files") { model.remoteOperation { await loadFiles() } }.disabled(gistID.isEmpty) }
                            }
                            if !files.isEmpty {
                                row("Gist file") {
                                    Menu { ForEach(files, id: \.self) { file in Button(String(file.prefix(100))) { path = file } } }
                                    label: { Text(path.isEmpty ? "Choose a file" : path).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading) }
                                    .menuStyle(.borderlessButton).help(path)
                                }
                            }
                        }
                        row("Filename") { TextField("note.txt", text: $path) }
                        if newGist {
                            row("Description") { TextField("A readable name for this Gist", text: $description).accessibilityIdentifier("gist.description") }
                            Toggle("Create a public Gist", isOn: $isPublic)
                            Text(isPublic ? "Anyone can discover this Gist." : "Secret Gists are unlisted, not private. Anyone with the link can read them.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Updates preserve the Gist’s description, visibility and other files. Concurrent writes have a small race window after the conflict check.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let binding = model.current?.remote {
                        HStack(alignment: .top) {
                            Label("Current buffer has a \(binding.kind == .gist ? "Gist" : "repository") link", systemImage: "link").fixedSize(horizontal: false, vertical: true)
                            Spacer(); Button("Use Linked Destination") { use(binding) }
                        }.font(.caption)
                    }
                    if kind == .gist, !newGist, let link = model.current?.remote, link.kind == .gist {
                        VStack(alignment: .leading, spacing: 8) {
                            Button("Pull Changes into Linked Buffer…") {
                                model.remoteOperation {
                                    await model.prepareGistPull(id: gistID, path: path)
                                    if model.canEdit && model.gistPullReview != nil { confirmPull = true }
                                }
                            }.disabled(link.gistID != gistID || link.path != path || !model.versionState.settings.enabled || model.versionBusy || model.activeRequest != nil)
                                .accessibilityIdentifier("gist.pullLinked")
                                .confirmationDialog(model.gistPullReview?.canApply == true ? "Pull Gist changes into this buffer?" : "Local edits conflict with the Gist", isPresented: $confirmPull, titleVisibility: .visible) {
                                    if let review = model.gistPullReview {
                                        if review.canApply {
                                            Button("Save Version and Pull") { model.remoteOperation { await model.applyGistPull(review) } }
                                        } else {
                                            Button("Import Gist as New Buffer") { model.importReviewedGist(review) }
                                        }
                                    }
                                    Button("Cancel", role: .cancel) { model.cancelGistPull() }
                                } message: {
                                    if let review = model.gistPullReview {
                                        Text(review.canApply ? "\(review.source.title) ← \(review.remote.binding.path)\nA named encrypted Before Gist Pull version is saved first. Current title, language, conversation and pins are kept." : "This buffer and the Gist changed differently since their last transfer. Local edits will not be overwritten. Import the Gist text as a separate buffer to compare.")
                                    }
                                }

                            if model.activeRequest != nil {
                                Text("Stop AI generation before pulling, so the conversation can finish safely.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            } else if !model.versionState.settings.enabled {
                                Text("Enable encrypted version history before updating a linked buffer. Import as New Buffer remains available.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Button("Storage settings") { model.showGitHub = false; model.openSettings(.storage) }
                            } else {
                                Text("Uses this buffer’s exact linked Gist/file. Local edits are checked before replacement; conflicts can be imported separately.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if !model.gistPullStatus.isEmpty { Text(model.gistPullStatus).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("gist.pullStatus") }
                    if !status.isEmpty { Text(status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
                }.textFieldStyle(.roundedBorder).frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 4)
            }
            Divider()
            HStack {
                if busy || model.gistPullBusy { ProgressView().controlSize(.small) }
                Button("Import as New Buffer") { model.remoteOperation { await pull() } }.disabled(path.isEmpty || (kind == .gist && (newGist || gistID.isEmpty)) || busy)
                Button(kind == .gist && newGist ? "Create Gist…" : "Push Buffer…") { model.remoteOperation { await prepareWrite() } }
                    .disabled(model.current == nil || path.isEmpty || (kind == .gist && !newGist && gistID.isEmpty) || busy)
                Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }.controlSize(.regular)
        }.padding(24).frame(width: 640, height: 420).background(Color(nsColor: .windowBackgroundColor)).disabled(busy || model.gistPullBusy)
            .onAppear {
                if let binding = model.current?.remote { use(binding) }
                else if let note = model.current { path = note.title.replacingOccurrences(of: "/", with: "-") + "." + note.language.fileExtension }
                if description.isEmpty { description = model.current?.title ?? "Plain Things buffer" }
            }
            .onChange(of: gistID) { _, _ in model.cancelGistPull(); confirmPull = false }
            .onChange(of: path) { _, _ in model.cancelGistPull(); confirmPull = false }
            .onChange(of: kind) { _, _ in model.cancelGistPull(); confirmPull = false }
            .onChange(of: newGist) { _, _ in model.cancelGistPull(); confirmPull = false }
            .onDisappear { model.cancelTransfers() }
            .confirmationDialog("Send this buffer to GitHub?", isPresented: $confirmWrite, titleVisibility: .visible) {
                Button("Send to GitHub") { model.remoteOperation { await push() } }
                Button("Cancel", role: .cancel) { captured = nil; pendingBinding = nil }
            } message: {
                Text("\(captured?.title ?? "Buffer") → \(pendingDestination?.name ?? "") / \(pendingBinding?.path ?? "")\nVisibility: \(pendingDestination?.visibility ?? "Unknown")\(pendingBinding?.kind == .repository ? "\nBranch: \(pendingBinding?.branch ?? "")\nCommit: \(pendingCommit)" : (pendingBinding?.gistID.isEmpty == true ? "\nDescription: \(pendingDescription)" : ""))")
            }
    }
    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).frame(width: 112, alignment: .trailing).fixedSize(horizontal: false, vertical: true)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxWidth: .infinity)
    }
    private func choose(_ gist: GistSummary) {
        gistID = gist.id; files = gist.files.keys.sorted()
        if !files.contains(path) { path = files.first ?? "" }
    }
    private func use(_ binding: RemoteBinding) {
        newGist = false
        kind = binding.kind; repository = binding.repository; branch = binding.branch; path = binding.path; gistID = binding.gistID
    }
    private func binding() -> RemoteBinding {
        let candidate = RemoteBinding(kind: kind, repository: repository.trimmingCharacters(in: .whitespacesAndNewlines), branch: branch, path: path, gistID: gistID, version: "")
        if let existing = model.current?.remote, existing.kind == kind, existing.path == path,
           (kind == .gist ? existing.gistID == gistID : existing.repository == candidate.repository && existing.branch == branch) { return existing }
        return candidate
    }
    private func prepareWrite() async {
        captured = model.current; pendingBinding = binding(); pendingPublic = isPublic
        pendingDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if pendingDescription.isEmpty { pendingDescription = captured?.title ?? "Plain Things buffer" }
        pendingCommit = commit
        guard let target = pendingBinding else { return }
        busy = true
        do {
            pendingDestination = try await model.github(target.kind).destination(for: target, newGistPublic: pendingPublic)
            busy = false; confirmWrite = true
        } catch { busy = false; status = error.localizedDescription; captured = nil; pendingBinding = nil; pendingDestination = nil }
    }
    private func list() async {
        busy = true; defer { busy = false }
        do {
            let result = try await model.github(.gist).listGists(page: page)
            if page == 1 { gists = result } else { gists.append(contentsOf: result.filter { item in !gists.contains { $0.id == item.id } }) }
            status = result.isEmpty ? "No more Gists." : "Loaded \(gists.count) Gists. Choose one and its file."
        } catch { if page > 1 { page -= 1 }; status = error.localizedDescription }
    }
    private func loadFiles() async {
        busy = true; defer { busy = false }
        do { let gist = try await model.github(.gist).gist(gistID); files = gist.files.keys.sorted(); path = files.first ?? ""; status = gist.public ? "Public Gist" : "Secret/unlisted Gist" }
        catch { status = error.localizedDescription }
    }
    private func pull() async {
        busy = true; defer { busy = false }
        do {
            guard let token = model.fileImportToken else { return }
            let target = binding(); let client = try model.github(kind)
            let remote = try await (kind == .repository ? client.readRepository(target) : client.readGist(id: gistID, filename: path))
            guard !Task.isCancelled, token == model.fileImportToken else { return }
            model.importRemote(remote); status = "Imported as a separate local buffer."
        } catch { status = error.localizedDescription }
    }
    private func push() async {
        guard let snapshot = captured, let target = pendingBinding else { return }
        busy = true; defer { busy = false; captured = nil; pendingBinding = nil }
        do {
            let client = try model.github(target.kind); let updated: RemoteBinding
            let currentDestination = try await client.destination(for: target, newGistPublic: pendingPublic)
            try Task.checkCancellation()
            guard model.canEdit, currentDestination == pendingDestination else { throw PlainError("The destination visibility changed. Review the destination again before sending.") }
            if target.kind == .repository { updated = try await client.writeRepository(text: snapshot.text, binding: target, message: pendingCommit) }
            else if target.gistID.isEmpty { updated = try await client.createGist(text: snapshot.text, filename: target.path, description: pendingDescription, isPublic: pendingPublic) }
            else {
                guard !target.version.isEmpty else { throw PlainError("Import this Gist file first, then push from its linked local buffer. This protects existing remote text.") }
                updated = try await client.updateGist(text: snapshot.text, binding: target)
            }
            try Task.checkCancellation()
            await model.linked(updated, to: snapshot); use(updated)
            if target.kind == .gist, target.gistID.isEmpty {
                // Preserve the successful create even if refreshing the catalog later fails.
                if let gist = try? await client.gist(updated.gistID) {
                    gists.removeAll { $0.id == gist.id }; gists.insert(gist, at: 0); files = gist.files.keys.sorted()
                }
            }
            status = "GitHub confirmed the write to \(updated.path)."
        } catch { status = error.localizedDescription }
    }
}
