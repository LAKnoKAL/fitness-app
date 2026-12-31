import SwiftUI

extension Appearance {
    /// Windows are set directly: `preferredColorScheme` leaves an open sheet behind when going back to `system`.
    func apply() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }
}
