import SwiftUI

/// Hides the diary in the app switcher. iOS keeps a picture of the last screen on disk, and nobody needs to see pills,
/// weight or meals in it.
final class PrivacyCover: NSObject {
    private var covers: [ObjectIdentifier: UIWindow] = [:]

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(cover), name: UIScene.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(uncover), name: UIScene.willEnterForegroundNotification, object: nil)
    }

    /// The system takes its picture right after this returns, so the cover is a window that is there at once.
    @objc private func cover(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene else { return }
        // A theme picked in the app is set on its windows, and this one is new.
        let style = scene.windows.first?.overrideUserInterfaceStyle ?? .unspecified
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.windowLevel = .alert + 1
        window.backgroundColor = UIColor(Theme.paper)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.backgroundColor = UIColor(Theme.paper)
        window.isHidden = false
        window.layoutIfNeeded()
        covers[ObjectIdentifier(scene)] = window
    }

    @objc private func uncover(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene else { return }
        covers.removeValue(forKey: ObjectIdentifier(scene))?.isHidden = true
    }
}
