import AppKit

/// Stage Manager leaves its recent-apps area out of NSScreen.visibleFrame. macOS does not
/// expose a public measurement for that area; reserve a stable margin even if a window is
/// currently covering the strip, so successive commands use the same layout.
enum StageManagerLayout {
    case left, right

    @MainActor static var current: StageManagerLayout? {
        let windowManager = UserDefaults(suiteName: "com.apple.WindowManager")
        let dock = UserDefaults(suiteName: "com.apple.dock")
        return layout(enabled: windowManager?.bool(forKey: "GloballyEnabled") == true,
                      autoHide: windowManager?.bool(forKey: "AutoHide") == true,
                      dockOrientation: dock?.string(forKey: "orientation"),
                      layoutDirection: NSApp.userInterfaceLayoutDirection)
    }

    static func layout(enabled: Bool, autoHide: Bool, dockOrientation: String?,
                       layoutDirection: NSUserInterfaceLayoutDirection) -> StageManagerLayout? {
        guard enabled, !autoHide else { return nil }
        // The strip goes opposite a side Dock, otherwise on the leading edge.
        switch dockOrientation {
        case "left": return .right
        case "right": return .left
        default: return layoutDirection == .rightToLeft ? .right : .left
        }
    }

    func usableFrame(in display: WindowDisplay) -> CGRect {
        let screen = display.frame
        let visible = display.visibleFrame
        let margin = min(240, screen.width / 4)
        // Measure from the display edge, without double-counting an existing system inset.
        let minX = self == .left ? max(visible.minX, screen.minX + margin) : visible.minX
        let maxX = self == .right ? min(visible.maxX, screen.maxX - margin) : visible.maxX
        guard maxX > minX else { return visible }
        return CGRect(x: minX, y: visible.minY, width: maxX - minX, height: visible.height)
    }
}