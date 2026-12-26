import PlainThingsCore
import SwiftUI

struct TablePreview: View {
    let note: NoteBuffer
    let delimiter: UInt8
    @State private var rowPage = 0
    @State private var columnPage = 0
    @State private var result: Result<DelimitedTable, Error>?

    private struct Request: Equatable {
        let revision: Int
        let delimiter: UInt8
        let rowPage: Int
        let columnPage: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch result {
            case .success(let table) where table.rowCount > 0:
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(table.rows.indices, id: \.self) { index in
                            HStack(alignment: .top, spacing: 0) {
                                Text("\(rowPage * DelimitedTable.rowsPerPage + index + 1)")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    .frame(width: 46, alignment: .trailing).padding(6)
                                let row = table.rows[index]
                                let remaining = max(0, table.columnCount - columnPage * DelimitedTable.columnsPerPage)
                                ForEach(0..<min(remaining, DelimitedTable.columnsPerPage), id: \.self) { column in
                                    Text(verbatim: column < row.count ? row[column] : "")
                                        .textSelection(.enabled)
                                        .frame(width: 140, alignment: .leading).padding(6)
                                        .overlay(alignment: .leading) { Divider() }
                                }
                            }
                            Divider()
                        }
                    }
                }
                .accessibilityIdentifier("tablePreview")
                if table.rowCount > DelimitedTable.rowsPerPage {
                    pager("Rows", page: $rowPage, size: DelimitedTable.rowsPerPage, total: table.rowCount)
                }
                if table.columnCount > DelimitedTable.columnsPerPage {
                    pager("Columns", page: $columnPage, size: DelimitedTable.columnsPerPage, total: table.columnCount)
                }
            case .success:
                Text("Empty table").foregroundStyle(.secondary)
            case .failure(let error):
                Text(error.localizedDescription).foregroundStyle(.secondary)
            case nil:
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(8)
        .task(id: Request(revision: note.contentRevision, delimiter: delimiter, rowPage: rowPage, columnPage: columnPage)) {
            let source = note.text, delimiter = delimiter, row = rowPage, column = columnPage
            let worker = Task.detached(priority: .userInitiated) {
                try DelimitedTable(source, delimiter: delimiter, rowPage: row, columnPage: column)
            }
            let next = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            if case .success(let table) = next {
                let lastRow = max(0, table.rowCount - 1) / DelimitedTable.rowsPerPage
                let lastColumn = max(0, table.columnCount - 1) / DelimitedTable.columnsPerPage
                if row > lastRow || column > lastColumn {
                    rowPage = min(row, lastRow)
                    columnPage = min(column, lastColumn)
                    return
                }
            }
            result = next
        }
    }

    private func pager(_ title: String, page: Binding<Int>, size: Int, total: Int) -> some View {
        let first = page.wrappedValue * size
        return HStack {
            Text("\(title) \(first + 1)–\(min(first + size, total)) of \(total)").font(.caption)
            Spacer()
            Button { page.wrappedValue -= 1 } label: { Image(systemName: "chevron.left") }
                .disabled(first == 0).accessibilityLabel("Previous " + title.lowercased())
            Button { page.wrappedValue += 1 } label: { Image(systemName: "chevron.right") }
                .disabled(first + size >= total).accessibilityLabel("Next " + title.lowercased())
        }
    }
}
