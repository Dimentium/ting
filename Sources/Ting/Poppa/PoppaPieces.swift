// One Poppa piece's layer: a drawn shape, or an emoji picture. Paths are in a 12 pt box, y up.
import TingCore
import AppKit
import QuartzCore

@MainActor
enum PoppaPieces {
    private static let emojiSize: CGFloat = 22
    /// The pictures of the last burst's size; another size starts over.
    private static var images: [String: CGImage] = [:]
    private static var imagesScale: CGFloat = 0

    /// An emoji drawn once at 2x the piece size, then shared by every piece showing it.
    static func image(_ emoji: String, size scale: CGFloat) -> CGImage? {
        if scale != imagesScale {
            images = [:]
            imagesScale = scale
        }
        if let image = images[emoji] { return image }
        let text = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: emojiSize * 0.8)])
        let size = NSSize(width: emojiSize, height: emojiSize)
        let image = NSImage(size: size, flipped: false) { rect in
            let fit = text.size()
            text.draw(at: NSPoint(x: (rect.width - fit.width) / 2, y: (rect.height - fit.height) / 2))
            return true
        }
        // The hint alone sets the pixels: a larger rect would multiply with it.
        var rect = NSRect(origin: .zero, size: size)
        let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: AffineTransform(scale: 2 * scale)])
        images[emoji] = cg
        return cg
    }

    /// An emoji piece, at 75–115% size.
    static func layer(_ image: CGImage) -> CALayer {
        let layer = CALayer()
        let side = emojiSize * .random(in: 0.75...1.15)
        layer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        layer.contents = image
        layer.contentsGravity = .resizeAspect
        return layer
    }

    static func layer(_ shape: PoppaSettings.Shape, color: CGColor) -> CALayer {
        switch shape {
        case .mixed: return layer(Int.random(in: 0..<4) == 0 ? .dots : .paper, color: color)
        case .paper: return rect(width: .random(in: 10...14), height: .random(in: 5...7), corner: 1, color: color)
        case .dots: return rect(width: 8, height: 8, corner: 4, color: color)
        case .streamers: return rect(width: .random(in: 3...4), height: .random(in: 20...30), corner: 1.5, color: color)
        case .stars: return path(star, color: color)
        case .hearts: return path(heart, color: color)
        // Emoji pieces come through `layer(_ image:)`; a picture that cannot be drawn falls back to paper.
        case .emoji: return layer(.paper, color: color)
        }
    }

    private static func rect(width: CGFloat, height: CGFloat, corner: CGFloat, color: CGColor) -> CALayer {
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        layer.cornerRadius = corner
        layer.backgroundColor = color
        return layer
    }

    private static func path(_ path: CGPath, color: CGColor) -> CALayer {
        let layer = CAShapeLayer()
        layer.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
        layer.path = path
        layer.fillColor = color
        return layer
    }

    private static let star: CGPath = {
        let path = CGMutablePath()
        for i in 0..<10 {
            let radius: CGFloat = i.isMultiple(of: 2) ? 6.5 : 2.8
            let angle = CGFloat.pi / 2 + CGFloat(i) * .pi / 5
            let point = CGPoint(x: 6 + cos(angle) * radius, y: 6 + sin(angle) * radius)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }()

    private static let heart: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 6, y: 1))
        path.addCurve(to: CGPoint(x: 0.5, y: 7.5), control1: CGPoint(x: 4, y: 3.2), control2: CGPoint(x: 0.5, y: 5.3))
        path.addCurve(to: CGPoint(x: 6, y: 9.5), control1: CGPoint(x: 0.5, y: 11.2), control2: CGPoint(x: 5, y: 11.6))
        path.addCurve(to: CGPoint(x: 11.5, y: 7.5), control1: CGPoint(x: 7, y: 11.6), control2: CGPoint(x: 11.5, y: 11.2))
        path.addCurve(to: CGPoint(x: 6, y: 1), control1: CGPoint(x: 11.5, y: 5.3), control2: CGPoint(x: 8, y: 3.2))
        path.closeSubpath()
        return path
    }()
}
