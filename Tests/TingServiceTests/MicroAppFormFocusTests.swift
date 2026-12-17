import AppKit
import XCTest
@testable import Ting

/// The first field of the parameter panel takes focus also when it is not in a window yet at the
/// request, as after the approval panel, where the form is built while the panel is hidden.
@MainActor
final class MicroAppFormFocusTests: XCTestCase {
    func testFieldTakesFocusOnceItIsInAWindow() async {
        let (window, field) = makeWindowAndField()
        field.takeFocus()
        await Task.yield()
        XCTAssertNil(field.currentEditor())

        window.contentView?.addSubview(field)
        await settle()
        XCTAssertNotNil(field.currentEditor())
        XCTAssertTrue(window.firstResponder === field.currentEditor())
    }

    func testDroppedRequestTakesNoFocus() async {
        let (window, field) = makeWindowAndField()
        field.takeFocus()
        field.dropFocusRequest()
        window.contentView?.addSubview(field)
        await settle()
        XCTAssertNil(field.currentEditor())
    }

    private func makeWindowAndField() -> (NSWindow, FocusReportingField) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor in window.close() }
        let field = FocusReportingField(frame: NSRect(x: 10, y: 10, width: 180, height: 22))
        field.stringValue = "remembered"
        return (window, field)
    }

    /// Lets the main queue run the focus blocks queued by the field.
    private func settle() async {
        for _ in 0..<3 {
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
    }
}
