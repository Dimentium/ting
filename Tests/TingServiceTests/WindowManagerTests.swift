import AppKit
import XCTest
import TingCore
@testable import Ting

@MainActor
final class WindowManagerTests: XCTestCase {
    private final class FakeWindowManager: WindowManaging {
        var calls: [(WindowCommand, Double, Bool)] = []
        var error: Error?

        func run(_ command: WindowCommand, gap: Double, respectStageManager: Bool) async throws {
            if let error { throw error }
            calls.append((command, gap, respectStageManager))
        }
    }

    private func model(windowManager: WindowManaging, hotkeys: HotkeyService? = nil) throws -> AppModel {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ting-window-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return AppModel(presentsWindows: false, store: ConfigStore(url: directory.appendingPathComponent("config.json")),
                        hotkeys: hotkeys, windowManager: windowManager)
    }

    private func key(_ value: String) -> Hotkey { Hotkey(string: value)! }

    func testAccessibilityAndAppKitCoordinatesRoundTripAcrossPrimaryTop() {
        let accessibility = CGRect(x: -1200, y: 100, width: 800, height: 600)
        let appKit = WindowCoordinates.appKitRect(from: accessibility, primaryTop: 1080)
        XCTAssertEqual(appKit, CGRect(x: -1200, y: 380, width: 800, height: 600))
        XCTAssertEqual(WindowCoordinates.accessibilityRect(from: appKit, primaryTop: 1080), accessibility)
    }

    /// macOS answers Accessibility calls for Ting's own windows inside Ting by calling AppKit, so
    /// they must run on the main thread; other apps' windows run off it.
    func testTingsOwnWindowsAreMovedOnTheMainThread() {
        XCTAssertTrue(WindowManager.runsOnMainThread(pid: ProcessInfo.processInfo.processIdentifier))
        XCTAssertFalse(WindowManager.runsOnMainThread(pid: 1))
    }

    func testModelRunsACommandWithConfiguredGapAndHandlesPermission() async throws {
        let manager = FakeWindowManager()
        let model = try model(windowManager: manager)
        model.update { $0.windowManagement.gap = 13 }
        await model.runWindowCommand(.topRightQuarter).value
        XCTAssertEqual(manager.calls.map { $0.0 }, [.topRightQuarter])
        XCTAssertEqual(manager.calls.first?.1, 13)
        XCTAssertEqual(manager.calls.first?.2, false)

        manager.error = WindowManagementError.accessibility
        await model.runWindowCommand(.leftHalf).value
        XCTAssertEqual(manager.calls.map { $0.0 }, [.topRightQuarter])
    }

    func testRespectStageManagerBindingPersistsAndAppliesToNextCommand() async throws {
        let manager = FakeWindowManager()
        let model = try model(windowManager: manager)
        let binding = model.binding(\.windowManagement.respectStageManager)
        let store = ConfigStore(url: model.store.url)
        for value in [true, false] {
            binding.wrappedValue = value
            XCTAssertEqual(try store.load().get().windowManagement.respectStageManager, value)
            await model.runWindowCommand(.maximize).value
            XCTAssertEqual(manager.calls.last?.2, value)
        }
    }

    func testStageManagerUsesSystemPreferencesAndDockSide() {
        XCTAssertNil(StageManagerLayout.layout(enabled: false, autoHide: false, dockOrientation: "bottom",
                                                layoutDirection: .leftToRight))
        XCTAssertNil(StageManagerLayout.layout(enabled: true, autoHide: true, dockOrientation: "bottom",
                                                layoutDirection: .leftToRight))
        XCTAssertEqual(StageManagerLayout.layout(enabled: true, autoHide: false, dockOrientation: "left",
                                                  layoutDirection: .leftToRight), .right)
        XCTAssertEqual(StageManagerLayout.layout(enabled: true, autoHide: false, dockOrientation: "right",
                                                  layoutDirection: .rightToLeft), .left)
        XCTAssertEqual(StageManagerLayout.layout(enabled: true, autoHide: false, dockOrientation: "bottom",
                                                  layoutDirection: .leftToRight), .left)
        XCTAssertEqual(StageManagerLayout.layout(enabled: true, autoHide: false, dockOrientation: nil,
                                                  layoutDirection: .rightToLeft), .right)
    }

