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

    // Semantic status colors (adaptive Light/Dark contrast for WCAG AA text legibility)
    static let statusGreen = Color(nsColor: NSColor(name: nil) { appearance in
        let match = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
        if match == .darkAqua || match == .vibrantDark {
            return NSColor(srgbRed: 0.30, green: 0.85, blue: 0.46, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.08, green: 0.45, blue: 0.20, alpha: 1.0)
    })
    static let statusAmber = Color(nsColor: NSColor(name: nil) { appearance in
        let match = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
        if match == .darkAqua || match == .vibrantDark {
            return NSColor(srgbRed: 1.0, green: 0.82, blue: 0.25, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.55, green: 0.36, blue: 0.0, alpha: 1.0)
    })
    static let alertCoral = Color(nsColor: NSColor(name: nil) { appearance in
        let match = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
        if match == .darkAqua || match == .vibrantDark {
            return NSColor(srgbRed: 1.0, green: 0.42, blue: 0.38, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.70, green: 0.14, blue: 0.12, alpha: 1.0)
    })

    // Spacing & corner radii
    static let cardRadius: CGFloat = 12
    static let badgeRadius: CGFloat = 8
    static let contentPadding: CGFloat = 20
    static let sectionSpacing: CGFloat = 16
}
