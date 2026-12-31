import SwiftUI

/// Minimalistic color tokens aligned with Apple Human Interface Guidelines.
/// Restraint is intentional: neutral chrome with subtle, meaningful semantic accents.
enum OrbitTheme {
    // Primary brand & semantic accents
    static let orbitAccent = Color(red: 0.24, green: 0.49, blue: 0.92)     // Calm Apple Blue
    static let syncBlue = Color(red: 0.20, green: 0.52, blue: 0.95)        // Cloud Sync
    static let powerAmber = Color(red: 0.88, green: 0.58, blue: 0.16)      // Keep Awake / Cooldown
    static let upgradeIndigo = Color(red: 0.36, green: 0.38, blue: 0.84)   // Upgrades
    static let cleanerMint = Color(red: 0.16, green: 0.67, blue: 0.49)     // Active / Healthy / Clean
    static let alertCoral = Color(red: 0.86, green: 0.30, blue: 0.27)      // Errors / Destructive

    // Spacing & corner radii
    static let cardRadius: CGFloat = 12
    static let badgeRadius: CGFloat = 8
    static let contentPadding: CGFloat = 20
    static let sectionSpacing: CGFloat = 16
}
