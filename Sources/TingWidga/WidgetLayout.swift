import Foundation
import TingCore

/// Placement belongs to the catalog layout, independently from a block's data and view.
public struct WidgetLayout: Equatable, Sendable {
    public enum Direction: String, CaseIterable, Sendable { case right, left }
    public struct Notch: Equatable, Sendable {
        public let tieBreakDirection: Direction
        public let gap: Double

        public init(tieBreakDirection: Direction, gap: Double) {
            self.tieBreakDirection = tieBreakDirection
            self.gap = gap
        }
    }

    public struct Widget: Equatable, Sendable {
        public enum Target: Equatable, Sendable {
            case area(WidgetDefinition.Placement.Area), widget(String), block(String)
        }
        public let id: String
        public let target: Target
        public let point: WidgetDefinition.Placement.Anchor
        public let position: WidgetDefinition.Placement
        public let vertical: Bool
        public let gap: Double
        public let content: [String]
        public let launcha: Bool
        public let root: String
        public var parentID: String? {
            switch target {
            case .area: nil
            case .widget(let id): id
            case .block(let address): address.components(separatedBy: ":").first
            }
        }
    }

    /// Parents always precede their dependents.
    public let widgets: [Widget]
    public let notch: Notch

    /// Include disabled widgets. The catalog describes the whole layout.
    package var ownersByBlock: [String: [String]] {
        var owners: [String: [String]] = [:]
        for widget in widgets {
            for id in widget.content { owners[id, default: []].append(widget.id) }
        }
        return owners
    }

    public static func parse(_ yaml: String, blockIDs: Set<String>? = nil) throws -> Self {
        guard yaml.utf8.count <= MicroAppChecker.maxFileSize else {
            throw YAMLError(line: 1, message: MicroAppChecker.tooLargeMessage)
        }
        let root = Field(node: try YAMLSubset.parse(yaml.replacingOccurrences(of: "\r\n", with: "\n")), path: "layout")
        let document = try root.fields(["format", "widgets", "notch"])
        guard let format = document["format"] else { throw root.error("missing format") }
        guard try format.string() == "ting.widga.layer/1" else {
            throw format.error("expected ting.widga.layer/1")
        }
        guard let list = document["widgets"] else { throw root.error("missing widgets") }
        typealias Position = WidgetDefinition.Placement
        var fields: [String: [String: Field]] = [:]
        var contents: [String: [String]] = [:]
        var order: [String] = []
        for field in try list.list() {
            let f = try field.fields(["id", "relativeTo", "anchor", "offset", "content", "axis", "gap", "level", "launcha"])
            guard let id = try f["id"]?.string(), let ids = try f["content"]?.identifiers(),
                  !ids.isEmpty, f["relativeTo"] != nil, f["anchor"] != nil else {
                throw field.error("expected id, relativeTo, anchor and nonempty content")
            }
            try WidgetDefinition.validateID(id, error: field.error)
            guard fields[id] == nil else { throw field.error("duplicate widget \(id)") }
            var seen = Set<String>()
            for item in ids {
                if let blockIDs, !blockIDs.contains(item) { throw field.error("unknown block \(item)") }
                guard seen.insert(item).inserted else {
                    throw field.error("duplicate block \(item) in widget \(id)")
                }
            }
            fields[id] = f
            contents[id] = ids
            order.append(id)
        }

        var resolved: [String: Widget] = [:]
        var sorted: [Widget] = []
        var depths: [String: Int] = [:]
        func resolve(_ id: String, parts: [String]) throws {
            guard let f = fields[id], let address = f["relativeTo"], let own = f["anchor"], let ids = contents[id]
            else { throw list.error("unknown widget \(id)") }
            let target: Widget.Target
            let parent: Widget?
            let area: Position.Area
            let start: Int
            if let space = Position.Area(rawValue: parts[0]) {
                target = .area(space)
                area = space
                parent = nil
                start = 1
            } else {
                guard parts.count >= 3, parts[0] == "widget" else {
                    throw address.error("expected screen, visibleFrame or widget:id followed by a point")
                }
                let owner = parts[1]
                guard let content = contents[owner] else { throw address.error("unknown widget \(owner)") }
                if WidgaSettings.pointWords.contains(parts[2]) {
                    target = .widget(owner)
                    start = 2
                } else {
                    guard content.contains(parts[2]) else {
                        throw address.error("unknown block \(parts[2]) in \(owner)")
                    }
                    target = .block("\(owner):\(parts[2])")
                    start = 3
                }
                guard let dependency = resolved[owner] else { throw address.error("unknown widget \(owner)") }
                parent = dependency
                area = dependency.position.area
            }
            let depth = (parent.flatMap { depths[$0.id] } ?? 0) + 1
            guard depth <= 128 else { throw address.error("nesting beyond 128 widgets") }
            depths[id] = depth
            guard let point = Position.Anchor(point: parts.dropFirst(start).joined(separator: ":")) else {
                throw address.error("invalid target point")
            }
            guard let anchor = try Position.Anchor(point: own.string()) else { throw own.error("invalid anchor") }
            let axis = try f["axis"]?.string() ?? "horizontal"
            guard ["horizontal", "vertical"].contains(axis) else { throw f["axis"]!.error("invalid axis") }
            let (dx, dy) = try f["offset"]?.offset() ?? (0, 0)
            let level = try f["level"]?.choice(Position.Level.self) ?? parent?.position.level ?? .floating
            let placement = try Widget(id: id, target: target, point: point,
                position: .init(area: area, level: level, anchor: anchor, dx: dx, dy: dy),
                vertical: axis == "vertical", gap: f["gap"]?.number() ?? 0, content: ids,
                launcha: f["launcha"]?.boolean() ?? false, root: parent?.root ?? id)
            resolved[id] = placement
            sorted.append(placement)
        }
        // Follow forward references iteratively, then resolve parents first.
        for id in order where resolved[id] == nil {
            var chain: [(String, [String])] = []
            var visiting = Set<String>()
            var current = id
            while resolved[current] == nil, let address = fields[current]?["relativeTo"] {
                guard visiting.insert(current).inserted, chain.count < 128 else {
                    throw address.error("cyclic reference or nesting beyond 128 widgets")
                }
                let parts = try address.string().components(separatedBy: ":")
                chain.append((current, parts))
                guard parts.count >= 3, parts[0] == "widget" else { break }
                current = parts[1]
            }
            for (name, parts) in chain.reversed() { try resolve(name, parts: parts) }
        }
        let options = try document["notch"]?.fields("gap", "tieBreakDirection") ?? [:]
        let notch = try Notch(tieBreakDirection: options["tieBreakDirection"]?.choice(Direction.self) ?? .right,
                              gap: options["gap"]?.number() ?? 8)
        return Self(widgets: sorted, notch: notch)
    }
}

