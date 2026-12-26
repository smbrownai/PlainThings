import Foundation
import PlainThingsCore

extension AppModel {
    enum SendContext: String {
        case none = "None"
        case selection = "Selection"
        case block = "Current Block"
        case current = "Current Buffer"

        func quotedText(in buffer: NoteBuffer, selection: NSRange, transform: Bool) throws -> String {
            let source = buffer.text as NSString
            let selected = TextRange.clamped(selection, length: source.length)
            let context: Self = transform ? (selected.length == 0 ? .current : .selection) : self
            switch context {
            case .none: return ""
            case .current: return buffer.text
            case .selection:
                guard selected.length > 0 else { throw PlainError("Select some text first, or choose another context.") }
                return source.substring(with: selected)
            case .block:
                let range = BufferBlocks.range(at: selected.location, length: source.length, breaks: buffer.blockBreaks ?? [])
                return source.substring(with: range)
            }
        }
    }
    enum ApplyAction: String, CaseIterable {
        case insert = "Insert at Captured Cursor"
        case selection = "Replace Captured Selection"
        case buffer = "Replace Entire Buffer"
        case append = "Append to Buffer"
        case newBlock = "Add as New Block"
        case newBuffer = "Create New Buffer"
    }
}

extension AppModel.ApplyAction {
    func isAvailable(for message: ChatMessage, in buffer: NoteBuffer) -> Bool {
        if self == .newBuffer { return true }
        guard let source = message.source else { return false }
        switch self {
        case .insert: return message.editTargets != nil || source.length == 0
        case .selection: return message.editTargets.map { $0.selection != nil } ?? (source.length > 0)
        case .buffer:
            return message.editTargets != nil || (source.location == 0 && source.length == buffer.text.utf16.count)
        case .append, .newBlock, .newBuffer: return true
        }
    }

    func edit(_ message: ChatMessage, source: SourceSnapshot, in buffer: NoteBuffer) throws -> (
        text: String, selection: NSRange, blockBreaks: [Int]
    ) {
        guard isAvailable(for: message, in: buffer) else {
            throw PlainError("This response has no matching captured edit target.")
        }
        let target: SourceSnapshot
        switch self {
        case .insert: target = message.editTargets?.insertion ?? source
        case .selection:
            target = message.editTargets?.selection ?? source
        case .buffer: target = message.editTargets?.wholeBuffer ?? source
        case .append, .newBlock: target = source
        case .newBuffer: return (message.text, NSRange(location: 0, length: 0), [])
        }
        let breaks = buffer.blockBreaks ?? []
        let end = buffer.text.utf16.count
        if self == .newBlock || self == .append {
            guard source.bufferID == buffer.id else { throw PlainError("Open the original buffer to apply this response.") }
            let separator = self == .newBlock || !buffer.text.isEmpty ? "\n" : ""
            let text = buffer.text + separator + message.text
            return (text, NSRange(location: text.utf16.count, length: 0), self == .newBlock ? breaks + [end] : breaks)
        }
        let range = NSRange(location: target.location, length: target.length)
        let text = try target.replacing(in: buffer, with: message.text)
        return (text, NSRange(location: target.location + message.text.utf16.count, length: 0),
                BufferBlocks.replacing(range, length: message.text.utf16.count, breaks: breaks))
    }
}
