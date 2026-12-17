// The open windows of other apps, for Switch Window and launcha, through public macOS APIs only:
// Accessibility for the windows and their titles, and CGWindowListCopyWindowInfo for the
// front-to-back order of apps (owners and layers only, never window names, so no Screen
// Recording). Titles stay in memory while a list is open; nothing here writes them anywhere.
import AppKit
import ApplicationServices
import TingCore

/// Lists and switches open windows. Tests use a fake.
@MainActor
protocol OpenWindowsSource: AnyObject {
    /// Collects the windows of every app. Yields the whole list again each time another app
    /// answers, so a list can show rows at once; finishes when every app answered or timed out.
    /// Cancelling the consumer stops the collection.
    func windows() -> AsyncStream<[OpenWindow]>
    /// Brings `window` to the front: unminimizes it, makes it main, raises it, then activates its
    /// app. For an "on another Space" row, and for a window that has gone, only the app.
    func switchTo(_ window: OpenWindow) async
    /// The list closed: drop whatever the last collection kept.
    func forget()
}

extension OpenWindow {
    /// The app's bundle, for its icon; nil once the app has quit.
    @MainActor var appURL: URL? {
        NSRunningApplication(processIdentifier: pid)?.bundleURL ?? bundleID.flatMap(ActionRunner.appURL)
    }
}

/// No windows: what tests get unless they pass a fake.
@MainActor
final class NoOpenWindows: OpenWindowsSource {
    func windows() -> AsyncStream<[OpenWindow]> { AsyncStream { $0.finish() } }
    func switchTo(_ window: OpenWindow) async {}
    func forget() {}
}

/// A running app whose windows are read.
struct WindowSwitchTarget: Sendable, Equatable {
    var pid: Int32
    var bundleID: String?
    var name: String
}

/// Stops a collection's readers: set when the list closes or the deadline passes. Readers check it
/// before every window, so no title is read after that.
final class WindowReadCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

/// The real source: Accessibility calls run on a GCD queue of their own, never on Swift's
/// cooperative threads, one work item per app, each call with
/// `WindowAccessibilityWorker.messagingTimeout`. A blocked call holds only its own thread, so
/// responsive apps and the deadline never wait behind it. An app that has not answered by
/// `deadline` gives no rows; closing the list or the deadline stops every reader.
@MainActor
final class SystemOpenWindows: OpenWindowsSource {
    /// nil when the collection was cancelled before the app was read.
    typealias Reader = @Sendable (WindowSwitchTarget, WindowReadCancellation) -> (WindowSwitchApp, [AXElementBox])?

    /// The longest a collection waits for the slowest app.
    nonisolated static let deadline: Duration = .seconds(2)
    /// Where the window list and Accessibility are read. GCD adds threads when its work items
    /// block in the kernel, as Accessibility calls to a busy app do.
    nonisolated static let readers = DispatchQueue(label: "io.bobuk.ting.window-switch", qos: .userInitiated,
                                                   attributes: .concurrent)

    private let runningApps: @MainActor () -> [WindowSwitchTarget]
    private let readScreen: @Sendable () -> WindowSwitchScreen
    private let readApp: Reader
    private let deadline: Duration
    /// The Accessibility elements of the last collection, by pid, in the order of `OpenWindow.index`.
    /// Replaced by the next collection; they never leave this process.
    private var elements: [Int32: [AXElementBox]] = [:]

    /// The defaults read this Mac; tests pass fake apps, screen and readers.
    init(runningApps: (@MainActor () -> [WindowSwitchTarget])? = nil,
         readScreen: (@Sendable () -> WindowSwitchScreen)? = nil,
         readApp: Reader? = nil, deadline: Duration = SystemOpenWindows.deadline) {
        self.runningApps = runningApps ?? { SystemOpenWindows.regularApps() }
        self.readScreen = readScreen ?? { WindowListReader.screen() }
        self.readApp = readApp ?? { AXWindowReader.windows(of: $0, cancel: $1) }
        self.deadline = deadline
    }

