import Foundation

/// The resident requests one batch, never a specific application or AX attribute.
package struct WidgetBadgeRequest: Codable, Sendable {
    package let badgeRequest: UUID
    package init(_ id: UUID) { badgeRequest = id }
}

package struct WidgetBadgeResponse: Codable, Equatable, Sendable {
    package let badgeRequest: UUID
    package var values: [String: Data] = [:]
    package var failure: WidgetRuntimeState?
    package init(badgeRequest: UUID) { self.badgeRequest = badgeRequest }
}

/// Private, newline-delimited messages between Ting and its bundled resident.
package enum WidgetCommand: Codable, Equatable, Sendable {
    package static let byteLimit = 65_536

    case reload(maxTimeout: Int, retryBuilds: Bool = false)
    case refreshApprovals
    case retry(id: String)
    case badges(WidgetBadgeResponse)
    case editing(enabled: Bool)
    case hidden(ids: Set<String>)
    case disabled(ids: Set<String>, suppressedFailures: Set<String> = [])
}
