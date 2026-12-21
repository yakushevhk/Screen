import SwiftUI

/// Central visual system for the editor chrome.
///
/// The interface is intentionally close to a monochrome professional NLE:
/// pure-black canvas areas, thin hairline separation, no decorative gradients,
/// and white as the single interaction accent. Slightly raised neutral panels
/// preserve hierarchy without breaking the total-black appearance.
enum StudioTheme {
    static let background = Color.black
    static let panel = Color(red: 0.018, green: 0.018, blue: 0.022)
    static let panel2 = Color(red: 0.052, green: 0.052, blue: 0.06)
    static let panel3 = Color(red: 0.105, green: 0.105, blue: 0.12)
    static let stroke = Color.white.opacity(0.115)
    static let hairline = Color.white.opacity(0.075)
    static let accent = Color.white
    static let accentSoft = Color.white.opacity(0.095)
    static let secondaryAccent = Color(white: 0.7)
    static let tertiaryAccent = Color(white: 0.48)
    static let danger = Color(red: 1.0, green: 0.22, blue: 0.27)
    static let textSecondary = Color.white.opacity(0.62)

    static let smallRadius: CGFloat = 10
    static let controlRadius: CGFloat = 14
    static let panelRadius: CGFloat = 20
    static let previewRadius: CGFloat = 28
}
