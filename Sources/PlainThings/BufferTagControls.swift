import PlainThingsCore
import SwiftUI

struct BufferTagControls: View {
    let note: NoteBuffer
    let notes: [NoteBuffer]
    let update: ([String]) -> Void
    let filter: (String) -> Void
    @State private var editing = false
    @State private var draft = ""
    private var tags: [String] { note.hashtags ?? [] }

    var body: some View {
        HStack(spacing: 4) {
            if !tags.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        ForEach(tags.prefix(3), id: \.self) { tag in
                            Button("#" + tag) { filter(tag) }
                                .accessibilityIdentifier("headerTag." + tag)
                        }
                        if tags.count > 3 { Button("+\(tags.count - 3)") { editing = true } }
                    }.fixedSize()
                    Button("Tags (\(tags.count))") { editing = true }
                }
            }
            Button { editing = true } label: { Image(systemName: "tag") }
                .accessibilityLabel("Edit hashtags")
                .accessibilityIdentifier("editHashtags")
        }
        .font(.caption).buttonStyle(.borderless)
        .popover(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Buffer hashtags").font(.headline)
                    Spacer()
                    Button("Done") { editing = false }
                }
                HStack {
                    TextField("Add hashtag", text: $draft).textFieldStyle(.roundedBorder)
                        .onSubmit { add() }
                    Button("Add") { add() }.disabled(newTag == nil)
                }
                if !draft.isEmpty && BufferHashtags.normalize(draft) == nil {
                    Text("Use letters, numbers, hyphens, or underscores.").font(.caption)
                }
                let available = BufferHashtags.all(in: notes)
                if !available.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(available, id: \.self) { tag in
                                HStack {
                                    Button {
                                        update(tags.contains(tag) ? tags.filter { $0 != tag } : tags + [tag])
                                    } label: {
                                        Label("#" + tag, systemImage: tags.contains(tag) ? "checkmark.square.fill" : "square")
                                    }
                                    .accessibilityValue(tags.contains(tag) ? "Added" : "Available")
                                    .accessibilityIdentifier("toggleTag." + tag)
                                    Spacer()
                                    Button {
                                        editing = false
                                        filter(tag)
                                    } label: { Image(systemName: "magnifyingglass") }
                                    .accessibilityLabel("Filter by #" + tag)
                                }
                            }
                        }
                    }.frame(height: min(CGFloat(available.count) * 34, 220))
                }
            }
            .buttonStyle(.borderless).padding().frame(width: 280)
        }
        .onChange(of: editing) { _, open in if !open { draft = "" } }
    }

    private var newTag: String? {
        guard let tag = BufferHashtags.normalize(draft), !tags.contains(tag) else { return nil }
        return tag
    }
    private func add() {
        guard let newTag else { return }
        update(tags + [newTag])
        draft = ""
    }
}

struct TagFilterSuggestions: View {
    @Binding var search: String
    let notes: [NoteBuffer]

    var body: some View {
        if let last = search.split(whereSeparator: \.isWhitespace).last,
           last.hasPrefix("#"), search.last?.isWhitespace == false {
            let prefix = last.dropFirst().lowercased()
            let suggestions = BufferHashtags.all(in: notes).filter { $0.hasPrefix(prefix) && $0 != prefix }
            if !suggestions.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(suggestions, id: \.self) { tag in
                            Button("#" + tag) { search = String(search.dropLast(last.count)) + "#" + tag + " " }
                        }
                    }
                }.scrollIndicators(.hidden).font(.caption).buttonStyle(.borderless)
            }
        }
    }
}

struct SidebarControls: View {
    @Binding var grouped: Bool
    @Binding var order: SidebarOrder

    var body: some View {
        HStack {
            Toggle("Group by Hashtag", isOn: $grouped)
            #if os(iOS)
            Spacer(minLength: 16)
            #else
            Spacer(minLength: 0)
            #endif
            Button {
                order.ascending.toggle()
            } label: {
                Image(systemName: order.ascending ? "arrow.up" : "arrow.down")
                    #if os(iOS)
                    .frame(width: 44, height: 44)
                    #else
                    .frame(minWidth: 24, minHeight: 24)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Sort direction")
            .accessibilityValue(order.ascending ? "Ascending" : "Descending")
            .help(order.ascending ? "Sort descending" : "Sort ascending")
        }
    }
}

struct TagSidebarSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    @State private var expanded = true

    var body: some View {
        #if os(macOS)
        DisclosureGroup(title, isExpanded: $expanded, content: content)
        #else
        Section(isExpanded: $expanded, content: content) { Text(title) }
        #endif
    }
}
