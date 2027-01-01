import SwiftUI

/// The app is set like the label on a package of food: ink on paper, heavy rules above what matters, names on the
/// left and numbers on the right. No cards, gradients, shadows or glass of our own. See docs/DESIGN.md.
enum Theme {
    static let paper = Color(light: 0xFFFFFF, dark: 0x0E110F)
    /// Things that can be filled in or picked.
    static let raised = Color(light: 0xEFF1ED, dark: 0x1B201D)
    static let ink = Color(light: 0x161A17, dark: 0xF1F4F0)
    static let inkSoft = Color(light: 0x59615B, dark: 0xA2ABA4)
    static let hairline = Color(light: 0xD3D8D2, dark: 0x343B36)
    /// Herb green, the colour of dill and of a pharmacy cross. Marks only what can be tapped or is chosen.
    static let accent = Color(light: 0x1E6B3A, dark: 0x86D197)
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x0E110F)
    /// Track of a switch that is on. The white knob needs a darker green than text does.
    static let switchOn = Color(light: 0x1E6B3A, dark: 0x3C9A5B)
    /// Fired clay: energy that leaves the body, anything that needs a look, and a button that removes or stops something.
    /// Never a verdict on food.
    static let clay = Color(light: 0xA2431B, dark: 0xF0A27A)
}

/// The only gaps in the app.
enum Space {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 40
}

/// The only corners in the app. What sits inside a panel uses the smaller one.
enum Radius {
    static let control: CGFloat = 8
    static let panel: CGFloat = 12
}

extension Color {
    /// SwiftUI resolves colours on its render thread too, so nothing here may be tied to the main actor.
    nonisolated init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        })
    }
}

extension ShapeStyle where Self == Color {
    static var ink: Color { Theme.ink }
    static var inkSoft: Color { Theme.inkSoft }
}
