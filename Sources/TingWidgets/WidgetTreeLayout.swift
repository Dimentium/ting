import Foundation
import TingWidga

/// AppKit coordinates throughout. YAML's positive vertical offsets point down.
struct WidgetTreeLayout {
    typealias Position = WidgetDefinition.Placement
    var frames: [String: CGRect] = [:]
    var items: [String: CGRect] = [:]
    var hidden = Set<String>()

    private func point(_ anchor: Position.Anchor, in rect: CGRect) -> CGPoint {
        let x: CGFloat = switch anchor {
        case .topLeft, .centerLeft, .bottomLeft: rect.minX
        case .topRight, .centerRight, .bottomRight: rect.maxX
        default: rect.midX
        }
        let y: CGFloat = switch anchor {
        case .topLeft, .topCenter, .topRight: rect.maxY
        case .bottomLeft, .bottomCenter, .bottomRight: rect.minY
        default: rect.midY
        }
        return CGPoint(x: x, y: y)
    }

    init() {}

    // Evaluate both horizontal exits against the whole parent, including when
    // the attachment point names just one of its blocks.
    private static func avoiding(_ cutout: CGRect, frame: CGRect, idealX: CGFloat, bounds: CGRect,
                                 parent: CGRect?, notch: WidgetLayout.Notch) -> CGRect? {
        guard !frame.isEmpty, frame.maxY > cutout.minY, frame.minY < cutout.maxY,
              frame.maxX > cutout.minX - notch.gap, frame.minX < cutout.maxX + notch.gap else {
            return frame
        }
        func candidate(_ x: CGFloat) -> CGRect? {
            var result = frame
            result.origin.x = x
            guard result.minX >= bounds.minX, result.maxX <= bounds.maxX else { return nil }
            if let parent, !result.intersection(parent).isEmpty { return nil }
            return result
        }
        let left = candidate(cutout.minX - notch.gap - frame.width)
        let right = candidate(cutout.maxX + notch.gap)
        guard let left, let right else { return left ?? right }
        // Compare before rounding so centered odd widths still honor the tie break.
        let dxLeft = idealX - left.minX
        let dxRight = right.minX - idealX
        if dxLeft == dxRight { return notch.tieBreakDirection == .left ? left : right }
        return dxLeft < dxRight ? left : right
    }

    init(_ layer: WidgetLayout, sizes: [String: CGSize],
         screen: CGRect, visible: CGRect, cutout: CGRect? = nil,
         moved: [String: Position] = [:], revealHidden: Bool = false) {
        for p in layer.widgets {
            if !hidden.isEmpty, let parent = p.parentID, hidden.contains(parent) {
                hidden.insert(p.id)
                if !revealHidden { continue }
            }
            let v = p.vertical
            let dimensions = p.content.map { sizes[p.id + ":" + $0] ?? .zero }
            let cross = dimensions.map { v ? $0.width : $0.height }.max() ?? 0
            let lengths = dimensions.map { v ? $0.height : $0.width }
            let length = lengths.reduce(0, +) + CGFloat(max(0, lengths.filter { $0 > 0 }.count - 1)) * p.gap
            let size = v ? CGSize(width: cross, height: length) : CGSize(width: length, height: cross)
            let base: CGRect
            switch p.target {
            case .area(let area): base = area == .screen ? screen : visible
            case .widget(let id): base = frames[id] ?? .zero
            case .block(let id): base = items[id] ?? .zero
            }
            let position = moved[p.id] ?? p.position
            let anchor = position.anchor
            let destination = point(moved[p.id] == nil ? p.point : anchor, in: base)
            let own = point(anchor, in: CGRect(origin: .zero, size: size))
            let idealX = destination.x - own.x + position.dx
            var frame = CGRect(x: idealX.rounded(),
                               y: (destination.y - own.y - position.dy).rounded(), width: size.width, height: size.height)
            if p.root == p.id {
                frame.origin.y = max(base.minY, min(frame.minY, base.maxY - size.height))
                frame.origin.x = max(base.minX, min(frame.minX, base.maxX - size.width))
            }
            if let cutout, !hidden.contains(p.id) {
                let bounds = position.area == .screen ? screen : visible
                if let adjusted = Self.avoiding(cutout, frame: frame, idealX: idealX, bounds: bounds,
                                                 parent: p.parentID.flatMap { frames[$0] }, notch: layer.notch) {
                    frame = adjusted
                } else {
                    hidden.insert(p.id)
                    if !revealHidden { continue }
                    // Make the drag handle reachable even under a physical cutout.
                    frame.origin.y = cutout.minY - frame.height
                }
            }
            frames[p.id] = frame
            var cursor: CGFloat = 0
            for (index, id) in p.content.enumerated() {
                let extent = lengths[index]
                if extent > 0 && cursor > 0 { cursor += p.gap }
                let declared = v ? dimensions[index].width : dimensions[index].height
                let breadth = declared > 0 ? declared : cross
                items[p.id + ":" + id] = v
                    ? CGRect(x: (frame.midX - breadth / 2).rounded(), y: frame.maxY - cursor - extent,
                             width: breadth, height: extent)
                    : CGRect(x: frame.minX + cursor, y: (frame.midY - breadth / 2).rounded(),
                             width: extent, height: breadth)
                cursor += extent
            }
        }
    }
}
