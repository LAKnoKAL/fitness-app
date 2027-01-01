import Foundation
import TrackerDomain
import TrackerStore

/// Where data lives and which clock is used. Test switches exist only in debug builds.
struct LaunchConfiguration {
    var storeDirectory: URL
    var clock: any TimeSource = SystemTimeSource()
    var language: AppLanguage?
    var appearance: Appearance?
    /// Name of a synthetic data set to load into an empty store.
    var demo: String?
    /// Screen to show at once, for screenshots.
    var screen: String?
    /// Replaces Health, notifications and recognition with predictable stand-ins.
    var usesFakeServices = false
    /// How the food server is reached. Tests answer from memory.
    var serverTransport = URLSessionConfiguration.ephemeral
    var resetsStore = false
    /// Writes over the diary once, before it is opened: what a file looks like after its storage went bad.
    var damagesStore = false

    static func current() -> LaunchConfiguration {
        let support = URL.applicationSupportDirectory
        var configuration = LaunchConfiguration(storeDirectory: support.appending(path: "Diary", directoryHint: .isDirectory))
        #if DEBUG
        let defaults = UserDefaults.standard
        if let name = defaults.string(forKey: "uiTestStore") {
            configuration.storeDirectory = support.appending(path: "UITest-" + name, directoryHint: .isDirectory)
            configuration.usesFakeServices = true
        }
        configuration.resetsStore = defaults.bool(forKey: "uiTestReset")
        configuration.damagesStore = defaults.bool(forKey: "uiTestDamage") && configuration.usesFakeServices
        configuration.appearance = defaults.string(forKey: "uiTestAppearance").flatMap(Appearance.init(rawValue:))
        configuration.screen = defaults.string(forKey: "uiTestScreen")
        configuration.demo = defaults.string(forKey: "uiTestDemo")
        configuration.language = defaults.string(forKey: "uiTestLanguage").flatMap(AppLanguage.init(rawValue:))
        if let text = defaults.string(forKey: "uiTestNow"), text.count == 16,
           let day = LocalDate(iso: String(text.prefix(10))), let time = LocalTime(text: String(text.suffix(5))) {
            configuration.clock = OffsetTimeSource(startingAt: ReportingCalendar().instant(on: day, at: time))
        }
        #endif
        return configuration
    }
}

/// Runs at normal speed from a chosen moment, so UI tests see stable dates.
nonisolated struct OffsetTimeSource: TimeSource {
    private let offset: TimeInterval
    init(startingAt start: Date) { offset = start.timeIntervalSinceNow }
    var now: Date { Date().addingTimeInterval(offset) }
}
