import SwiftUI
import BobukUI
import TingCore
import TingWidga

struct WidgaOutline: View {
    let catalog: WidgetCatalog
    let openMicroApp: (String) -> Void
    @Environment(AppModel.self) private var model

    @State private var showBlocks = true

    var body: some View {
        let entries = Dictionary(uniqueKeysWithValues: catalog.entries.compactMap { entry in
            entry.id.map { ($0, entry) }
        })
        let active = WidgetLayout.Selection(catalog.layout?.widgets ?? [], disabled: Set(model.config.widga.disabled),
                                            hidden: model.hiddenWidgetIDs)
        if let layer = catalog.layout, let yaml = catalog.layoutYAML, !layer.widgets.isEmpty {
            Text("Widgets").font(.headline)
            ForEach(layer.outline, id: \.widget.id) { row in
                let widget = row.widget
                let enabled = active.widgets.contains(widget.id)
                WidgaWidgetRow(widget: widget, yaml: yaml, folder: catalog.folder, entries: entries,
                               enabled: enabled, parentEnabled: widget.parentID.map(active.widgets.contains) ?? true)
                    .padding(.leading, CGFloat(min(row.depth, 8)) * 16)
            }
        } else if catalog.layoutIssue == nil {
            Text("No widgets. Define widgets in layout.yaml.").font(.caption).foregroundStyle(.secondary)
        }
        DisclosureGroup("Blocks (\(catalog.entries.count))", isExpanded: $showBlocks) {
            if catalog.entries.isEmpty {
                Text("No blocks. Add one .yaml file per block.").font(.caption).foregroundStyle(.secondary)
            } else {
                WidgaBlockTable(catalog: catalog, active: active, openMicroApp: openMicroApp)
            }
        }
    }
}

private struct WidgaWidgetRow: View {
    let widget: WidgetLayout.Widget
    let yaml: String
    let folder: URL
    let entries: [String: WidgetCatalog.Entry]
    let enabled: Bool
    let parentEnabled: Bool
    @Environment(AppModel.self) private var model
    @State private var draft: ContentDraft?

