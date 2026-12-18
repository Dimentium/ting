import AppKit
import SwiftUI
import Testing
import TingWidga
@testable import ting_widgets

@Suite @MainActor struct WidgetFailureTests {
    private func badgeWindow() throws -> WidgetBlockController {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/widgets/examples/badges")
        let session = try WidgetSession(folder: folder, micro: folder, maxTimeout: 300)
        let block = WidgetBlockController(try #require(session.entries.first))
        block.reconcileWindows(session.layer.widgets) { _ in }
        return block
    }

    @Test func hiddenSubscriptionDefersMeasurementUntilShown() async throws {
        let block = try badgeWindow()
        defer { block.stop() }
        block.setPresentationHidden(true)
        block.receive(.success(Data(#"{"hasBadge":true,"label":"2"}"#.utf8)))
        for _ in 0..<200 where block.runtimeState == .waiting { try await Task.sleep(for: .milliseconds(5)) }
        #expect(block.runtimeState == .hidden)
        #expect(block.panelSize == .zero)
        block.setPresentationHidden(false)
        #expect(block.panelSize != .zero)
    }

    @Test func revealingDeferredDataPreservesANewerFailure() async throws {
        let block = try badgeWindow()
        defer { block.stop() }
        block.setPresentationHidden(true)
        let value = Data(#"{"hasBadge":true,"label":"2"}"#.utf8)
        let error = WidgetError("read failed", category: .dockUnavailable)
        block.receive(.failure(error))
        block.beginRetry()
        block.receive(.success(value))
        for _ in 0..<200 where block.runtimeState != .hidden { try await Task.sleep(for: .milliseconds(5)) }
        try #require(block.runtimeState == .hidden)
        block.receive(.failure(error))
        block.setPresentationHidden(false)
        #expect(block.runtimeState == .dockUnavailable)
        block.receive(.success(value))
        for _ in 0..<200 where block.runtimeState != .hidden { try await Task.sleep(for: .milliseconds(5)) }
        #expect(block.runtimeState == .hidden)
    }

    @Test func optionRevealsCollapsedBlockOnlyWhileEditing() async throws {
        let block = try badgeWindow()
        defer { block.stop() }
        let window = try #require(block.windows.first)
        block.receive(.success(Data(#"{"hasBadge":false,"label":""}"#.utf8)))
        for _ in 0..<200 where block.runtimeState == .waiting { try await Task.sleep(for: .milliseconds(5)) }
        try #require(block.runtimeState == .hiddenByStyle)
        block.setEditing(true)
        #expect(block.layoutSize(vertical: false) == CGSize(width: 0, height: 26))
        let size = block.layoutSize(vertical: false, revealHidden: true)
        #expect(size.width > 0 && size.height > 0)
        block.setRevealed(true, on: window)
        #expect(window.panel.contentView is NSHostingView<HiddenBlockLabel>)
        #expect(block.runtimeState == .hiddenByStyle)
        block.setRevealed(false, on: window)
        #expect(window.panel.contentView == nil)
        #expect(block.panelSize == .zero)
    }

    @Test func reenabledBlockWaitsForANewSnapshot() async throws {
        let block = try badgeWindow()
        defer { block.stop() }
        block.receive(.success(Data(#"{"hasBadge":true,"label":"2"}"#.utf8)))
        for _ in 0..<200 where block.panelSize == .zero { try await Task.sleep(for: .milliseconds(5)) }
        try #require(block.panelSize != .zero)
        block.setEnabled(false, blocked: false)
        block.setEnabled(true, blocked: false)
        #expect(block.runtimeState == .waiting)
        #expect(block.panelSize == .zero)
        #expect(block.windows.first?.panel.contentView == nil)
    }

    @Test func repeatedBlockKeepsWindowsByPlacementAcrossReloads() async throws {
        let block = try badgeWindow()
        defer { block.stop() }
        let first = try #require(block.windows.first)
        let second = try #require(WidgetLayout.parse("""
        format: ting.widga.layer/1
        widgets:
          - id: copy
            relativeTo: screen:bottom
            anchor: bottom
            content: [mail]
        """).widgets.first)
        block.receive(.success(Data(#"{"hasBadge":true,"label":"2"}"#.utf8)))
        for _ in 0..<200 where block.panelSize == .zero { try await Task.sleep(for: .milliseconds(5)) }
        try #require(block.panelSize != .zero)
        block.reconcileWindows([first.placement, second]) { _ in }
        let copy = try #require(block.windows.last)
        #expect(copy !== first)
        #expect(copy.panel.contentView?.frame.size == block.panelSize)
        block.reconcileWindows([second, first.placement]) { _ in Issue.record("unexpected new window") }
        #expect(block.windows.first === copy)
        #expect(block.windows.last === first)
        block.reconcileWindows([second]) { _ in Issue.record("unexpected new window") }
        #expect(block.windows.count == 1)
        #expect(block.windows.first === copy)
        #expect(block.runtimeState == .hidden)
    }

    @Test func editingAViewRebindsItsLastResultWithoutAnotherEvent() async throws {
        let window = try badgeWindow()
        defer { window.stop() }
        var reported: WidgetRuntimeState?
        window.onStatusChange = { [weak window] in reported = window?.runtimeState }
        window.receive(.success(Data(#"{"hasBadge":false,"label":"0"}"#.utf8)))
        for _ in 0..<200 where window.runtimeState == .waiting { try await Task.sleep(for: .milliseconds(5)) }
        #expect(window.runtimeState == .hiddenByStyle)
        #expect(reported == .hiddenByStyle)
        window.updateDefinition(try WidgetDefinition.parse("""
        format: ting.widga.block/1
        id: mail
        description: Always show the count
        source:
          system: badges
          bundleID: com.apple.mail
        view:
          text: "{label}"
          width: 72
        """))
        for _ in 0..<200 where window.panelSize == .zero { try await Task.sleep(for: .milliseconds(5)) }
        #expect(window.panelSize.width == 72)
    }

    @Test func errorsOverrideHiddenUntilSuccessfulRefresh() async throws {
        let window = try badgeWindow()
        defer { window.stop() }
        window.onLayoutChange = { [weak window] in
            guard let window else { return }
            window.windows.first?.applyFrame(CGRect(origin: CGPoint(x: -10000, y: -10000), size: window.panelSize),
                              visible: window.panelSize != .zero, isEditing: false)
        }
        func deliver(_ json: String, expecting state: WidgetRuntimeState) async throws {
            window.receive(.success(Data(json.utf8)))
            for _ in 0..<200 {
                if window.runtimeState == state { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(window.runtimeState == state)
        }

        let empty = #"{"hasBadge":false,"label":""}"#
        let value = #"{"hasBadge":true,"label":"12345"}"#
        let error = WidgetError("read failed", category: .dockUnavailable)
        window.receive(.failure(WidgetError("access", category: .accessibilityRequired)))
        #expect(window.isVisible)
        #expect(window.runtimeState == .accessibilityRequired)
        try await deliver(empty, expecting: .hiddenByStyle)
        #expect(!window.isVisible)
        window.receive(.failure(error))
        #expect(window.isVisible)
        window.setFailureSuppressed(true)
        #expect(!window.isVisible)
        #expect(window.runtimeState == .dockUnavailable)
        window.setFailureSuppressed(false)
        #expect(window.isVisible)
        try await deliver(empty, expecting: .hiddenByStyle)
        #expect(window.panelSize == .zero)
        try await deliver(value, expecting: .visible)
        let size = window.panelSize
        window.receive(.failure(error))
        #expect(window.runtimeState == .dockUnavailable)
        #expect(window.panelSize == size)
        #expect(window.isVisible)
        try await deliver(value, expecting: .visible)
        #expect(window.panelSize == size)
    }

    @Test func lockSurvivesSuppressionAndRevocationClearsData() async throws {
        let window = try badgeWindow()
        defer { window.stop() }
        window.setEnabled(true, blocked: true)
        window.setFailureSuppressed(true)
        #expect(window.isEnabledForLayout && !window.canRun)
        #expect(window.runtimeState == .needsApproval)
        #expect(window.panelSize != .zero)
        window.setEnabled(false, blocked: true)
        #expect(!window.isEnabledForLayout)
        window.setEnabled(true, blocked: false)
        #expect(window.canRun && window.panelSize == .zero)
        let data = Data(#"{"hasBadge":false,"label":""}"#.utf8)
        window.receive(.success(data))
        for _ in 0..<200 where window.runtimeState == .waiting {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(window.runtimeState == .hiddenByStyle)
        window.setEnabled(true, blocked: true)
        window.receive(.success(data))
        #expect(window.runtimeState == .needsApproval)
        #expect(window.panelSize != .zero)
        window.setEnabled(true, blocked: false)
        #expect(window.runtimeState == .waiting)
        #expect(window.panelSize == .zero)
    }
}
