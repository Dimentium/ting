import Foundation
import TingCore
import TingRuntime
import TingWidga

/// Resolve every explicit input before starting any program. A widget edit
/// cannot grant permission to execute a different program in this session.
struct WidgetSession {
    struct Entry {
        let widget: WidgetDefinition
        let live: WidgetMicroSource?
        let approvalHash: String

        var id: String { widget.id }
        var source: WidgetDefinition.Source { widget.source }
    }

    let entries: [Entry]
    let disabledIDs: Set<String>
    let suppressedFailureIDs: Set<String>
    let layer: WidgetLayout
    let layoutURL: URL
    let layoutYAML: String

    /// The offline checker and resident resolve the same files and library hashes.
    static func programs(in folder: URL, maxTimeout: Int = MicroAppChecker.maxTimeLimit) throws
        -> [String: (app: MicroApp, hash: String)] {
        let libraries = MicroAppLibraries.read(folder: folder.appendingPathComponent(MicroAppLibraries.folderName))
        let files = try MicroAppFiles.readFiles(in: folder, libraries: libraries, maxTimeLimit: maxTimeout)
        let catalog = MicroAppCatalog.build(hashed: files)
        return Dictionary(uniqueKeysWithValues: catalog.entries.compactMap { entry in
            entry.app.map { ($0.id, ($0, entry.contentHash)) }
        })
    }

    init(folder: URL, micro: URL, maxTimeout: Int, disabledIDs: Set<String> = [],
         suppressedFailureIDs: Set<String> = []) throws {
        // System-only catalogs never need the micro-app folder. Resolve it once
        // on the first reference and execute from that same checked snapshot.
        lazy var apps = Result { try Self.programs(in: micro, maxTimeout: maxTimeout) }
        var folderError: String?
        layoutURL = folder.appendingPathComponent("layout.yaml")
        let widgetCatalog = WidgetCatalog.load(folder: folder) { id in
            do { return try apps.get()[id] != nil }
            catch {
                let message = "Cannot read micro-app folder \(micro.path): \(error.localizedDescription)"
                folderError = message
                throw YAMLError(line: 1, message: message)
            }
        }
        if let folderError { NSLog("%@", folderError) }
        if let issue = widgetCatalog.folderIssue { throw WidgetError(issue.message) }
        guard let layout = widgetCatalog.layout, let yaml = widgetCatalog.layoutYAML else {
            if let issue = widgetCatalog.layoutIssue { throw WidgetError("layout.yaml:\(issue.line ?? 1): \(issue.message)") }
            throw WidgetError("No valid layout.yaml in \(folder.path)")
        }
        layer = layout
        layoutYAML = yaml
        self.disabledIDs = disabledIDs
        self.suppressedFailureIDs = suppressedFailureIDs
        entries = widgetCatalog.entries.compactMap { entry in
            guard entry.isPlaced, let widget = entry.definition else { return nil }
            let source = widget.source
            if source.system != nil {
                return Entry(widget: widget, live: nil, approvalHash: "")
            }
            guard case .success(let programs) = apps, let (app, hash) = programs[source.micro] else { return nil }
            do {
                let live = try WidgetMicroSource(source: source, app: app)
                return Entry(widget: widget, live: live, approvalHash: hash)
            } catch {
                FileHandle.standardError.write(Data("\(entry.file): \(error)\n".utf8))
                return nil
            }
        }
    }
}
