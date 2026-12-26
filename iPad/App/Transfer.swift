import PlainThingsCore
import SwiftUI

struct TransferView: View {
  let library: Library
  let note: NoteBuffer
  @State private var target: RemoteBinding
  @State private var message = ""
  @State private var isPublic = false
  @State private var gists: [GistSummary] = []
  @State private var page = 1
  @State private var review: GistPullReview?
  @State private var upload: Upload?

  init(library: Library, note: NoteBuffer) {
    self.library = library
    self.note = note
    _target = State(
      initialValue: note.remote
        ?? RemoteBinding(
          kind: .repository, branch: "main", path: note.title + "." + note.language.fileExtension,
          version: ""))
  }

  private struct Upload: Identifiable {
    let id = UUID()
    let binding: RemoteBinding
    let destination: RemoteDestination
    let message: String
    let isPublic: Bool
    let client: GitHubClient
  }
  private var linked: Bool { note.remote == target && !target.version.isEmpty }
  private func client() throws -> GitHubClient {
    GitHubClient(token: try (target.kind == .repository ? Credential.repo : .gist).value())
  }
  var body: some View {
    Form {
      Section {
        Picker("Destination", selection: $target.kind) {
          Text("Repository").tag(RemoteBinding.Kind.repository)
          Text("Gist").tag(RemoteBinding.Kind.gist)
        }.pickerStyle(.segmented)
        if target.kind == .repository {
          TextField("owner/repository", text: $target.repository)
          TextField("Branch", text: $target.branch)
        } else {
          TextField("Gist ID · blank for new", text: $target.gistID)
          if target.gistID.isEmpty { Toggle("Create publicly", isOn: $isPublic) }
          Button("Browse My Gists") { browse(1) }
          if !gists.isEmpty {
            Menu("Choose Gist File") {
              ForEach(gists) { gist in
                Menu(gist.displayName) {
                  ForEach(gist.files.keys.sorted(), id: \.self) { path in
                    Button(path) {
                      target.gistID = gist.id
                      target.path = path
                    }
                  }
                }
              }
            }
            if page > 1 { Button("Previous Page") { browse(page - 1) } }
            if gists.count == 100 { Button("Next Page") { browse(page + 1) } }
          }
        }
        TextField(target.kind == .repository ? "File path" : "Filename", text: $target.path)
        Button("Import as New Buffer") { download(pulling: false) }
        if let remote = note.remote {
          Button("Use Linked File") { target = remote }
          Button("Unlink Local Buffer") {
            library.edit(note.id) { $0.remote = nil }
            library.panel = nil
          }
        }
        Button("Connections") { library.openSettings(.connections) }
      }
      if linked && target.kind == .gist {
        Section("Pull linked Gist") {
          Button("Check for Changes") { download(pulling: true) }
          if let review {
            switch review.disposition {
            case .unchanged: Text("Upstream unchanged. Your local edits are preserved.")
            case .conflict: Text("Both copies changed. Import as a new buffer to keep both.")
            case .ready, .matching:
              Text(review.remote.text).monospaced().textSelection(.enabled)
              Button("Save Version and Apply Pull") {
                library.run {
                  let fresh = try await client().readGist(id: target.gistID, filename: target.path)
                  guard fresh.binding == review.remote.binding,
                    fresh.text.utf8.elementsEqual(review.remote.text.utf8)
                  else {
                    throw PlainError("The Gist changed. Review it again.")
                  }
                  try Task.checkCancellation()
                  try await library.acceptPull(review)
                }
              }.disabled(!library.history.settings.enabled)
              if !library.history.settings.enabled {
                Text("Enable encrypted version history for in-place pulls.")
              }
            }
          }
        }
      }
      Section("Upload · \(note.title)") {
        TextField(
          target.kind == .repository ? "Commit message" : "New Gist description", text: $message)
        Button(linked ? "Review Update" : "Review New File") {
          var binding = target
          if !linked { binding.version = "" }
          let destination = binding
          library.run {
            let api = try client()
            let info = try await api.destination(for: destination, newGistPublic: isPublic)
            try Task.checkCancellation()
            upload = Upload(
              binding: destination, destination: info, message: message, isPublic: isPublic,
              client: api)
          }
        }.disabled(
          target.path.isEmpty || (target.kind == .gist && !target.gistID.isEmpty && !linked))
        Text(
          "Only the current text is uploaded. A successful transfer links this buffer to that file. Import an existing file before updating it."
        ).font(.footnote)
      }
    }
    .autocorrectionDisabled().textInputAutocapitalization(.never)
    .onChange(of: target) { _, _ in review = nil }
    .alert(
      "Upload \(BufferCounts.fileSize(note.text.utf8.count))?",
      isPresented: Binding(get: { upload != nil }, set: { if !$0 { upload = nil } }),
      presenting: upload
    ) { item in
      Button("Upload") { send(item) }
      Button("Cancel", role: .cancel) {}
    } message: { item in
      Text(
        "\(item.destination.name) · \(item.destination.visibility)\n\(item.binding.branch) \(item.binding.path)\n\(item.message)\nThis sends readable text outside your library."
      )
    }
  }

  func browse(_ number: Int) {
    library.run {
      let values = try await client().listGists(page: number)
      if values.isEmpty { throw PlainError("No more Gists.") }
      gists = values
      page = number
    }
  }
  func download(pulling: Bool) {
    let binding = target
    library.run {
      let api = try client()
      let value =
        binding.kind == .repository
        ? try await api.readRepository(binding)
        : try await api.readGist(id: binding.gistID, filename: binding.path)
      try Task.checkCancellation()
      if pulling {
        review = try GistPullReview(source: note, remote: value)
      } else {
        var imported = NoteBuffer(
          title: (binding.path as NSString).lastPathComponent, text: value.text,
          language: .fromExtension((binding.path as NSString).pathExtension))
        imported.remote = value.binding
        imported.remote?.localContentRevision = imported.contentRevision
        library.add(imported)
      }
    }
  }
  private func send(_ item: Upload) {
    library.run {
      let binding = item.binding
      let destination = try await item.client.destination(
        for: binding, newGistPublic: item.isPublic)
      guard destination == item.destination, library.current == note else {
        throw PlainError("The destination or buffer changed. Review the upload again.")
      }
      try Task.checkCancellation()
      var result: RemoteBinding
      if binding.kind == .repository {
        result = try await item.client.writeRepository(
          text: note.text, binding: binding, message: item.message)
      } else if binding.gistID.isEmpty {
        result = try await item.client.createGist(
          text: note.text, filename: binding.path, description: item.message,
          isPublic: item.isPublic)
      } else {
        result = try await item.client.updateGist(text: note.text, binding: binding)
      }
      guard library.current == note else {
        throw PlainError("Uploaded, but the local buffer changed. Reimport to link.")
      }
      result.localContentRevision = note.contentRevision
      library.edit(note.id) { $0.remote = result }
      await library.flush()
      if library.dirty.isEmpty {
        library.panel = nil
        library.notice = "Uploaded and verified \(binding.path)."
      }
    }
  }
}
