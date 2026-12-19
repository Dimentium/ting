// Edit Sets… / Edit Palettes…: a table of named sets, +/− under it, Restore Defaults. Done saves, Cancel discards.
import SwiftUI

struct PoppaSetRow: Identifiable, Equatable {
    let id = UUID()
    /// The name when the sheet opened, so a rename can carry the selection along.
    var original: String?
    var name: String
    var content: String
}

struct PoppaSetsSheet: View {
    let title: String
    let contentTitle: String
    let prompt: String
    let defaults: [PoppaSetRow]
    /// Draws a row's content after its text, such as color swatches.
    var preview: ((String) -> AnyView)?
    let done: ([PoppaSetRow]) -> Void
    @State var rows: [PoppaSetRow]
    @State private var selection: PoppaSetRow.ID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.headline).padding(.bottom, 10)
            Table($rows, selection: $selection) {
                TableColumn("Name") { $row in
                    TextField("Name", text: $row.name).labelsHidden()
                }
                .width(min: 110, ideal: 140, max: 200)
                TableColumn(contentTitle) { $row in
                    HStack {
                        TextField(contentTitle, text: $row.content, prompt: Text(prompt)).labelsHidden()
                        if let preview { preview(row.content) }
                    }
                }
            }
            .frame(minHeight: 260)
            HStack(spacing: 0) {
                Button(action: add) { Image(systemName: "plus").frame(width: 22, height: 18) }
                    .accessibilityLabel("Add")
                Divider().frame(height: 16)
                Button(action: remove) { Image(systemName: "minus").frame(width: 22, height: 18) }
                    .accessibilityLabel("Remove")
                    .disabled(selection == nil)
            }
            .buttonStyle(.borderless)
            .padding(.top, 4)
            HStack {
                Button("Restore Defaults") { rows = defaults }
                    .help("Brings back the built-in sets; your own and your edits go")
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") {
                    done(rows)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 14)
        }
        .padding(18)
        .frame(width: 560, height: 420)
    }

    /// A copy of the selected row, or an empty one, named to stand apart.
    private func add() {
        let source = rows.first { $0.id == selection }
        var n = rows.count + 1
        while rows.contains(where: { $0.name == "New \(n)" }) { n += 1 }
        let row = PoppaSetRow(original: nil, name: source.map { "\($0.name) copy" } ?? "New \(n)",
                                 content: source?.content ?? "")
        let index = rows.firstIndex { $0.id == selection }.map { $0 + 1 } ?? rows.endIndex
        rows.insert(row, at: index)
        selection = row.id
    }

    private func remove() {
        guard let index = rows.firstIndex(where: { $0.id == selection }) else { return }
        rows.remove(at: index)
        selection = rows.indices.contains(index) ? rows[index].id : rows.last?.id
    }
}