    var body: some View {
        HStack(spacing: 12) {
            if widget.parentID != nil {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(widget.id).fontWeight(.medium).lineLimit(1).help(widget.id)
                let content = widget.content.joined(separator: " · ")
                Text(verbatim: content)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).help(content)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(enabled ? 1 : 0.55)
            Button("Edit Content…", systemImage: "pencil") {
                draft = ContentDraft(original: yaml, selected: widget.content)
            }
            .buttonStyle(.borderless).labelStyle(.iconOnly)
            .help("Edit Content…")
            Toggle("", isOn: Binding(get: { model.config.widga.isEnabled(widget.id) },
                                     set: { model.setWidgetEnabled($0, id: widget.id) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .disabled(!parentEnabled).accessibilityLabel("Enable widget \(widget.id)")
                .help(parentEnabled ? "Enable widget and its branch" : "Enable the parent widget first")
        }
        .sheet(item: $draft) { draft in
            WidgaContentEditor(widget: widget, original: draft.original, folder: folder,
                               entries: entries, selected: draft.selected)
        }
    }
}

private struct WidgaBlockTable: View {
    let catalog: WidgetCatalog
    let active: WidgetLayout.Selection
    let openMicroApp: (String) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                ForEach(["Block", "File", "Source", "Status", "Errors", "Used by"], id: \.self) { title in
                    MonoLabel(title, size: 9, weight: .regular, tracking: 1).foregroundStyle(.secondary)
                }
            }
            ForEach(catalog.entries, id: \.file) { entry in
                let owners = entry.owners
                let row = WidgaRow(entry, model: model, selection: active)
                GridRow {
                    Text(entry.id ?? "—").lineLimit(1).help(entry.id ?? entry.file)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(entry.file).font(.system(size: 11, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle).help(entry.file)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Group {
                        if let source = entry.definition?.source {
                            if source.system != nil {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Built-in").foregroundStyle(.secondary)
                                    Text(source.isClock ? "Clock" : "Dock badges")
                                }
                                .help(source.bundleID ?? "Local time")
                            } else {
                                Button { openMicroApp(source.micro) } label: {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("Micro-app").foregroundStyle(.secondary)
                                        HStack(spacing: 4) {
                                            Text(source.micro)
                                            Image(systemName: "arrow.right.circle")
                                        }
                                        .foregroundStyle(Color.tingAmber)
                                    }
                                }
                                .buttonStyle(.plain)
                                .help("Open \(source.micro) in Micro-apps · \(source.modeTitle)")
                            }
                        } else {
                            Text("—").foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 4) {
                        Label(row.status.title, systemImage: row.status.icon)
                            .foregroundStyle(row.status.warning ? Color.tingAmber : Color.secondary)
                            .help(row.detail)
                            .accessibilityHint(row.detail)
                        if row.canRetry, let id = entry.id {
                            Button { model.retryWidget(id) } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.borderless)
                            .help("Retry")
                            .accessibilityLabel("Retry \(id)")
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    if let id = entry.id {
                        Toggle("", isOn: Binding(
                            get: { !model.config.widga.isFailureSuppressed(id) },
                            set: { model.setWidgetFailureSuppressed(!$0, id: id) }
                        ))
                        .labelsHidden().toggleStyle(.checkbox)
                        .accessibilityLabel("Show failure mark for \(id)")
                        .help("Show failure marks for \(id) in every widget")
                        .gridColumnAlignment(.center)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                    Text(owners.isEmpty ? "—" : owners.joined(separator: "\n"))
                        .lineLimit(nil).truncationMode(.middle).help(owners.joined(separator: ", "))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ContentDraft: Identifiable {
    let id = UUID()
    let original: String
    let selected: [String]
}

private struct WidgaContentEditor: View {
    let widget: WidgetLayout.Widget
    let original: String
    let folder: URL
    let entries: [String: WidgetCatalog.Entry]
    @State var selected: [String]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit Content · \(widget.id)").font(.headline)
            HStack(alignment: .top, spacing: 16) {
                column("Available", ids: entries.keys.sorted().filter { !selected.contains($0) }, chosen: false)
                column("Selected", ids: selected, chosen: true)
            }
            if let error { Text(error).font(.caption).foregroundStyle(Color.tingAmber) }
            HStack {
                Text("Select at least one block.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.disabled(selected.isEmpty).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 580)
        .disabled(saving).interactiveDismissDisabled(saving)
    }

    private func column(_ title: String, ids: [String], chosen: Bool) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.subheadline.bold())
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(ids, id: \.self) { id in
                        HStack(spacing: 8) {
                            Text(id).lineLimit(1).help(id)
                            Spacer()
                            if chosen, let i = selected.firstIndex(of: id) {
                                Button("Move up", systemImage: "chevron.up") { selected.swapAt(i, i - 1) }
                                    .disabled(i == 0)
                                Button("Move down", systemImage: "chevron.down") { selected.swapAt(i, i + 1) }
                                    .disabled(i + 1 == selected.count)
                                Button("Remove", systemImage: "minus.circle") { selected.removeAll { $0 == id } }
                            } else {
                                Button("Add", systemImage: "plus.circle") { selected.append(id) }
                            }
                        }
                        .buttonStyle(.borderless).labelStyle(.iconOnly)
                    }
                }.padding(10)
            }
            .frame(maxWidth: .infinity).frame(height: 230)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        Task { [original, selected, id = widget.id, url = folder.appendingPathComponent("layout.yaml")] in
            defer { saving = false }
            do {
                let updated = try await WidgetLayoutEditor.edit(original, at: url) {
                    try WidgetLayoutEditor.settingContent(in: $0, widgetID: id, content: selected)
                }
                if updated != original { model.reloadWidgaCatalog(retryBuilds: false) }
                dismiss()
            } catch { self.error = String(describing: error) }
        }
    }
}
