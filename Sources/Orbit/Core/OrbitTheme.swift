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

    // Semantic status colors (distinct from tool brand hues)
    static let statusGreen = Color.green
    /// Adaptive amber: deep ochre in Light Mode (readable contrast) and warm amber in Dark Mode.
    static let statusAmber = Color(nsColor: NSColor(name: nil) { appearance in
        let match = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
        if match == .darkAqua || match == .vibrantDark {
            return NSColor(srgbRed: 1.0, green: 0.82, blue: 0.25, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.60, green: 0.40, blue: 0.0, alpha: 1.0)
    })
    static let alertCoral = Color.red

    // Spacing & corner radii
    static let cardRadius: CGFloat = 12
    static let badgeRadius: CGFloat = 8
    static let contentPadding: CGFloat = 20
    static let sectionSpacing: CGFloat = 16
}
