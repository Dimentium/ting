import Foundation
import TingCore

/// Checked, platform-independent input to the widget host.
public struct WidgetDefinition: Equatable, Sendable {
    public static let maxDimension: Double = 8192

    public enum Decode: String, CaseIterable, Sendable { case auto, text, json }
    public struct Source: Equatable, Sendable {
        public let micro: String
        public let system: String?
        public let bundleID: String?
        public let interval: TimeInterval?
        public let decode: Decode

        public let isStream: Bool
        public var modeTitle: String {
            isStream ? "Stream" : (interval == nil ? "Once" : "Scheduled")
        }

        public init(micro: String, system: String? = nil, interval: TimeInterval?, decode: Decode, isStream: Bool = false,
                    bundleID: String? = nil) {
            self.bundleID = bundleID
            self.isStream = isStream
            self.micro = micro
            self.system = system
            self.interval = interval
            self.decode = decode
        }

        public var schedulerID: String { system.map { "system:\($0)" } ?? micro }
        public var isBadges: Bool { system == "badges" }
        public var isClock: Bool { system == "clock" }
    }

    public struct Placement: Equatable, Sendable {
        public enum Area: String, CaseIterable, Sendable { case screen, visibleFrame }
        public enum Level: String, CaseIterable, Sendable { case normal, floating, statusBar }
        public enum Anchor: String, CaseIterable, Sendable {
            case topLeft, topCenter, topRight, centerLeft, center, centerRight, bottomLeft, bottomCenter, bottomRight
        }
        public let area: Area
        public let level: Level
        public let anchor: Anchor
        public let dx: Double
        public let dy: Double

        public init(area: Area, level: Level, anchor: Anchor, dx: Double, dy: Double) {
            self.area = area
            self.level = level
            self.anchor = anchor
            self.dx = dx
            self.dy = dy
        }
    }

    public struct Axis: Equatable, Sendable {
        /// nil means fit the content.
        public let points: Double?
        public let isExplicit: Bool
        public let minimum: Double?
        public let maximum: Double?
    }

    public struct View: Equatable, Sendable {
        public enum Layout: String, CaseIterable, Sendable { case horizontal, vertical }
        public enum Weight: String, CaseIterable, Sendable { case regular, medium, semibold, bold }
        public enum Content: Equatable, Sendable {
            case text(WidgetTemplate), icon(String), spacer, group(Layout, [View])
        }
        public let content: Content
        public let style: WidgetStyle
        public let rules: [WidgetRule]
        public let gap: Double?
        public let tooltip: WidgetTemplate?
    }

    public let id: String
    public let description: String
    public let source: Source
    public let width: Axis
    public let height: Axis
    public let view: View
}
