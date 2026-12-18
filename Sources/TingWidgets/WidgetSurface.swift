import SwiftUI
import TingCore
import TingWidga

private extension Color {
    init(widgetHex hex: String) {
        let rgb = RGB(hex: String(hex.prefix(7))) ?? RGB(hex: 0xffffff)
        let alpha = hex.count == 9 ? Double(UInt8(hex.suffix(2), radix: 16) ?? 255) / 255 : 1
        self.init(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: alpha)
    }
}

private struct Typography {
    var name: String?
    var size: Double = 13
    var weight: WidgetDefinition.View.Weight = .regular

    var font: Font {
        let face = name.map { Font.custom($0, fixedSize: size) } ?? .system(size: size)
        switch weight {
        case .regular: return face
        case .medium: return face.weight(.medium)
        case .semibold: return face.weight(.semibold)
        case .bold: return face.weight(.bold)
        }
    }
}

private struct WidgetNode: View {
    let node: WidgetDefinition.View
    let snapshot: WidgetSnapshot
    let inherited: Typography
    let root: WidgetDefinition?
    let inheritedColor: Color

    private var foreground: Color {
        snapshot.style.foreground.map(Color.init(widgetHex:)) ?? inheritedColor
    }

    private var typography: Typography {
        Typography(name: snapshot.style.font ?? inherited.name, size: snapshot.style.fontSize ?? inherited.size,
                   weight: snapshot.style.fontWeight ?? inherited.weight)
    }

    private func items(_ views: [WidgetDefinition.View]) -> some View {
        ForEach(views.indices, id: \.self) { i in
            if !snapshot.children[i].style.hidden {
                WidgetNode(node: views[i], snapshot: snapshot.children[i], inherited: typography, root: nil, inheritedColor: foreground)
                    .layoutPriority(views[i].content == .spacer ? -1 : 0)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch node.content {
        case .text: Text(verbatim: snapshot.text ?? "")
        case .icon(let name): Image(systemName: name)
        case .spacer: Spacer(minLength: 0)
        case .group(.horizontal, let views):
            HStack(spacing: node.gap ?? 0) { items(views) }
        case .group(.vertical, let views):
            VStack(alignment: .leading, spacing: node.gap ?? 0) { items(views) }
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: snapshot.style.radius ?? 0, style: .continuous)
        let style = snapshot.style
        let (width, height) = style.dimensions(for: root)
        content
            .font(typography.font)
            .foregroundStyle(foreground)
            .padding(.vertical, style.verticalPadding ?? 0)
            .padding(.horizontal, style.horizontalPadding ?? 0)
            .frame(width: width.map { CGFloat($0) }, height: height.map { CGFloat($0) }, alignment: root == nil ? .center : .leading)
            .frame(minWidth: root?.width.minimum.map { CGFloat($0) }, maxWidth: root?.width.maximum.map { CGFloat($0) },
                   minHeight: root?.height.minimum.map { CGFloat($0) }, maxHeight: root?.height.maximum.map { CGFloat($0) }, alignment: .leading)
            .background(snapshot.style.background.map(Color.init(widgetHex:)) ?? .clear)
            .clipShape(shape)
            .overlay {
                if let border = style.border {
                    shape.strokeBorder(Color(widgetHex: border), lineWidth: style.borderWidth ?? 1)
                }
            }
            .opacity(snapshot.style.opacity ?? 1)
    }
}

enum WidgetHighlight {
    case neutral, root, linked
    var color: Color {
        switch self {
        case .neutral: .gray
        case .root: .green
        case .linked: .yellow
        }
    }
}

struct WidgetSurface: View {
    let widget: WidgetDefinition
    let snapshot: WidgetSnapshot
    var failure: WidgetRuntimeState?
    var isEditing = false
    var revealed = false
    var highlight: WidgetHighlight = .neutral
    var onHover: ((Bool) -> Void)?
    var onDrag: ((CGSize, Bool) -> Void)?

    var body: some View {
        WidgetNode(node: widget.view, snapshot: snapshot, inherited: Typography(), root: widget, inheritedColor: .white)
            .overlay {
                ZStack {
                    if let failure {
                        FailureHatching(color: failure == .accessibilityRequired ? .red : .orange)
                            .clipShape(RoundedRectangle(cornerRadius: snapshot.style.radius ?? 0, style: .continuous))
                            .allowsHitTesting(false)
                    }
                }
            }
            .widgetDrag(isEditing: isEditing, revealed: revealed, highlight: highlight, hover: onHover, onDrag: onDrag)
    }
}

struct WidgetPlaceholder: View {
    let blocked: Bool
    let needsAccess: Bool
    let isEditing: Bool
    let revealed: Bool
    let highlight: WidgetHighlight
    let onHover: ((Bool) -> Void)?
    let onDrag: ((CGSize, Bool) -> Void)?

    var body: some View {
        Image(systemName: blocked || needsAccess ? "lock.fill" : "exclamationmark.triangle.fill")
            .font(.system(size: 12))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(FailureHatching(color: blocked ? .yellow : .red).background(.black.opacity(0.82)))
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .widgetDrag(isEditing: isEditing, revealed: revealed, highlight: highlight, hover: onHover, onDrag: onDrag)
    }
}

// Hidden styles skip data binding, so a label is safer than rendering
// an incomplete snapshot or inventing a value for an absent field.
struct HiddenBlockLabel: View {
    let id: String
    let highlight: WidgetHighlight
    let onHover: ((Bool) -> Void)?
    let onDrag: ((CGSize, Bool) -> Void)?

    var body: some View {
        Text(verbatim: id).font(.caption).lineLimit(1).foregroundStyle(.white)
            .padding(.leading, 5).padding(.trailing, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(.black, in: RoundedRectangle(cornerRadius: 5))
            .widgetDrag(isEditing: true, revealed: true, highlight: highlight, hover: onHover, onDrag: onDrag)
    }
}

private extension View {
    @ViewBuilder func widgetDrag(isEditing: Bool, revealed: Bool, highlight: WidgetHighlight,
                                 hover: ((Bool) -> Void)?, onDrag: ((CGSize, Bool) -> Void)?) -> some View {
        if isEditing {
            self.opacity(revealed ? 0.55 : 1)
            .overlay(alignment: .trailing) {
                if revealed {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                        .padding(3).background(.black.opacity(0.85), in: Capsule()).padding(.trailing, 2)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(highlight.color, style: StrokeStyle(lineWidth: highlight == .neutral ? 1 : 2,
                                                                      dash: highlight == .neutral ? [4, 3] : []))
                    .allowsHitTesting(false)
            }
            .onHover { hover?($0) }
            .simultaneousGesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { onDrag?($0.translation, false) }
                    .onEnded { onDrag?($0.translation, true) },
                isEnabled: true
            )
        } else { self }
    }
}

private struct FailureHatching: View {
    let color: Color
    var body: some View {
        Canvas { context, size in
            var lines = Path()
            let step: CGFloat = 9
            var start = -size.height
            while start < size.width {
                lines.move(to: CGPoint(x: start, y: 0))
                lines.addLine(to: CGPoint(x: start + size.height, y: size.height))
                start += step
            }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(color.opacity(0.06)))
            context.stroke(lines, with: .color(color.opacity(0.38)), lineWidth: 1.5)
        }
    }
}
