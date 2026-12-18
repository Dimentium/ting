import Foundation
import TingCore

/// A path into Ting's YAML tree. Retain the source line for diagnostics.
struct Field {
    let node: YAMLNode
    let path: String

    func error(_ message: String) -> YAMLError {
        YAMLError(line: node.line, message: "\(path): \(message)")
    }

    func fields(_ allowed: String...) throws -> [String: Field] {
        try fields(allowed)
    }

    func fields(_ allowed: [String]) throws -> [String: Field] {
        guard case .mapping(let entries, _) = node else { throw error("expected a mapping") }
        var result: [String: Field] = [:]
        for entry in entries {
            let child = "\(path).\(entry.key)"
            guard allowed.contains(entry.key) else {
                throw YAMLError(line: entry.keyLine, message: "\(child): unknown key")
            }
            result[entry.key] = Field(node: entry.value, path: child)
        }
        return result
    }

    func list() throws -> [Field] {
        guard case .sequence(let nodes, _) = node else { throw error("expected a list") }
        return nodes.enumerated().map { Field(node: $1, path: "\(path)[\($0)]") }
    }

    func string() throws -> String {
        guard case .scalar(let scalar) = node, !scalar.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw error("expected a non-empty scalar") }
        return scalar.value
    }

    func template() throws -> WidgetTemplate {
        do { return try WidgetTemplate(string()) }
        catch let issue as WidgetError { throw error(issue.description) }
    }

    func identifier() throws -> String {
        let id = try string()
        guard MicroAppChecker.isKebabCase(id) else { throw error("expected a kebab-case id") }
        return id
    }

    func choice<T: RawRepresentable & CaseIterable>(_ type: T.Type) throws -> T where T.RawValue == String {
        guard let value = try T(rawValue: string()) else {
            throw error("expected one of " + T.allCases.map(\.rawValue).joined(separator: ", "))
        }
        return value
    }

    func number(min: Double = 0, max: Double = .greatestFiniteMagnitude) throws -> Double {
        guard let n = try Double(string()), n.isFinite, n >= min, n <= max else {
            throw error("expected a number in range")
        }
        return n
    }

    func color() throws -> String {
        let value = try string()
        guard [7, 9].contains(value.count), value.first == "#", value.dropFirst().allSatisfy(\.isHexDigit) else {
            throw error("expected #RRGGBB or #RRGGBBAA")
        }
        return value
    }

    func interval() throws -> TimeInterval {
        let value = try string()
        let units: [Character: Double] = ["s": 1, "m": 60, "h": 3600]
        guard let suffix = value.last, let scale = units[suffix],
              let count = UInt32(value.dropLast()), count > 0 else {
            throw error("expected a positive duration such as 30s, 15m or 1h")
        }
        return Double(count) * scale
    }

    static func axis(_ name: String, in fields: [String: Field]) throws -> WidgetDefinition.Axis {
        let suffix = name.capitalized
        let min = try fields["min" + suffix]?.number(min: 1, max: WidgetDefinition.maxDimension)
        let max = try fields["max" + suffix]?.number(min: 1, max: WidgetDefinition.maxDimension)
        if let min, let max, min > max, let field = fields["max" + suffix] {
            throw field.error("must be at least min\(suffix)")
        }
        var points: Double?
        if let field = fields[name], try field.string() != "auto" {
            let n = try field.number(min: 1, max: WidgetDefinition.maxDimension)
            guard n >= (min ?? n), n <= (max ?? n) else { throw field.error("outside the size limits") }
            points = n
        }
        return .init(points: points, isExplicit: fields[name] != nil, minimum: min, maximum: max)
    }

    func view(styles: WidgetStyles, depth: Int = 0) throws -> WidgetDefinition.View {
        typealias View = WidgetDefinition.View
        guard depth < 32 else { throw error("view nesting exceeds 32 levels") }
        let f = try fields(["text", "icon", "spacer", "layout", "children", "gap", "tooltip", "style", "rules"]
                           + WidgetStyle.keys)
        let kinds = ["text", "icon", "spacer", "layout"].filter { f[$0] != nil }
        guard kinds.count == 1 else { throw error("expected exactly one of text, icon, spacer or layout") }
        if f["layout"] == nil, let extra = f["children"] ?? f["gap"] {
            throw extra.error("requires layout")
        }
        let content: View.Content
        if let layout = f["layout"] {
            guard let children = try f["children"]?.list(), !children.isEmpty else {
                throw error("layout requires non-empty children")
            }
            content = try .group(layout.choice(View.Layout.self), children.map { try $0.view(styles: styles, depth: depth + 1) })
        } else if let text = f["text"] {
            content = try .text(text.template())
        } else if let icon = f["icon"] {
            content = try .icon(icon.string())
        } else {
            guard try f["spacer"]?.string() == "true" else { throw error("use spacer: true") }
            content = .spacer
        }
        var style = depth == 0 ? styles.base : WidgetStyle()
        try style.apply(styles.presentation(f))
        let rules = try f["rules"]?.list().map { try styles.rule($0) } ?? []
        return try View(content: content, style: style, rules: rules, gap: f["gap"]?.number(),
                        tooltip: f["tooltip"]?.template())
    }
}

