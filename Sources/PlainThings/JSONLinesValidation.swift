import PlainThingsCore
import SwiftUI

struct JSONLinesValidation: View {
    let note: NoteBuffer
    @State private var validation: JSONFormatter.LineValidation?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let validation {
                if validation.count == 0 {
                    Text("No records to validate")
                } else if validation.invalidLines.isEmpty {
                    Text("All records valid (\(validation.count))")
                } else {
                    Text("Invalid records: \(validation.invalidLines.count) of \(validation.count)")
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(Array(validation.invalidLines.rangeView), id: \.self) { range in
                                if range.count == 1 { Text("Line \(range.lowerBound)") }
                                else { Text("Lines \(range.lowerBound)–\(range.upperBound - 1)") }
                            }
                        }
                    }
                }
            } else { ProgressView() }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: note.contentRevision) {
            validation = nil
            let source = note.text
            let worker = Task.detached { try JSONFormatter.validateLines(source) }
            let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            if !Task.isCancelled { validation = try? result.get() }
        }
    }
}