    func testStageManagerReservesOnlyItsEdgeOfEachDisplay() {
        let leftDisplay = WindowDisplay(frame: CGRect(x: -1600, y: 100, width: 1600, height: 1000),
                                        visibleFrame: CGRect(x: -1550, y: 140, width: 1550, height: 930))
        let rightDisplay = WindowDisplay(frame: CGRect(x: 0, y: 0, width: 800, height: 600),
                                         visibleFrame: CGRect(x: 0, y: 0, width: 770, height: 575))
        XCTAssertEqual(leftDisplay.reservingStageManager(nil).visibleFrame, leftDisplay.visibleFrame)
        XCTAssertEqual(leftDisplay.reservingStageManager(.left).visibleFrame,
                       CGRect(x: -1360, y: 140, width: 1360, height: 930))
        XCTAssertEqual(rightDisplay.reservingStageManager(.right).visibleFrame,
                       CGRect(x: 0, y: 0, width: 600, height: 575))
        XCTAssertEqual(leftDisplay.reservingStageManager(.right).frame, leftDisplay.frame)
        let alreadyInset = WindowDisplay(frame: leftDisplay.frame,
                                         visibleFrame: CGRect(x: -1300, y: 140, width: 1300, height: 930))
        XCTAssertEqual(alreadyInset.reservingStageManager(.left).visibleFrame, alreadyInset.visibleFrame)
    }

    func testDirectWindowHotkeyRegistersAndDispatchesOncePerHold() async throws {
        let manager = FakeWindowManager()
        let service = HotkeyService(register: { _, _ in .active })
        let model = try model(windowManager: manager, hotkeys: service)
        model.update {
            $0.leader = self.key("home")
            $0.windowManagement.gap = 7
            $0.windowManagement.shortcuts = [.init(command: .leftHalf, hotkey: self.key("cmd+f12"))]
        }
        service.onPress = { [weak model] in model?.hotkeyPressed($0, at: $1) }
        service.onRelease = { [weak model] in model?.hotkeyReleased($0) }

        XCTAssertEqual(HotkeyService.Slot(rawValue: HotkeyService.Slot.windowBase), .window(0))
        XCTAssertEqual(HotkeyService.Slot(rawValue: HotkeyService.Slot.microBase), .micro(0), "Window ids stay below micro-app ids")
        XCTAssertEqual(HotkeyService.Slot(rawValue: HotkeyService.Slot.windowBase - 1), .application(Int(HotkeyService.Slot.windowBase) - 4))
        XCTAssertEqual(service.hotkey(.window(0)), key("cmd+f12"))
        service.receive(.window(0), pressed: true)
        service.receive(.window(0), pressed: true)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(manager.calls.map { $0.0 }, [.leftHalf])
        XCTAssertEqual(manager.calls.first?.1, 7)
        service.receive(.window(0), pressed: false)
        service.receive(.window(0), pressed: true)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(manager.calls.map { $0.0 }, [.leftHalf, .leftHalf])
    }

    func testWindowHotkeyOSConflictAppearsOnTheCommand() throws {
        let manager = FakeWindowManager()
        let service = HotkeyService(register: { hotkey, _ in
            hotkey == self.key("cmd+f12") ? .failed("Already used by another app.") : .active
        })
        let model = try model(windowManager: manager, hotkeys: service)
        model.update {
            $0.leader = self.key("home")
            $0.windowManagement.shortcuts = [.init(command: .maximize, hotkey: self.key("cmd+f12"))]
        }
        XCTAssertEqual(model.windowHotkeyProblem(.maximize), "Already used by another app.")
        XCTAssertTrue(model.needsAttention)
    }
}
