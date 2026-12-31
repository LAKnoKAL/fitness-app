import Observation
import SwiftUI
import TrackerDomain

enum AppTab: String, CaseIterable, Identifiable {
    case today, diary, pills, reports
    var id: Self { self }
}

/// Screens pushed inside the current tab.
enum Route: Hashable {
    case meal(UUID)
    case mealHistory(UUID)
    /// Everything that adds up to one number.
    case contributors(NutrientID, DayRange)
    case activity(LocalDate)
    case batch(UUID)
    case foodLibrary
    case food(UUID)
    case recipe(UUID)
    case weight
    case product(UUID)
    /// Answers of one product or of all, starting at a day when one is given.
    case doseHistory(UUID?, on: LocalDate? = nil)
    case nutrientCoverage(DayRange)
    /// One number of a report, with its days and the records behind them.
    case metric(ReportMetric, ReportPage)
    case goals
}

/// Screens presented over the tabs.
enum AppSheet: Hashable, Identifiable {
    case add(AddStart)
    case settings
    case editMeal(UUID)
    case weightEntry
    case productEditor(UUID?)
    case dose(UUID)
    var id: Self { self }

    /// Closing it by force would throw away something the person is typing.
    var holdsInput: Bool {
        switch self {
        case .add, .editMeal, .weightEntry, .productEditor: true
        case .settings, .dose: false
        }
    }
}

/// How the Add sheet opens.
enum AddStart: Hashable {
    case menu
    case pastMessages
    case camera
    case draft(UUID)
    /// Text typed into the quick field on Today.
    case message(String)
    /// Review of a frequent meal suggested on Today.
    case repeatMeal(UUID)
    /// Review of a copy of one particular entry.
    case copyMeal(UUID)
    /// Review of a portion of something already made or opened.
    case batchPortion(UUID)
}

@Observable
final class Router {
    var tab = AppTab.today
    var sheet: AppSheet? {
        didSet { if sheet == nil, let next = waiting { (waiting, sheet) = (nil, next) } }
    }
    /// Something that asked to be shown while a form was open, for example the dose of a tapped alert.
    private var waiting: AppSheet?
    private var paths: [AppTab: [Route]] = [:]

    subscript(path tab: AppTab) -> [Route] {
        get { paths[tab] ?? [] }
        set { paths[tab] = newValue }
    }

    func push(_ route: Route) { paths[tab, default: []].append(route) }

    func show(_ tab: AppTab, _ route: Route? = nil) {
        sheet = nil
        self.tab = tab
        paths[tab] = route.map { [$0] } ?? []
    }

    func present(_ sheet: AppSheet) { self.sheet = sheet }

    /// Shows a sheet without throwing away what is being typed. With a form open it comes right after it.
    func presentPolitely(_ next: AppSheet) {
        if let sheet, sheet.holdsInput, sheet != next { waiting = next } else { sheet = next }
    }

    func reset() {
        tab = .today
        waiting = nil
        sheet = nil
        paths = [:]
    }
}
