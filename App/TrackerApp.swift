import SwiftUI

@main
struct TrackerApp: App {
    @State private var app: AppModel
    private let cover = PrivacyCover()

    init() {
        let app = AppModel()
        _app = State(initialValue: app)
        // Not from a screen: an answer on an alert can start the app in the background, where no screen appears.
        Task { await app.open() }
    }

    var body: some Scene {
        WindowGroup {
            RootView().environment(app)
        }
    }
}
