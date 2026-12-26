import SwiftUI
import PlainThingsCore

struct BufferContextActions: View {
    var model: AppModel
    let buffer: NoteBuffer
    var body: some View {
        Button("Rename…") { model.requestRename(buffer.id) }
        Button("Duplicate") { model.duplicateBuffer(buffer.id) }
        Divider()
        if model.isPinned(buffer.id) {
            Button("Unpin from Quick Access") { model.unpin(buffer.id) }
            Button("Move Left in Quick Access") { model.shiftPin(buffer.id, by: -1) }
                .disabled(!model.canShiftPin(buffer.id, by: -1))
            Button("Move Right in Quick Access") { model.shiftPin(buffer.id, by: 1) }
                .disabled(!model.canShiftPin(buffer.id, by: 1))
        } else {
            Button("Pin to Quick Access") { model.pin(buffer.id) }
        }
        Divider()
        Button("Version History…") { model.openVersions(buffer.id) }.disabled(!model.versionState.exists)
        Button("Save Version…") { model.openVersions(buffer.id, save: true) }.disabled(!model.versionState.settings.enabled)
        Divider()
        Button("Delete…", role: .destructive) { model.requestDelete(buffer.id) }
    }
}
