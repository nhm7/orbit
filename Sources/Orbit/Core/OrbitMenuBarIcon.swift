import AppKit

/// Minimalistic tilted elliptical orbit with a crisp orbiting dot (template image for macOS menu bar).
/// Visually distinct states: filled dot when active, outlined ring dot when idle, plus tiny corner dot when needing attention.
@MainActor
enum OrbitMenuBarIcon {
    private struct CacheKey: Hashable {
        let active: Bool
        let needsAttention: Bool
    }
    private static var cache: [CacheKey: NSImage] = [:]

    static func image(active: Bool, needsAttention: Bool = false) -> NSImage {
        let key = CacheKey(active: active, needsAttention: needsAttention)
        if let cached = cache[key] {
            return cached
        }
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: rect, color: .black, active: active, needsAttention: needsAttention, context: context)
            return true
        }
        img.isTemplate = true
        if needsAttention {
            img.accessibilityDescription = "Orbit — Needs attention"
        } else {
            img.accessibilityDescription = active ? "Orbit — Tools active" : "Orbit"
        }
        cache[key] = img
        return img
    }

    nonisolated static func draw(in rect: CGRect, color: NSColor, active: Bool, needsAttention: Bool = false, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }

        let attentionRect = CGRect(x: rect.maxX - 3.9, y: rect.maxY - 3.9, width: 3.3, height: 3.3)
        if needsAttention {
            context.saveGState()
            context.addRect(rect.insetBy(dx: -1, dy: -1))
            context.addEllipse(in: attentionRect.insetBy(dx: -1.1, dy: -1.1))
            context.clip(using: .evenOdd)
        }

        let s = min(rect.width, rect.height)
        context.saveGState()
        context.translateBy(x: rect.midX, y: rect.midY)
        context.scaleBy(x: s, y: s)
        context.rotate(by: .pi / 7)

        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineWidth(active ? 0.082 : 0.068)

        let dotFrame = CGRect(x: 0.17, y: 0.055, width: 0.25, height: 0.25)
        let cutoutFrame = dotFrame.insetBy(dx: -0.055, dy: -0.055)

        context.saveGState()
        context.addRect(CGRect(x: -1, y: -1, width: 2, height: 2))
        context.addEllipse(in: cutoutFrame)
        context.clip(using: .evenOdd)
        context.strokeEllipse(in: CGRect(x: -0.43, y: -0.26, width: 0.86, height: 0.52))
        context.restoreGState()

        if active {
            context.fillEllipse(in: dotFrame)
        } else {
            context.setLineWidth(0.065)
            context.strokeEllipse(in: dotFrame.insetBy(dx: 0.02, dy: 0.02))
        }
        context.restoreGState()

        if needsAttention {
            context.restoreGState()
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: attentionRect)
        }
    }
}
