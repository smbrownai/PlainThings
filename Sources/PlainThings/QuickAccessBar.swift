import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers
import PlainThingsCore

extension UTType {
    static let quickAccessBuffer = UTType(exportedAs: "com.plainthings.mac.quick-access-buffer", conformingTo: .data)
}

/// Only a buffer ID travels during a reorder; text and conversation history never enter the drag payload.
struct QuickAccessDrag: Codable, Transferable, Sendable {
    let id: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .quickAccessBuffer)
    }
}

struct QuickAccessBar: View {
    @AppStorage("appearance") private var appearance = "System"
    @Environment(\.colorSchemeContrast) private var themeContrast
    private var colors: WorkspaceColors { WorkspaceColors(theme: .saved(appearance), highContrast: themeContrast == .increased) }
    @Bindable var model: AppModel
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(model.pinnedIDs, id: \.self) { id in
                    if let buffer = model.buffer(id) {
                        QuickAccessItem(model: model, buffer: buffer)
                    }
                }
                if model.pinnedIDs.isEmpty {
                    Text("Pin buffers here for quick access").font(.caption).foregroundStyle(colors.secondary).padding(.horizontal, 8)
                }
                Button { model.create() } label: { Image(systemName: "plus").frame(width: 32, height: 32) }
                    .buttonStyle(.plain).help("New buffer").accessibilityLabel("New buffer")
                    .dropDestination(for: QuickAccessDrag.self) { items, _ in
                        guard items.count == 1, let item = items.first else { return false }
                        return model.movePinnedToEnd(item.id)
                    }
            }.padding(.horizontal, 8).padding(.vertical, 6)
        }.foregroundStyle(colors.primary).frame(height: 44).background(Color(nsColor: colors.quickAccess)).clipped()
            .accessibilityLabel("Quick-access bar")
    }
}

private struct QuickAccessItem: View {
    @AppStorage("appearance") private var appearance = "System"
    private var colors: WorkspaceColors { WorkspaceColors(theme: .saved(appearance), highContrast: contrast == .increased) }
    @Bindable var model: AppModel
    let buffer: NoteBuffer
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var width: CGFloat = 1
    @State private var targeted = false
    var body: some View {
        HStack(spacing: 10) {
            Button(buffer.title) { model.select(buffer.id) }.buttonStyle(.plain).lineLimit(1)
            Button { model.unpin(buffer.id) } label: { Image(systemName: "pin.slash").font(.system(size: 11)) }
                .buttonStyle(.plain).help("Unpin from Quick Access")
                .accessibilityLabel("Unpin \(buffer.title) from Quick Access")
        }.padding(.horizontal, 14).frame(height: 32)
            .foregroundStyle(model.selectedID == buffer.id && contrast == .increased ? Color(nsColor: .alternateSelectedControlTextColor) : (model.selectedID == buffer.id ? colors.activeText : colors.primary))
            .background(model.selectedID == buffer.id ? Color(nsColor: contrast == .increased ? .selectedContentBackgroundColor : colors.pinSelection) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(targeted ? Color.accentColor : .clear, lineWidth: 1) }
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityValue(model.selectedID == buffer.id ? "Selected, pinned buffer" : "Pinned buffer")
            .contextMenu { BufferContextActions(model: model, buffer: buffer) }
            .draggable(QuickAccessDrag(id: buffer.id))
            .dropDestination(for: QuickAccessDrag.self) { items, location in
                guard items.count == 1, let item = items.first else { return false }
                return model.movePinned(item.id, relativeTo: buffer.id, after: location.x >= width / 2)
            } isTargeted: { targeted = $0 }
    }
}
