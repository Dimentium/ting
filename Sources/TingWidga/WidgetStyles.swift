import CoreFoundation
import Foundation
import TingCore

/// Sparse presentation properties. A rule only overrides the properties it declares.
public struct WidgetStyle: Equatable, Sendable {
    static let keys = ["font", "fontSize", "fontWeight", "foreground", "background", "opacity",
                       "radius", "padding", "width", "height", "border", "borderWidth"]
    public internal(set) var font: String?
    public internal(set) var fontSize: Double?
    public internal(set) var fontWeight: WidgetDefinition.View.Weight?
    public internal(set) var foreground: String?
    public internal(set) var background: String?
    public internal(set) var opacity: Double?
    public internal(set) var radius: Double?
    public internal(set) var verticalPadding: Double?
    public internal(set) var horizontalPadding: Double?
    public internal(set) var width: Double?
    public internal(set) var height: Double?
    public internal(set) var border: String?
    public internal(set) var borderWidth: Double?
    public internal(set) var hidden = false

    mutating func apply(_ other: Self) {
        font = other.font ?? font
        fontSize = other.fontSize ?? fontSize
        fontWeight = other.fontWeight ?? fontWeight
        foreground = other.foreground ?? foreground
        background = other.background ?? background
        opacity = other.opacity ?? opacity
        radius = other.radius ?? radius
        verticalPadding = other.verticalPadding ?? verticalPadding
        horizontalPadding = other.horizontalPadding ?? horizontalPadding
        width = other.width ?? width
        height = other.height ?? height
        border = other.border ?? border
        borderWidth = other.borderWidth ?? borderWidth
        hidden = hidden || other.hidden
    }
}

public struct WidgetRule: Equatable, Sendable {
    enum Value: Hashable, Sendable {
        case text(String), number(Decimal), flag(Bool)

        init(_ field: Field) throws {
            let value = try field.string()
            guard case .scalar(let scalar) = field.node, scalar.style == .plain else {
                self = .text(value)
                return
            }
            if let flag = Bool(value) { self = .flag(flag) }
            else if Double(value)?.isFinite == true, let number = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")) {
                self = .number(number)
            } else { self = .text(value) }
        }
    }

    enum Condition: Equatable, Sendable {
        case oneOf(Set<Value>), gte(Decimal), lt(Decimal)

        init(_ field: Field) throws {
            if case .mapping = field.node {
                let bounds = try field.fields("gte", "lt")
                guard bounds.count == 1, let (key, bound) = bounds.first,
                      case .number(let n) = try Value(bound) else {
                    throw field.error("expected one numeric gte or lt threshold")
                }
                self = key == "gte" ? .gte(n) : .lt(n)
            } else if case .sequence = field.node {
                let options = try field.list()
                guard !options.isEmpty else { throw field.error("expected at least one value") }
                self = .oneOf(try Set(options.map(Value.init)))
            } else {
                self = .oneOf([try Value(field)])
            }
        }

        func matches(_ value: Any?) -> Bool {
            switch self {
            case .oneOf(let values):
                if let string = value as? String { return values.contains(.text(string)) }
                guard let n = value as? NSNumber else { return false }
                if CFGetTypeID(n) == CFBooleanGetTypeID() { return values.contains(.flag(n.boolValue)) }
                return values.contains(.number(n.decimalValue))
            case .gte(let limit), .lt(let limit):
                guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      !n.decimalValue.isNaN else { return false }
                if case .gte = self { return n.decimalValue >= limit }
                return n.decimalValue < limit
            }
        }
    }

    let conditions: [String: Condition]
    let style: WidgetStyle

    func matches(_ root: Any) -> Bool {
        guard let fields = root as? [String: Any] else { return false }
        return conditions.allSatisfy { key, condition in condition.matches(fields[key]) }
    }
}

