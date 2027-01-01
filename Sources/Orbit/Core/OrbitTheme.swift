import SwiftUI
import AppKit

/// Minimalistic color tokens aligned with Apple Human Interface Guidelines.
/// Tool brand colors stay distinct from semantic status colors.
enum OrbitTheme {
    static let syncBlue = Color.blue
    static let powerOrange = Color.orange
    static let upgradeIndigo = Color.indigo
    static let cleanerTeal = Color.teal

    // Accessible prominent-button fill tints (contrast >= 4.5:1 with white label text in Light & Dark Mode)
    static let syncButtonTint = adaptive(
        light: (0.08, 0.36, 0.78),
        dark: (0.14, 0.42, 0.88)
    )
    static let powerButtonTint = adaptive(
        light: (0.68, 0.28, 0.0),
        dark: (0.72, 0.30, 0.02)
    )
    static let upgradeButtonTint = adaptive(
        light: (0.31, 0.27, 0.75),
        dark: (0.36, 0.32, 0.82)
    )
    static let cleanerButtonTint = adaptive(
        light: (0.04, 0.42, 0.44),
        dark: (0.05, 0.48, 0.50)
    )
    static let destructiveButtonTint = adaptive(
        light: (0.70, 0.14, 0.12),
        dark: (0.72, 0.16, 0.14)
    )

    // Adaptive indigo text token for badges on tinted backgrounds
    static let upgradeIndigoText = adaptive(
        light: (0.26, 0.22, 0.68),
        dark: (0.70, 0.68, 1.0)
    )

    // Semantic status colors (adaptive Light/Dark/High-Contrast for WCAG AA text legibility)
    static let statusGreen = adaptive(
        light: (0.08, 0.45, 0.20),
        dark: (0.30, 0.85, 0.46)
    )
    static let statusAmber = adaptive(
        light: (0.50, 0.32, 0.0),
        dark: (1.0, 0.82, 0.25)
    )
    static let alertCoral = adaptive(
        light: (0.70, 0.14, 0.12),
        dark: (1.0, 0.44, 0.40)
    )

    private static func adaptive(
        light: (CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = isDark(appearance) ? dark : light
            return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
        })
    }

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
