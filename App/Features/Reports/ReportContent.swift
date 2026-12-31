import SwiftUI
import TrackerDomain

/// One period to report on: its kind, and any day inside it.
nonisolated struct ReportPage: Hashable, Sendable {
    var scope: ReportScope
    var day: LocalDate

    func previous(_ engine: ReportEngine) -> ReportPage {
        ReportPage(scope: scope, day: engine.range(scope, containing: day).start.adding(days: -1))
    }

    /// `nil` when the next period has not started yet.
    func next(_ engine: ReportEngine, today: LocalDate) -> ReportPage? {
        let range = engine.range(scope, containing: day)
        guard range.last < today else { return nil }
        // The rolling window ends on the chosen day, so its next step stops at today.
        let day = scope.period == nil ? range.last.adding(days: range.count) : range.end
        return ReportPage(scope: scope, day: min(day, today))
    }
}

/// A report with the names its rows need. The only place where the app collects what a report is built from.
nonisolated struct ReportContent: Sendable {
    let report: Report
    /// Every reading of the period, from the diary and from Health, with the mean of seven days.
    let weight: WeightTrend
    let productNames: [UUID: String]
    /// What the targets of the report come from.
    let goals: GoalBook
    let products: [MedicationProduct]
    /// Doses of the period alone, with what was taken outside the plan. The report also looks at the time before it.
    let doses: AdherenceReport

    /// Days that Apple Health is asked about: those that have started and the earlier ones they are compared with.
    var healthDays: DayRange { DayRange(start: report.priorRange?.start ?? report.range.start, end: report.elapsed.end) }

    static func load(
        _ page: ReportPage, engine: ReportEngine, preferences: Preferences, health: HealthSnapshot?, from store: StoreEngine
    ) throws -> ReportContent {
        let range = engine.requiredRange(page.scope, containing: page.day)
        let calendar = engine.calendar, now = engine.clock.now
        let instants = RecordQuery(instants: calendar.interval(of: range))
        let products = try store.fetch(MedicationProduct.self).map(\.value)
        let doses = try DoseLedger.load(range, calendar: calendar, from: store)
        let weights = try store.fetch(WeightEntry.self, instants).map(\.value) + (health?.weightEntries ?? [])
        let goals = try GoalBook.load(from: store)
        let input = ReportInput(
            meals: try store.fetch(MealEntry.self, instants).map(\.value),
            reviews: try store.fetch(DayReview.self, RecordQuery(days: range)).map(\.value),
            activity: health?.days ?? [], workouts: health?.workouts ?? [],
            weights: weights,
            goals: goals,
            adherence: AdherenceReport(ledger: doses, range: range, cutoff: now, calendar: calendar).daily,
            supplements: SupplementIntake(range: range, calendar: calendar, ledger: doses, products: products, now: now).days,
            expenditure: preferences.expenditure, profile: preferences.profile
        )
        return ReportContent(
            report: engine.report(page.scope, containing: page.day, from: input),
            weight: WeightTrend(entries: weights, calendar: calendar),
            productNames: Dictionary(products.map { ($0.id, $0.label.name) }, uniquingKeysWith: { first, _ in first }),
            goals: goals, products: products,
            doses: AdherenceReport(ledger: doses, range: engine.range(page.scope, containing: page.day), cutoff: now, calendar: calendar)
        )
    }
}

extension AppModel {
    var reportEngine: ReportEngine { ReportEngine(calendar: calendar, clock: clock) }

    func report(_ page: ReportPage) async throws -> ReportContent {
        let engine = reportEngine, preferences = preferences, health = health.snapshot
        return try await load {
            try ReportContent.load(page, engine: engine, preferences: preferences, health: health, from: $0)
        }
    }

    /// Days of Apple Health behind a report, up to today. A new day asks again, also on a page that stayed open.
    func healthDays(behind page: ReportPage) -> DayRange {
        let needed = reportEngine.requiredRange(page.scope, containing: page.day)
        return DayRange(start: needed.start, end: max(needed.start, min(needed.end, today.adding(days: 1))))
    }
}

/// Totals from Health arrive without a change in the diary.
private struct ReportSubject: Hashable {
    let page: ReportPage
    let health: Date?
}

extension View {
    /// Loads a report, reads the days behind it from Apple Health, and loads it again when either of the two changes.
    func reloadsReport(for page: ReportPage, in app: AppModel, _ action: @escaping () async -> Void) -> some View {
        reloads(for: ReportSubject(page: page, health: app.health.snapshot?.lastRefresh), in: app, action)
            .readsHealth(for: app.healthDays(behind: page), in: app)
    }
}

extension HealthModel {
    /// What can be said about a metric over the days of a report. A day that was never read is not a day without data.
    func state(of metric: ReportMetric, over days: DayRange) -> State {
        let isRead = switch metric {
        case .nutrient, .adherence: false
        case .weight: readsWeight
        default: readsActivity
        }
        guard isRead else { return .notConnected }
        guard days.days.contains(where: { snapshot?[$0] == nil }) else { return state }
        return problem.map(State.problem) ?? .reading
    }
}

/// Says that days are being read, or why they could not be. Once all of them have been read, `otherwise` takes its place.
struct HealthNote<Otherwise: View>: View {
    @Environment(AppModel.self) private var app
    let metric: ReportMetric
    let days: DayRange
    @ViewBuilder let otherwise: Otherwise

    var body: some View {
        switch app.health.state(of: metric, over: days) {
        case .reading:
            HStack(spacing: Space.m) {
                ProgressView()
                Text(tr("health.reading")).foregroundStyle(.inkSoft)
            }
            .padding(.vertical, Space.m)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("report.reading")
        case .problem(let problem) where problem != .unavailable:
            Notice(.caution, problem.text, actionTitle: tr("common.retry")) { Task { await app.health.show(days) } }
                .padding(.vertical, Space.s)
        default: otherwise
        }
    }
}

extension HealthNote where Otherwise == EmptyView {
    init(metric: ReportMetric, days: DayRange) { self.init(metric: metric, days: days) { EmptyView() } }
}