extension WidgetDefinition.Placement.Anchor {
    public init?(point: String) {
        let parts = point.components(separatedBy: ":")
        guard parts.count <= 2, !parts.contains("") else { return nil }
        let pair = parts.count == 1 ? parts + ["center"] : parts
        switch pair.sorted() {
        case ["center", "center"]: self = .center
        case ["center", "top"]: self = .topCenter
        case ["bottom", "center"]: self = .bottomCenter
        case ["center", "left"]: self = .centerLeft
        case ["center", "right"]: self = .centerRight
        case ["left", "top"]: self = .topLeft
        case ["right", "top"]: self = .topRight
        case ["bottom", "left"]: self = .bottomLeft
        case ["bottom", "right"]: self = .bottomRight
        default: return nil
        }
    }

    public var pointName: String {
        switch self {
        case .center: "center"
        case .topCenter: "top"
        case .bottomCenter: "bottom"
        case .centerLeft: "left"
        case .centerRight: "right"
        case .topLeft: "top:left"
        case .topRight: "top:right"
        case .bottomLeft: "bottom:left"
        case .bottomRight: "bottom:right"
        }
    }
}

extension WidgetLayout {
    /// Resolve once per change. A repeated block runs while any enabled widget uses it.
    public struct Selection {
        public private(set) var widgets = Set<String>()
        public private(set) var blocks = Set<String>()
        public private(set) var visible = Set<String>()

        public init(_ layer: [Widget], disabled: Set<String>, hidden: Set<String> = []) {
            for widget in layer where !disabled.contains(widget.id) {
                if let parent = widget.parentID, !widgets.contains(parent) { continue }
                widgets.insert(widget.id)
                blocks.formUnion(widget.content)
                guard !hidden.contains(WidgaSettings.allWidgets), !hidden.contains(widget.id) else { continue }
                if let parent = widget.parentID, !visible.contains(parent) { continue }
                visible.insert(widget.id)
            }
        }
    }

    /// Hidden widgets stay searchable so Launcha can restore them.
    public func launchaIDs(disabled: Set<String>) -> [String] {
        let enabled = Selection(widgets, disabled: disabled).widgets
        return widgets.compactMap { $0.launcha && enabled.contains($0.id) ? $0.id : nil }
    }

    public var outline: [(widget: Widget, depth: Int)] {
        let children = Dictionary(grouping: widgets, by: \.parentID)
        var rows: [(Widget, Int)] = []
        func visit(_ parent: String?, depth: Int) {
            for widget in children[parent] ?? [] {
                rows.append((widget, depth))
                visit(widget.id, depth: depth + 1)
            }
        }
        visit(nil, depth: 0)
        return rows
    }
}

private extension Field {
    func boolean() throws -> Bool {
        guard case .scalar(let scalar) = node, scalar.style == .plain, let value = Bool(scalar.value)
        else { throw error("expected true or false") }
        return value
    }

    func identifiers() throws -> [String] {
        try list().map { field in
            let id = try field.string()
            try WidgetDefinition.validateID(id, error: field.error)
            return id
        }
    }

    func offset() throws -> (Double, Double) {
        let pair = try list()
        guard pair.count == 2 else { throw error("expected [dx, dy]") }
        return try (pair[0].number(min: -.greatestFiniteMagnitude), pair[1].number(min: -.greatestFiniteMagnitude))
    }
}