public struct WidgetStyles: Sendable, Equatable {
    private var presets: [String: WidgetStyle] = [
        "default": .init(), "hidden": .init(hidden: true),
        "muted": .init(foreground: "#A1A1AA"), "accent": .init(foreground: "#89B4FA"),
        "success": .init(foreground: "#A6E3A1"), "warning": .init(foreground: "#F9E2AF"),
        "critical": .init(foreground: "#F38BA8")
    ]
    var base: WidgetStyle { presets["default"] ?? .init() }
    public init() {}

    public static func load(in folder: URL) throws -> Self {
        let file = folder.appendingPathComponent("styles.yaml")
        guard FileManager.default.fileExists(atPath: file.path) else { return Self() }
        return try parse(WidgetCatalog.readFile(file))
    }

    public static func parse(_ yaml: String) throws -> Self {
        guard yaml.utf8.count <= MicroAppChecker.maxFileSize else {
            throw YAMLError(line: 1, message: MicroAppChecker.tooLargeMessage)
        }
        let root = Field(node: try YAMLSubset.parse(yaml), path: "styles.yaml")
        let f = try root.fields("format", "styles")
        guard try f["format"]?.string() == "ting.widget.styles/1" else {
            throw root.error("expected ting.widget.styles/1")
        }
        guard case .mapping(let entries, _)? = f["styles"]?.node else {
            throw root.error("expected a styles map")
        }
        var result = Self()
        for entry in entries {
            let item = Field(node: entry.value, path: "styles.\(entry.key)")
            try WidgetDefinition.validateID(entry.key, error: item.error)
            result.presets[entry.key] = try result.presentation(item.fields(WidgetStyle.keys))
        }
        return result
    }

    func presentation(_ f: [String: Field]) throws -> WidgetStyle {
        var style = WidgetStyle()
        if let field = f["style"] {
            let name = try field.string()
            guard let preset = presets[name] else { throw field.error("unknown style \(name)") }
            style = preset
        }
        var inline = WidgetStyle()
        inline.font = try f["font"]?.string()
        inline.fontSize = try f["fontSize"]?.number(min: 1, max: WidgetDefinition.maxDimension)
        inline.fontWeight = try f["fontWeight"]?.choice(WidgetDefinition.View.Weight.self)
        inline.foreground = try f["foreground"]?.color()
        inline.background = try f["background"]?.color()
        inline.opacity = try f["opacity"]?.number(max: 1)
        inline.radius = try f["radius"]?.number(max: WidgetDefinition.maxDimension)
        inline.width = try f["width"]?.number(min: 1, max: WidgetDefinition.maxDimension)
        inline.height = try f["height"]?.number(min: 1, max: WidgetDefinition.maxDimension)
        inline.border = try f["border"]?.color()
        inline.borderWidth = try f["borderWidth"]?.number(max: 8192)
        if let padding = f["padding"] {
            if case .sequence = padding.node {
                let pair = try padding.list()
                guard pair.count == 2 else { throw padding.error("expected [vertical, horizontal]") }
                inline.verticalPadding = try pair[0].number()
                inline.horizontalPadding = try pair[1].number()
            } else {
                inline.verticalPadding = try padding.number()
                inline.horizontalPadding = inline.verticalPadding
            }
        }
        style.apply(inline)
        return style
    }

    func rule(_ field: Field) throws -> WidgetRule {
        let f = try field.fields(["when", "style"] + WidgetStyle.keys)
        guard case .mapping(let entries, _)? = f["when"]?.node, !entries.isEmpty, f.count > 1 else {
            throw field.error("expected a nonempty when map and a style or inline properties")
        }
        var conditions: [String: WidgetRule.Condition] = [:]
        for entry in entries {
            let item = Field(node: entry.value, path: "\(field.path).when.\(entry.key)")
            conditions[entry.key] = try WidgetRule.Condition(item)
        }
        return try WidgetRule(conditions: conditions, style: presentation(f))
    }
}