extension WidgetDefinition {
    static func validateID(_ id: String, error: (String) -> YAMLError) throws {
        if WidgaSettings.reservedNames.contains(id) {
            throw error("'\(id)' is reserved by Widga. Choose a different name.")
        }
        guard MicroAppChecker.isKebabCase(id) else { throw error("expected a kebab-case id") }
    }

    /// Pass a snapshot of known micro-app IDs for a catalog check, or nil for a standalone file.
    public static func parse(_ yaml: String, microIDs: Set<String>? = nil, existingIDs: Set<String> = [],
                             styles: WidgetStyles = .init()) throws -> Self {
        try parse(yaml, hasMicroApp: { microIDs?.contains($0) ?? true }, existingIDs: existingIDs, styles: styles)
    }

    static func parse(_ yaml: String, hasMicroApp: (String) throws -> Bool, existingIDs: Set<String>,
                      styles: WidgetStyles) throws -> Self {
        guard yaml.utf8.count <= MicroAppChecker.maxFileSize else {
            throw YAMLError(line: 1, message: MicroAppChecker.tooLargeMessage)
        }
        let root = Field(node: try YAMLSubset.parse(yaml), path: "widget")
        let f = try root.fields("format", "id", "description", "source", "placement", "size", "view")
        if let placement = f["placement"] {
            throw placement.error("placement belongs in layout.yaml")
        }
        func required(_ key: String) throws -> Field {
            guard let field = f[key] else { throw root.error("missing \(key)") }
            return field
        }
        let format = try required("format")
        guard try format.string() == "ting.widga.block/1" else {
            throw format.error("expected ting.widga.block/1")
        }
        let identity = try required("id")
        let id = try identity.string()
        try validateID(id, error: identity.error)
        guard !existingIDs.contains(id) else { throw identity.error("duplicate id \(id)") }
        let source = try required("source")
        let s = try source.fields("micro", "system", "interval", "decode", "mode", "bundleID")
        if let mode = s["mode"] {
            guard try mode.string() == "stream", s["micro"] != nil, s["interval"] == nil else {
                throw mode.error("mode must be stream with a micro source and no interval")
            }
        }
        guard (s["micro"] == nil) != (s["system"] == nil) else {
            throw source.error("specify exactly one of micro or system")
        }
        let name: String
        let system: String?
        if let micro = s["micro"] {
            name = try micro.identifier()
            system = nil
            if try !hasMicroApp(name) { throw micro.error("unknown micro-app \(name)") }
        } else if let provider = s["system"] {
            system = try provider.string()
            guard system == "clock" || system == "badges" else { throw provider.error("expected clock or badges") }
            name = ""
        } else {
            throw source.error("specify exactly one of micro or system")
        }
        let bundleID = try s["bundleID"]?.string()
        if system == "badges" {
            guard let bundleID, bundleID.utf8.count <= 255,
                  bundleID.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                      !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                  }) else { throw source.error("badges requires a valid bundleID") }
            if let decode = s["decode"], try decode.string() == "text" {
                throw decode.error("badges provides JSON fields")
            }
        } else if let field = s["bundleID"] {
            throw field.error("requires system: badges")
        }
        let defaultInterval: TimeInterval? = system == "clock" ? 1 : (system == "badges" ? 5 : nil)
        let dimensions = try f["size"]?.fields("width", "height", "minWidth", "maxWidth", "minHeight", "maxHeight") ?? [:]
        return try Self(id: id, description: required("description").string(),
                        source: Source(micro: name, system: system,
                                       interval: try s["interval"]?.interval() ?? defaultInterval,
                                       decode: s["decode"]?.choice(Decode.self) ?? .auto, isStream: s["mode"] != nil,
                                       bundleID: bundleID),
                        width: Field.axis("width", in: dimensions), height: Field.axis("height", in: dimensions),
                        view: required("view").view(styles: styles))
    }
}
