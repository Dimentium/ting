import AppKit
import BobukUI
import TingCore
import TingWidga

/// Moves a tree by its root and keeps the last saved YAML until the catalog catches up.
@MainActor final class WidgetDrag {
    private var dragState: DragState?
    private(set) var moved: [String: WidgetDefinition.Placement] = [:]
    weak var hovered: WidgetWindow?
    private var layoutYAML = ""
    private var savingPosition = false
    private lazy var saveError = ToastController(palette: .bobukAmber)

    private struct DragState {
        let key: String
        let target: WidgetLayoutEditor.Target
        let placement: WidgetDefinition.Placement
        let mouseOrigin: CGPoint
        let previousMove: WidgetDefinition.Placement?
        let startFrame: CGRect
        let screen: CGRect
        let visible: CGRect
    }

    var focusedRoot: String? { dragState?.key ?? hovered?.placement.root }
    var isDragging: Bool { dragState != nil }

    func resetFocus() {
        hovered = nil
        dragState = nil
    }

    func reload(_ yaml: String) {
        resetFocus()
        moved.removeAll()
        layoutYAML = yaml
    }

    func move(_ surface: WidgetWindow, translation: CGSize, ended: Bool,
              session: WidgetSession, tree: WidgetTreeLayout, onChange: @escaping () -> Void) {
        guard !savingPosition, let screen = NSScreen.screens.first else { return }
        let mouse = NSEvent.mouseLocation
        let key = surface.placement.root
        if dragState?.key != key {
            guard let root = session.layer.widgets.first(where: { $0.id == key }),
                  let startFrame = tree.frames[key] else { return }
            let placement = moved[key] ?? root.position
            let visible = screen.visibleFrame
            let screenFrame = screen.frame
            let target = WidgetLayoutEditor.Target(root.id, placement.area)
            dragState = DragState(key: key, target: target, placement: placement,
                                  mouseOrigin: CGPoint(x: mouse.x - translation.width, y: mouse.y + translation.height),
                                  previousMove: moved[key], startFrame: startFrame, screen: screenFrame, visible: visible)
        }
        guard let state = dragState else { return }
        var targetFrame = CGRect(x: state.startFrame.minX + mouse.x - state.mouseOrigin.x,
                                 y: state.startFrame.minY + mouse.y - state.mouseOrigin.y,
                                 width: state.startFrame.width, height: state.startFrame.height)
        let bounds = state.placement.area == .screen ? state.screen : state.visible
        targetFrame.origin.x = max(bounds.minX, min(targetFrame.minX, bounds.maxX - targetFrame.width))
        targetFrame.origin.y = max(bounds.minY, min(targetFrame.minY, bounds.maxY - targetFrame.height))
        let moved = WidgetLayoutEditor.nearestPlacement(to: targetFrame, screen: state.screen,
                                                       visible: state.visible, basedOn: state.placement)
        self.moved[key] = moved
        if ended { dragState = nil }
        onChange()
        guard ended else { return }
        let original = layoutYAML
        savingPosition = true
        Task { [url = session.layoutURL, target = state.target] in
            defer { savingPosition = false }
            do {
                let updated = try await WidgetLayoutEditor.edit(original, at: url) {
                    try WidgetLayoutEditor.settingPosition(in: $0, target: target, anchor: moved.anchor,
                                                           dx: moved.dx, dy: moved.dy)
                }
                if layoutYAML == original { layoutYAML = updated }
            } catch {
                // A catalog reload may already have replaced the dragged tree.
                if layoutYAML == original {
                    self.moved[key] = state.previousMove
                    onChange()
                }
                let reason = (error as? YAMLError)?.message ?? error.localizedDescription
                saveError.show("Could not save Widga layout. \(reason)", duration: 6)
            }
        }
    }
}
