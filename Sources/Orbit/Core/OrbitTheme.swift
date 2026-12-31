import SwiftUI
import AppKit

/// Minimalistic color tokens aligned with Apple Human Interface Guidelines.
/// Tool brand colors stay distinct from semantic status colors.
enum OrbitTheme {
    static let orbitAccent = Color.accentColor
    static let syncBlue = Color.blue
    static let powerOrange = Color.orange
    static let upgradeIndigo = Color.indigo
    static let cleanerTeal = Color.teal

    // Accessible prominent-button fill tints (contrast >= 4.5:1 with white label text in Light & Dark Mode)
    static let syncButtonTint = Color(nsColor: NSColor(name: nil) { appearance in
        if isDark(appearance) {
            return NSColor(srgbRed: 0.14, green: 0.42, blue: 0.88, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.08, green: 0.36, blue: 0.78, alpha: 1.0)
    })
    static let powerButtonTint = Color(nsColor: NSColor(name: nil) { appearance in
        if isDark(appearance) {
            return NSColor(srgbRed: 0.78, green: 0.33, blue: 0.04, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.68, green: 0.28, blue: 0.0, alpha: 1.0)
    })
    static let upgradeButtonTint = Color(nsColor: NSColor(name: nil) { appearance in
        if isDark(appearance) {
            return NSColor(srgbRed: 0.36, green: 0.32, blue: 0.82, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.31, green: 0.27, blue: 0.75, alpha: 1.0)
    })
    static let cleanerButtonTint = Color(nsColor: NSColor(name: nil) { appearance in
        if isDark(appearance) {
            return NSColor(srgbRed: 0.05, green: 0.48, blue: 0.50, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.04, green: 0.42, blue: 0.44, alpha: 1.0)
    })

    // Adaptive indigo text token for badges on tinted backgrounds
    static let upgradeIndigoText = Color(nsColor: NSColor(name: nil) { appearance in
        if isDark(appearance) {
            return NSColor(srgbRed: 0.70, green: 0.68, blue: 1.0, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.26, green: 0.22, blue: 0.68, alpha: 1.0)
    })

    // Semantic status colors (adaptive Light/Dark/High-Contrast for WCAG AA text legibility)
    static let statusGreen = Color(nsColor: NSColor(name: nil) { appearance in
        if isDark(appearance) {
            return NSColor(srgbRed: 0.30, green: 0.85, blue: 0.46, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.08, green: 0.45, blue: 0.20, alpha: 1.0)
    })
    static let statusAmber = Color(nsColor: NSColor(name: nil) { appearance in
        if isDark(appearance) {
            return NSColor(srgbRed: 1.0, green: 0.82, blue: 0.25, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.55, green: 0.36, blue: 0.0, alpha: 1.0)
    })
    static let alertCoral = Color(nsColor: NSColor(name: nil) { appearance in
        if isDark(appearance) {
            return NSColor(srgbRed: 1.0, green: 0.42, blue: 0.38, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.70, green: 0.14, blue: 0.12, alpha: 1.0)
    })

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        let match = appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua,
            .darkAqua,
            .vibrantDark,
            .accessibilityHighContrastAqua,
            .aqua,
            .vibrantLight
        ])
        return match == .accessibilityHighContrastDarkAqua || match == .darkAqua || match == .vibrantDark
    }

    // Spacing & corner radii
    static let cardRadius: CGFloat = 12
    static let badgeRadius: CGFloat = 8
    static let contentPadding: CGFloat = 20
    static let sectionSpacing: CGFloat = 16
}
