import Foundation
import TingCore

/// A comment-preserving, narrow edit to one existing layout position.
public enum WidgetLayoutEditor {
    public struct Target: Equatable, Sendable {
        let id: String
        let area: WidgetDefinition.Placement.Area

        public init(_ id: String, _ area: WidgetDefinition.Placement.Area) {
            self.id = id
            self.area = area
        }
    }

    /// Picks the anchor with the closest zero-offset origin, then computes its offsets.
    public static func nearestPlacement(to frame: CGRect, screen: CGRect, visible: CGRect,
                                        basedOn placement: WidgetDefinition.Placement) -> WidgetDefinition.Placement {
        let bounds = placement.area == .screen ? screen : visible
        let preferred = placement.anchor
        let candidates = WidgetDefinition.Placement.Anchor.allCases.map { anchor in
            let x: CGFloat
            switch anchor {
            case .topLeft, .centerLeft, .bottomLeft: x = bounds.minX
            case .topCenter, .center, .bottomCenter: x = bounds.midX - frame.width / 2
            case .topRight, .centerRight, .bottomRight: x = bounds.maxX - frame.width
            }
            let y: CGFloat
            switch anchor {
            case .topLeft, .topCenter, .topRight: y = bounds.maxY - frame.height
            case .centerLeft, .center, .centerRight: y = bounds.midY - frame.height / 2
            case .bottomLeft, .bottomCenter, .bottomRight: y = bounds.minY
            }
            let dx = frame.minX - x
            let dy = y - frame.minY
            let distance = dx * dx + dy * dy
            return (anchor: anchor, dx: dx, dy: dy, distance: distance, preferred: anchor == preferred)
        }
        let chosen = candidates.min { lhs, rhs in
            if lhs.distance == rhs.distance { return lhs.preferred && !rhs.preferred }
            return lhs.distance < rhs.distance
        }
        guard let chosen else { return placement }
        return WidgetDefinition.Placement(area: placement.area, level: placement.level,
            anchor: chosen.anchor, dx: chosen.dx.rounded(), dy: chosen.dy.rounded())
    }

    /// Updates only `anchor` and `offset`, preserving all other layout text and comments.
    public static func settingPosition(in yaml: String, target: Target,
                                       anchor: WidgetDefinition.Placement.Anchor,
                                       dx: Double, dy: Double) throws -> String {
        guard dx.isFinite, dy.isFinite else { throw YAMLError(line: 1, message: "layout position must be finite") }
        _ = try WidgetLayout.parse(yaml)
        let newline = yaml.contains("\r\n") ? "\r\n" : "\n"
        var lines = yaml.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let fields = try entry(in: yaml, widgetID: target.id)
        guard let first = fields.first, let id = fields.first(where: { $0.key == "id" }) else {
            throw YAMLError(line: 1, message: "Missing widget id")
        }
        let firstLine = lines[first.keyLine - 1]
        let indent = String(repeating: " ", count: firstLine.prefix { $0 == " " || $0 == "-" }.count)
        guard let x = Int(exactly: dx.rounded()), let y = Int(exactly: dy.rounded()) else {
            throw YAMLError(line: id.keyLine, message: "layout position is out of range")
        }
        var additions: [String] = []
        let changes = [("anchor", anchor.pointName), ("offset", "[\(x), \(y)]"),
                       ("relativeTo", "\(target.area.rawValue):\(anchor.pointName)")]
        for (key, value) in changes {
            guard let field = fields.first(where: { $0.key == key }) else {
                additions.append("\(indent)\(key): \(value)")
                continue
            }
            let index = field.keyLine - 1
            let line = lines[index]
            guard let colon = line.firstIndex(of: ":"),
                  field.key != "offset" || line[line.index(after: colon)...].drop(while: { $0 == " " }).first == "[" else {
                throw YAMLError(line: field.keyLine, message: "Drag Widgets supports inline offset: [dx, dy]")
            }
            let comment = commentStart(in: line).map { " " + line[$0...] } ?? ""
            let prefix = line.prefix { $0 == " " || $0 == "-" }
            lines[index] = "\(prefix)\(key): \(value)\(comment)"
        }
        lines.insert(contentsOf: additions, at: id.keyLine)
        let updated = lines.joined(separator: newline)
        _ = try WidgetLayout.parse(updated)
        return updated
    }

    private static func commentStart(in line: String) -> String.Index? {
        line.firstIndex(of: "#")
    }

