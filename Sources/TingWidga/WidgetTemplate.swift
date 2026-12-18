import Foundation
import TingCore

public struct WidgetError: Error, CustomStringConvertible {
    public let description: String
    /// Only the category crosses the control pipe. A description may contain user data.
    public let category: WidgetRuntimeState
    public init(_ description: String, category: WidgetRuntimeState = .failed) {
        self.description = description
        self.category = category
    }
}

/// Parse the placeholders once, independently of the data and the renderer.
public struct WidgetTemplate: Equatable, Sendable {
    public enum Part: Equatable, Sendable {
        case literal(String), field(MicroAppJSONPath)
    }
    public let parts: [Part]

    public init(_ text: String) throws {
        var input = text[...]
        var literal = ""
        var result: [Part] = []
        while let c = input.popFirst() {
            if c != "{" && c != "}" {
                literal.append(c)
            } else if input.first == c {
                literal.append(c)
                input.removeFirst()
            } else {
                guard c == "{", let end = input.firstIndex(of: "}"),
                      !input[..<end].contains("{"), let field = MicroAppJSONPath(String(input[..<end])) else {
                    throw WidgetError("expected {field.path}, use {{ or }} for literal braces")
                }
                if !literal.isEmpty { result.append(.literal(literal)); literal = "" }
                result.append(.field(field))
                input = input[input.index(after: end)...]
            }
        }
        if !literal.isEmpty { result.append(.literal(literal)) }
        parts = result
    }
}

/// Bind presentation and text together before delivery to the UI.
public struct WidgetSnapshot: Equatable, Sendable {
    public let style: WidgetStyle
    public let text: String?
    public let tooltip: String?
    public let children: [WidgetSnapshot]

    public init(widget: WidgetDefinition, data: Data) throws {
        let root: Any
        switch widget.source.decode {
        case .text:
            root = ["value": String(decoding: data, as: UTF8.self)]
        case .auto:
            root = (try? JSONSerialization.jsonObject(with: data)) ?? ["value": String(decoding: data, as: UTF8.self)]
        case .json:
            guard let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
                throw WidgetError("source.decode: expected valid JSON", category: .invalidJSON)
            }
            root = json
        }
        var remaining = 1_048_576
        try self.init(view: widget.view, root: root, path: "view", remaining: &remaining)
    }

    private init(view: WidgetDefinition.View, root: Any, path: String, remaining: inout Int) throws {
        var resolved = view.style
        for rule in view.rules where rule.matches(root) { resolved.apply(rule.style) }
        if resolved.hidden {
            style = resolved
            text = nil
            tooltip = nil
            children = []
            return
        }
        func bind(_ template: WidgetTemplate, _ key: String) throws -> String {
            var output = ""
            for part in template.parts {
                let piece: String
                switch part {
                case .literal(let string): piece = string
                case .field(let field):
                    do { piece = try field.pick(in: root) }
                    catch { throw WidgetError("\(path).\(key): \(error)", category: .bindingFailed) }
                }
                remaining -= piece.utf8.count
                guard remaining >= 0 else { throw WidgetError("expanded widget exceeds 1 MiB", category: .tooLarge) }
                output += piece
            }
            return output
        }
        tooltip = try view.tooltip.map { try bind($0, "tooltip") }
        if case .text(let template) = view.content { text = try bind(template, "text") }
        else { text = nil }
        if case .group(_, let views) = view.content {
            children = try views.enumerated().map { index, child in
                try Self(view: child, root: root, path: "\(path).children[\(index)]", remaining: &remaining)
            }
            if children.allSatisfy({ $0.style.hidden }) { resolved.hidden = true }
        } else {
            children = []
        }
        style = resolved
    }
}