    /// Dock apps other than Ting.
    static func regularApps() -> [WindowSwitchTarget] {
        let own = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, app.processIdentifier != own, !app.isTerminated else { return nil }
            return WindowSwitchTarget(pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                                      name: app.localizedName ?? app.bundleIdentifier ?? "App")
        }
    }

    func windows() -> AsyncStream<[OpenWindow]> {
        let apps = runningApps()
        let readScreen = readScreen, readApp = readApp
        let queue = Self.readers
        let cancel = WindowReadCancellation()
        elements = [:]
        let (answers, feed) = AsyncStream<(WindowSwitchApp, [AXElementBox])>.makeStream()
        // The deadline runs on GCD too: blocked readers cannot delay it.
        let (seconds, attoseconds) = deadline.components
        let nanoseconds = Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000)
        queue.asyncAfter(deadline: .now() + .nanoseconds(nanoseconds)) {
            cancel.cancel()
            feed.finish()
        }
        return AsyncStream { continuation in
            let task = Task { [weak self] in
                let screen = await withCheckedContinuation { (done: CheckedContinuation<WindowSwitchScreen, Never>) in
                    queue.async { done.resume(returning: readScreen()) }
                }
                // Closed or out of time while the window list was read: start no reader.
                if !Task.isCancelled, !cancel.isCancelled {
                    for app in apps {
                        queue.async {
                            guard !cancel.isCancelled, let answer = readApp(app, cancel), !cancel.isCancelled else { return }
                            feed.yield(answer)
                        }
                    }
                    var answered: [Int32: WindowSwitchApp] = [:]
                    var iterator = answers.makeAsyncIterator()
                    if apps.isEmpty { continuation.yield([]) }
                    while !apps.isEmpty, answered.count < apps.count, !Task.isCancelled {
                        guard let (app, boxes) = await iterator.next() else { break }
                        answered[app.pid] = app
                        self?.elements[app.pid] = boxes
                        continuation.yield(WindowSwitch.list(apps: apps.compactMap { answered[$0.pid] }, screen: screen))
                    }
                }
                cancel.cancel()
                feed.finish()
                continuation.finish()
            }
            continuation.onTermination = { _ in
                cancel.cancel()
                feed.finish()
                task.cancel()
            }
        }
    }

    func switchTo(_ window: OpenWindow) async {
        let box = window.isOnOtherSpace ? nil : elements[window.pid].flatMap { $0.indices.contains(window.index) ? $0[window.index] : nil }
        if let box {
            _ = await Task.detached(priority: .userInitiated) { AXWindowReader.bringForward(box) }.value
        }
        activate(pid: window.pid)
    }

    /// Activates the app; with Desktop & Dock › "When switching to an application, switch to a
    /// Space with open windows" macOS goes to its Space.
    private func activate(pid: Int32) {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
        if app.isHidden { app.unhide() }
        app.activate(options: [])
    }

    func forget() { elements = [:] }
}

/// An Accessibility element that crosses from a worker task to the main actor and back. Elements
/// are CF objects that may be used from any thread; Ting only reads and sets them off the main thread.
struct AXElementBox: @unchecked Sendable {
    let element: AXUIElement
}

/// CGWindowListCopyWindowInfo, read without window names.
enum WindowListReader {
    /// Smaller windows are helpers (tooltips, status windows), not windows a person switches to.
    static let minimumSide: CGFloat = 40

    nonisolated static func screen() -> WindowSwitchScreen {
        WindowSwitchScreen(frontToBack: owners(.optionOnScreenOnly), withWindows: Set(owners(.optionAll)))
    }

    /// Owner pids of normal (layer 0) windows of a real size, in the order macOS lists them
    /// (front to back for on-screen windows).
    nonisolated private static func owners(_ option: CGWindowListOption) -> [Int32] {
        guard let info = CGWindowListCopyWindowInfo([option, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return info.compactMap { window in
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? Int32 else { return nil }
            if let bounds = window[kCGWindowBounds as String] as? [String: Any],
               let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
               rect.width < minimumSide || rect.height < minimumSide { return nil }
            return pid
        }
    }
}

/// The Accessibility calls of Switch Window, on the thread they are called from.
enum AXWindowReader {
    /// Standard windows and dialogs, with a size, in the app's Accessibility order.
    /// nil once `cancel` is set: the list closed or the deadline passed, so nothing more is read.
    nonisolated static func windows(of app: WindowSwitchTarget,
                                    cancel: WindowReadCancellation) -> (WindowSwitchApp, [AXElementBox])? {
        guard !cancel.isCancelled else { return nil }
        let pid = app.pid, bundleID = app.bundleID, name = app.name
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, WindowAccessibilityWorker.messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else {
            return (WindowSwitchApp(pid: pid, bundleID: bundleID, name: name, windows: [], answered: false), [])
        }
        var windows: [WindowSwitchApp.Window] = []
        var boxes: [AXElementBox] = []
        for window in list {
            guard !cancel.isCancelled else { return nil }
            AXUIElementSetMessagingTimeout(window, WindowAccessibilityWorker.messagingTimeout)
            guard isSwitchable(window) else { continue }
            windows.append(WindowSwitchApp.Window(title: string(window, kAXTitleAttribute) ?? "",
                                                  isMinimized: bool(window, kAXMinimizedAttribute) ?? false))
            boxes.append(AXElementBox(element: window))
        }
        return (WindowSwitchApp(pid: pid, bundleID: bundleID, name: name, windows: windows), boxes)
    }

    /// Role AXWindow, subrole AXStandardWindow or AXDialog, and a non-zero size.
    nonisolated static func isSwitchable(_ window: AXUIElement) -> Bool {
        guard string(window, kAXRoleAttribute) == kAXWindowRole as String,
              let subrole = string(window, kAXSubroleAttribute),
              subrole == kAXStandardWindowSubrole as String || subrole == kAXDialogSubrole as String else { return false }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgSize, &size) else { return false }
        return size.width > 0 && size.height > 0
    }

    /// Unminimizes, makes main and raises the window. False when it has gone (closed since the
    /// list was read); the caller activates the app either way.
    @discardableResult
    nonisolated static func bringForward(_ box: AXElementBox) -> Bool {
        let window = box.element
        AXUIElementSetMessagingTimeout(window, WindowAccessibilityWorker.messagingTimeout)
        guard string(window, kAXRoleAttribute) == kAXWindowRole as String else { return false }
        if bool(window, kAXMinimizedAttribute) == true {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        return AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success
    }

    nonisolated private static func string(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    nonisolated private static func bool(_ element: AXUIElement, _ name: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? Bool
    }
}
