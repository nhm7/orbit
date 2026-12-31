import AppKit

/// Minimalistic tilted elliptical orbit with a crisp orbiting dot (template image for macOS menu bar).
/// Automatically adapts to Light/Dark menu bars and never looks like an eye.
enum OrbitMenuBarIcon {
    static func image(active: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: rect, color: .black, active: active, context: context)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = active ? "Orbit — Active" : "Orbit"
        return img
    }

    static func draw(in rect: CGRect, color: NSColor, active: Bool, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }

        let s = min(rect.width, rect.height)
        context.translateBy(x: rect.midX, y: rect.midY)
        context.scaleBy(x: s, y: s)
        context.rotate(by: .pi / 7)

        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineWidth(active ? 0.085 : 0.072)

        // Punch a clean gap around the orbiting dot on the ellipse using even-odd clipping
        let dotFrame = CGRect(x: 0.18, y: 0.06, width: 0.24, height: 0.24)
        let cutoutFrame = dotFrame.insetBy(dx: -0.055, dy: -0.055)

        context.saveGState()
        context.addRect(CGRect(x: -1, y: -1, width: 2, height: 2))
        context.addEllipse(in: cutoutFrame)
        context.clip(using: .evenOdd)
        context.strokeEllipse(in: CGRect(x: -0.43, y: -0.26, width: 0.86, height: 0.52))
        context.restoreGState()

        context.fillEllipse(in: dotFrame)
    }
}
