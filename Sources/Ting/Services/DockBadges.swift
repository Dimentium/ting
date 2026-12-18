import AppKit
import ApplicationServices
import BobukSystem
import Foundation
import TingWidga

struct DockBadge: Encodable, Equatable, Sendable {
    let bundleID: String
    let name: String
    let label: String
    let hasBadge: Bool
    let count: Int

    init(bundleID: String, name: String, label: String?) {
        self.bundleID = bundleID
        self.name = name
        let text = String((label ?? "").prefix(256)).trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = text
        hasBadge = !text.isEmpty
        // Preserve symbolic badges and numbers such as "99+" verbatim in label.
        let digits = text.drop(while: { !$0.isNumber })
            .prefix { $0.isNumber || $0 == "," || $0 == "." || $0 == "\u{202F}" || $0 == "\u{00A0}" }
            .compactMap(\.wholeNumberValue)
        count = Int(digits.map(String.init).joined()) ?? 0
    }
}

/// One serial, off-main Dock traversal per due batch. Never prompt for access on a timer.
actor DockBadges {
    struct App {
        let path: String
        let name: String
    }

    /// Prefer the Dock URL. A localized title alone is usable only if unambiguous.
    static func match(path: String?, title: String?, apps: [String: App]) -> String? {
        if let path { return apps.first { $0.value.path == path }?.key }
        guard let title else { return nil }
        let matches = apps.filter { $0.value.name == title }
        return matches.count == 1 ? matches.first?.key : nil
    }
    // A multiple-attribute read can succeed with an AX error in an individual slot.
    static func attribute<T>(_ value: Any, as type: T.Type) throws -> T? {
        if let result = value as? T { return result }
        if value is NSNull { return nil }
        if CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() {
            let ax = value as! AXValue
            var error = AXError.failure
            if AXValueGetType(ax) == .axError, AXValueGetValue(ax, .axError, &error),
               error == .noValue || error == .attributeUnsupported { return nil }
        }
        throw unavailable
    }

    struct Scan {
        let apps: [String: App]
        var readings: [String: DockBadge] = [:]
        var uncertain: Set<String> = []

        mutating func record(path: String?, title: String?, label: Any) {
            guard let id = DockBadges.match(path: path, title: title, apps: apps) else {
                // A missing or ambiguous identity cannot confirm absence.
                for (id, app) in apps where title == app.name || (path == nil && title == nil) {
                    uncertain.insert(id)
                }
                return
            }
            do {
                let text = try DockBadges.attribute(label, as: String.self)
                readings[id] = DockBadge(bundleID: id, name: title ?? apps[id]?.name ?? id, label: text)
            } catch {
                uncertain.insert(id)
            }
        }

        func results() -> [String: DockBadge] {
            var result = readings
            for (id, app) in apps where result[id] == nil && !uncertain.contains(id) {
                result[id] = DockBadge(bundleID: id, name: app.name, label: nil)
            }
            return result
        }
    }

    private var apps: [String: App] = [:]
    private var dockPID: pid_t?
    private static let unavailable = WidgetError("Dock unavailable", category: .dockUnavailable)

    func read(_ ids: Set<String>) async throws -> [String: Data] {
        try Task.checkCancellation()
        guard AccessibilityPermission.isTrusted else {
            throw WidgetError("Dock badges require Accessibility", category: .accessibilityRequired)
        }
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            throw Self.unavailable
        }
        let pid = dock.processIdentifier
        if dockPID != pid { apps.removeAll(); dockPID = pid }
        apps = apps.filter { ids.contains($0.key) }
        for id in ids where apps[id] == nil {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                apps[id] = App(path: url.standardizedFileURL.path, name: FileManager.default.displayName(atPath: url.path))
            }
        }
        var scan = Scan(apps: apps)
        let root = AXUIElementCreateApplication(pid)
        let deadline = ContinuousClock.now + .seconds(2)
        var pending = [root]
        let keys = ["AXRole", "AXSubrole", "AXURL", "AXTitle", "AXStatusLabel", "AXChildren"] as CFArray
        var visited = 0
        var sawApp = false
        while let node = pending.popLast() {
            try Task.checkCancellation()
            visited += 1
            guard visited <= 512, ContinuousClock.now < deadline else { throw Self.unavailable }
            AXUIElementSetMessagingTimeout(node, 0.25)
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(node, keys, [], &values) == .success,
                  let fields = values as? [Any], fields.count == CFArrayGetCount(keys) else { throw Self.unavailable }
            guard let role = try Self.attribute(fields[0], as: String.self) else { throw Self.unavailable }
            guard role == "AXDockItem" else {
                if let children = try Self.attribute(fields[5], as: [AXUIElement].self) { pending.append(contentsOf: children) }
                continue
            }
            guard try Self.attribute(fields[1], as: String.self) == "AXApplicationDockItem" else { continue }
            sawApp = true
            let title = fields[3] as? String
            let url = (fields[2] as? URL) ?? (fields[2] as? String).flatMap(URL.init(string:))
            let path = url?.isFileURL == true ? url?.standardizedFileURL.path : nil
            scan.record(path: path, title: title, label: fields[4])
        }
        guard sawApp else { throw Self.unavailable }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try scan.results().mapValues { try encoder.encode($0) }
    }
}
