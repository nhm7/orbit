import SwiftUI

/// Minimalistic color tokens aligned with Apple Human Interface Guidelines.
/// Tool brand colors stay distinct from semantic status colors (healthy/warning/error).
enum OrbitTheme {
    // Brand & tool accents
    static let orbitAccent = Color.accentColor
    static let syncBlue = Color.blue
    static let powerOrange = Color.orange
    static let upgradeIndigo = Color.indigo
    static let cleanerTeal = Color.teal

    // Semantic status colors
    static let statusGreen = Color.green
    static let statusAmber = Color.orange
    static let alertCoral = Color.red

    // Spacing & corner radii
    static let cardRadius: CGFloat = 12
    static let badgeRadius: CGFloat = 8
    static let contentPadding: CGFloat = 20
    static let sectionSpacing: CGFloat = 16
}