    private static func entry(in yaml: String, widgetID: String) throws -> [YAMLEntry] {
        guard case .mapping(let root, _) = try YAMLSubset.parse(yaml.replacingOccurrences(of: "\r\n", with: "\n")),
              case .sequence(let items, _)? = root.first(where: { $0.key == "widgets" })?.value,
              let fields = items.compactMap({ node -> [YAMLEntry]? in
                  guard case .mapping(let entries, _) = node,
                        case .scalar(let id)? = entries.first(where: { $0.key == "id" })?.value,
                        id.value == widgetID else { return nil }
                  return entries
              }).first else {
            throw YAMLError(line: 1, message: "layout entry \(widgetID) was not found")
        }
        return fields
    }

    /// YAML validation and file coordination can both block the UI.
    public static func edit(_ original: String, at url: URL,
                            transform: @escaping @Sendable (String) throws -> String) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let updated = try transform(original)
            if updated != original { try save(updated, replacing: original, at: url) }
            return updated
        }.value
    }

    public static func save(_ updated: String, replacing original: String, at url: URL) throws {
        let expected = Data(original.utf8)
        let replacement = Data(updated.utf8)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var writeError: Error?
        coordinator.coordinate(writingItemAt: url.resolvingSymlinksInPath(), options: .forReplacing, error: &coordinationError) { coordinatedURL in
            do {
                guard url.resolvingSymlinksInPath() == coordinatedURL, try Data(WidgetCatalog.readFile(coordinatedURL).utf8) == expected else {
                    throw YAMLError(line: 1, message: "layout.yaml changed during editing. Reload Widga, then try again.")
                }
                try replacement.write(to: coordinatedURL, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }

    public static func settingContent(in yaml: String, widgetID: String, content: [String]) throws -> String {
        let layout = try WidgetLayout.parse(yaml)
        let fields = try entry(in: yaml, widgetID: widgetID)
        guard let field = fields.first(where: { $0.key == "content" }),
              case .sequence(let nodes, _) = field.value,
              let widget = layout.widgets.first(where: { $0.id == widgetID }) else {
            throw YAMLError(line: 1, message: "Missing content")
        }
        guard !content.isEmpty, content.allSatisfy({ MicroAppChecker.isKebabCase($0) }) else {
            throw YAMLError(line: field.keyLine, message: "Select at least one valid block.")
        }
        if content == widget.content { return yaml }
        for child in layout.widgets where child.parentID == widgetID {
            if case .block(let address) = child.target, let block = address.split(separator: ":").last,
               !content.contains(String(block)) {
                throw YAMLError(line: field.keyLine, message: "\(child.id) is anchored to \(block). Change its anchor first.")
            }
        }
        let newline = yaml.contains("\r\n") ? "\r\n" : "\n"
        var lines = yaml.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let index = field.keyLine - 1
        let line = lines[index]
        if nodes.first?.line == field.keyLine {
            guard let start = line.firstIndex(of: "["), let end = line[start...].firstIndex(of: "]") else {
                throw YAMLError(line: field.keyLine, message: "Expected inline content")
            }
            lines[index].replaceSubrange(start...end, with: "[" + content.joined(separator: ", ") + "]")
        } else {
            // Keep comments with their block when reordering a multiline list.
            let indexes = nodes.map { $0.line - 1 }
            guard let first = indexes.first else { throw YAMLError(line: field.keyLine, message: "Empty content") }
            let prefix = String(lines[first].prefix { $0 == " " })
            var existing: [String: String] = [:]
            for (id, i) in zip(widget.content, indexes) {
                guard lines[i].hasPrefix(prefix + "- ") else {
                    throw YAMLError(line: i + 1, message: "Expected a list of block IDs")
                }
                existing[id] = lines[i]
            }
            // Standalone comments and blank lines keep their slots between rows.
            let selected = content.map { existing[$0] ?? prefix + "- " + $0 }
            for (i, row) in zip(indexes, selected) { lines[i] = row }
            for i in indexes.dropFirst(selected.count).reversed() { lines.remove(at: i) }
            if let last = indexes.last, selected.count > indexes.count {
                lines.insert(contentsOf: selected.dropFirst(indexes.count), at: last + 1)
            }
        }
        let result = lines.joined(separator: newline)
        _ = try WidgetLayout.parse(result)
        return result
    }
}
