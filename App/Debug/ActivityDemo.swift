#if DEBUG
import Foundation
import SwiftUI
import TrackerDomain
import TrackerStore

/// Synthetic activity data and screens for UI tests and screenshots. Apple Health itself is never touched here.
enum ActivityDemo {
    /// Stands in for Apple Health in every test launch. Empty until a demo fills it.
    static var reader = FakeHealthReader()

    /// Test launches keep their own choices and forget them together with the test diary.
    private static let choices: UserDefaults = {
        let name = "demo.health", choices = UserDefaults(suiteName: name) ?? .standard
        if UserDefaults.standard.bool(forKey: "uiTestReset") { choices.removePersistentDomain(forName: name) }
        return choices
    }()

    static func source() -> HealthSource {
        HealthSource(reader: reader, cache: InMemoryHealthCache(), choices: choices) {}
    }

    /// Adds to the ordinary week of `DemoData`. With `-uiTestHealth new` nobody has connected Health yet.
    nonisolated static func load(into database: DiaryDatabase, today: LocalDate, calendar: ReportingCalendar, now: Date) async throws {
        let filled = FakeHealthReader()
        for day in days { day.record(in: filled, today: today, calendar: calendar, now: now) }
        weigh(weights, in: filled, today: today, calendar: calendar)
        await MainActor.run {
            reader = filled
            choices.set(UserDefaults.standard.string(forKey: "uiTestHealth") != "new", forKey: "health.readsActivity")
        }
        try await database.update { _ in
            var transaction = DiaryTransaction(action: .setGoal, isUserVisible: false)
            try transaction.create(GoalRevision(
                metric: .weight, period: .day, target: GoalTarget(.about, 80), effectiveFrom: today.adding(days: -40), createdAt: now
            ))
            return transaction
        }
    }

    private nonisolated static func weigh(
        _ weights: [(offset: Int, kilograms: Rational)], in reader: FakeHealthReader, today: LocalDate, calendar: ReportingCalendar
    ) {
        for (offset, kilograms) in weights {
            reader.add(HealthBodyMass(instant: calendar.instant(on: today.adding(days: offset), at: at(7, 5)), kilograms: kilograms))
        }
    }

    // MARK: Screens

    /// Opens a screen by name. Returns false when the name belongs to somebody else.
    static func open(_ name: String, in app: AppModel) async -> Bool {
        let router = app.router
        switch name {
        case "activity":
            // Yesterday is over and complete: 2000 at rest plus 600 active, 350 of them in a workout.
            await setProfile(BodyProfile.example, .formula(activityFactor: "1.375"), in: app)
            router.push(.activity(app.today.adding(days: -1)))
        case "activityToday": router.push(.activity(app.today))
        case "activityPartial": router.push(.activity(app.today.adding(days: -4)))
        case "activityPhone":
            // An iPhone without a watch: steps and active energy, but nothing at rest.
            reader.hiddenMetrics = [.restingEnergy]
            await reconnect(app)
            router.push(.activity(app.today.adding(days: -1)))
        case "activityGap":
            // A watch that lay on its charger for two hours yesterday.
            var yesterday = days[1]
            yesterday.charging = [14, 22]
            await replace(app) { yesterday.record(in: $0, today: app.today, calendar: app.calendar, now: app.clock.now) }
            router.push(.activity(app.today.adding(days: -1)))
        case "activityLate":
            // Dinner is in, and the last hour of the watch is not.
            await logDinner(in: app)
            router.push(.activity(app.today))
        case "activityNight", "activityMorningAfter":
            let evening = app.calendar.instant(on: app.today.adding(days: -2), at: at(23, 30))
            reader.add(HealthWorkout(
                start: evening, end: evening.addingTimeInterval(3600), activityCode: 37, kilocalories: 350, meters: 9400
            ))
            await reconnect(app)
            router.push(.activity(app.today.adding(days: name == "activityNight" ? -2 : -1)))
        case "activityNoWorkouts":
            reader.hiddenMetrics = [.workouts]
            await reconnect(app)
            router.push(.activity(app.today.adding(days: -1)))
        case "activityLimited":
            // Only the history since yesterday noon was shared.
            let noon = app.calendar.instant(on: app.today.adding(days: -1), at: .noon)
            reader.readableFrom = [.activeEnergy: noon, .restingEnergy: noon]
            await reconnect(app)
            router.push(.activity(app.today.adding(days: -1)))
        case "activityOffline":
            try? await app.health.disconnectActivity(in: app)
            await setProfile(BodyProfile(), .formula(activityFactor: 1), in: app)
            router.push(.activity(app.today))
        case "energyCards":
            present(LabelPage { ForEach([0, -1, -4], id: \.self) { EnergyCard(day: app.today.adding(days: $0)) } }, in: app)
        case "energyCardNew":
            try? await app.health.disconnectActivity(in: app)
            present(LabelPage { EnergyCard(day: app.today) }, in: app)
        case "energyCardPhone":
            reader.hiddenMetrics = [.restingEnergy]
            await reconnect(app)
            present(LabelPage { EnergyCard(day: app.today) }, in: app)
        case "energyCardProblem":
            // Read once, and refused since.
            while app.health.snapshot?[app.today] == nil { try? await Task.sleep(for: .milliseconds(100)) }
            reader.failure = .failed(code: 3)
            await app.health.refresh(DayRange(day: app.today))
            present(LabelPage { EnergyCard(day: app.today) }, in: app)
        case "energyCardEstimate":
            try? await app.health.disconnectActivity(in: app)
            await setProfile(BodyProfile.example, .formula(activityFactor: 1), in: app)
            present(LabelPage { EnergyCard(day: app.today) }, in: app)
        case "healthIntro":
            try? await app.health.disconnectActivity(in: app)
            present(HealthAccessSheet(), in: app)
        case "healthAccess": present(HealthAccessSheet(), in: app)
        case "healthEmpty":
            reader.hiddenMetrics = Set(HealthMetric.allCases)
            await reconnect(app)
            router.push(.activity(app.today))
        case "healthLocked", "healthFailed":
            reader.failure = name == "healthLocked" ? .deviceLocked : .failed(code: 3)
            await reconnect(app)
            router.push(.activity(app.today))
        case "healthRecovers":
            await recover(app)
            router.push(.activity(app.today.adding(days: -1)))
        case "weightTrend": router.show(.diary, .weight)
        case "weightHealth":
            try? await app.health.setReadsWeight(true, in: app)
            router.show(.diary, .weight)
        case "weightFew":
            await keepNewestWeights(2, in: app)
            router.show(.diary, .weight)
        case "weightEarlierDay":
            app.selectedDay = app.today.adding(days: -2)
            router.show(.diary, .weight)
        case "weightOld":
            // Everything the scale wrote is older than the month on the chart.
            await keepNewestWeights(0, in: app)
            await replace(app) { weigh(weights.filter { $0.offset < -42 }, in: $0, today: app.today, calendar: app.calendar) }
            try? await app.health.setReadsWeight(true, in: app)
            router.show(.diary, .weight)
        case "weightNotRead":
            // Only weight is connected, and Health answers with an error.
            await keepNewestWeights(0, in: app)
            try? await app.health.disconnectActivity(in: app)
            reader.failure = .failed(code: 3)
            try? await app.health.setReadsWeight(true, in: app)
            router.show(.diary, .weight)
        case "weightNone":
            await keepNewestWeights(0, in: app)
            router.show(.diary, .weight)
        case "expenditure":
            await setProfile(BodyProfile.example, .formula(activityFactor: "1.375"), in: app)
            present(SettingsSample { ExpenditureSettings() }, in: app)
        case "expenditureMissing":
            await setProfile(BodyProfile(), .formula(activityFactor: 1), in: app)
            present(SettingsSample { ExpenditureSettings() }, in: app)
        default: return false
        }
        return true
    }

    /// Shows something that is normally reached by tapping.
    private static func present(_ view: some View, in app: AppModel) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let host = UIHostingController(rootView: view.labelStyles().environment(app).environment(\.locale, Localizer.locale))
        host.modalPresentationStyle = .fullScreen
        scenes.first?.keyWindow?.rootViewController?.present(host, animated: false)
    }

    private static func reconnect(_ app: AppModel) async {
        try? await app.health.disconnectActivity(in: app)
        try? await app.health.connectActivity(in: app)
    }

    /// Starts over with another set of samples.
    private static func replace(_ app: AppModel, fill: (FakeHealthReader) -> Void) async {
        reader = FakeHealthReader()
        fill(reader)
        await reconnect(app)
    }

    private static func logDinner(in app: AppModel) async {
        let zoneID = app.calendar.zoneID, now = app.clock.now
        let instant = MealSlot.dinner.instant(on: app.today, isPlan: false, now: now, in: app.calendar)
        _ = try? await app.update { _ in
            var transaction = DiaryTransaction(action: .logMeal, isUserVisible: false)
            try transaction.create(MealEntry(
                slot: .dinner, state: .consumed, instant: instant, zoneID: zoneID,
                timePrecision: .mealSlot, components: [MealComponent(food: DemoData.fish, quantity: EnteredQuantity(300, .gram))],
                confirmedAt: now
            ))
            return transaction
        }
    }

    /// The phone is locked and the feed breaks. After the unlock both have to come back without a tap, and so does
    /// what a watch delivers late.
    private static func recover(_ app: AppModel) async {
        reader.failure = .deviceLocked
        await reconnect(app)
        let reader = reader, day = app.today.adding(days: -1), evening = app.calendar.instant(on: day, at: at(21, 0))
        Task {
            // A busy simulator needs its time to look at the locked state.
            try? await Task.sleep(for: .seconds(15))
            reader.breakFeed(with: .deviceLocked)
            reader.failure = nil
            while app.health.snapshot?[day] == nil { try? await Task.sleep(for: .seconds(1)) }
            try? await Task.sleep(for: .seconds(4))
            reader.add(.init(.activeEnergy, 50, over: evening...evening.addingTimeInterval(1800)))
        }
    }

    private static func setProfile(_ profile: BodyProfile, _ model: ExpenditureModel, in app: AppModel) async {
        try? await app.changePreferences {
            $0.profile = profile
            $0.expenditure = model
        }
    }

    private static func keepNewestWeights(_ count: Int, in app: AppModel) async {
        _ = try? await app.update { store in
            var transaction = DiaryTransaction(action: .deleteWeight, isUserVisible: false)
            for entry in try store.fetch(WeightEntry.self).sorted(by: { $0.value.instant > $1.value.instant }).dropFirst(count) {
                try transaction.delete(entry)
            }
            return transaction
        }
    }
}

private struct SettingsSample<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { NavigationStack { LabelList { content } } }
}

private extension BodyProfile {
    /// Nobody in particular.
    static var example: BodyProfile {
        var profile = BodyProfile()
        profile.birthYear = 1990
        profile.heightCentimeters = 178
        profile.weightKilograms = 83
        profile.coefficient = .male
        return profile
    }
}

/// One day as a watch would record it.
private nonisolated struct DemoDay {
    /// Movement between two times, with what it burned.
    struct Block {
        let from: LocalTime, to: LocalTime
        let kilocalories: Rational, steps: Rational
        var minutes: Rational = 0
        /// Health's activity type when the block was recorded as a workout.
        var workout: Int?
        var meters: Rational?
        var pause: TimeInterval = 0
    }

    let offset: Int
    /// For 24 hours. The hours before `wornFrom` and those on the charger are missing.
    let resting: Rational
    var wornFrom = LocalTime.midnight
    var charging: Set<Int> = []
    let blocks: [Block]

    func record(in reader: FakeHealthReader, today: LocalDate, calendar: ReportingCalendar, now: Date) {
        let date = today.adding(days: offset), interval = calendar.interval(of: date)
        let end = min(interval.upperBound, now), worn = calendar.instant(on: date, at: wornFrom)
        var hour = interval.lowerBound
        while hour < end {
            let next = min(hour.addingTimeInterval(3600), interval.upperBound)
            if hour >= worn, next <= end, !charging.contains(calendar.localTime(of: hour).hour) {
                reader.add(.init(.restingEnergy, resting / 24, over: hour...next))
            }
            hour = next
        }
        for block in blocks {
            let span = calendar.instant(on: date, at: block.from)...calendar.instant(on: date, at: block.to)
            guard span.upperBound <= end, span.lowerBound >= worn else { continue }
            reader.add(.init(.activeEnergy, block.kilocalories, over: span))
            reader.add(.init(.steps, block.steps, over: span))
            if block.minutes.isPositive { reader.add(.init(.exerciseMinutes, block.minutes, over: span)) }
            if let code = block.workout {
                let length = span.upperBound.timeIntervalSince(span.lowerBound)
                reader.add(HealthWorkout(
                    start: span.lowerBound, end: span.upperBound, activityCode: code, kilocalories: block.kilocalories,
                    meters: block.meters, recordedTime: length - block.pause
                ))
            }
        }
    }
}

private nonisolated func at(_ hour: Int, _ minute: Int) -> LocalTime { LocalTime(hour: hour, minute: minute)! }

private nonisolated let toWork = DemoDay.Block(from: at(8, 45), to: at(9, 15), kilocalories: 110, steps: 3100, minutes: 14)
private nonisolated let atNoon = DemoDay.Block(from: at(12, 50), to: at(13, 15), kilocalories: 60, steps: 1700, minutes: 6)
private nonisolated let homeward = DemoDay.Block(from: at(17, 20), to: at(17, 50), kilocalories: 80, steps: 2300, minutes: 9)

/// Yesterday adds up to the numbers everybody checks: 2000 + 600 = 2600, with a 350 kcal workout inside the 600.
private nonisolated let days: [DemoDay] = [
    DemoDay(offset: 0, resting: 2000, blocks: [toWork, atNoon, homeward]),
    DemoDay(offset: -1, resting: 2000, blocks: [
        toWork, atNoon, homeward,
        .init(from: at(18, 0), to: at(19, 30), kilocalories: 350, steps: 1000, minutes: 62, workout: 50, pause: 480),
    ]),
    DemoDay(offset: -2, resting: 1980, blocks: [toWork, homeward, .init(from: at(20, 0), to: at(20, 45), kilocalories: 210, steps: 1100)]),
    DemoDay(offset: -3, resting: 1990, blocks: [atNoon, homeward, .init(from: at(10, 0), to: at(11, 0), kilocalories: 180, steps: 900)]),
    DemoDay(offset: -4, resting: 1980, wornFrom: at(10, 0), blocks: [atNoon, homeward]),
    DemoDay(offset: -5, resting: 2010, blocks: [
        .init(from: at(6, 50), to: at(7, 35), kilocalories: 410, steps: 6200, minutes: 45, workout: 37, meters: 5620),
        toWork, atNoon,
    ]),
    DemoDay(offset: -6, resting: 1995, blocks: [
        .init(from: at(15, 0), to: at(15, 50), kilocalories: 170, steps: 4900, minutes: 28, workout: 52, meters: 3900), homeward,
        .init(from: at(19, 0), to: at(19, 35), kilocalories: 120, steps: 300, minutes: 20, workout: 57),
    ]),
    DemoDay(offset: -7, resting: 1990, blocks: [toWork, atNoon, homeward]),
    DemoDay(offset: -8, resting: 2005, blocks: [
        toWork, homeward, .init(from: at(18, 0), to: at(19, 20), kilocalories: 330, steps: 900, minutes: 58, workout: 50),
    ]),
    DemoDay(offset: -9, resting: 1985, blocks: [toWork, atNoon, homeward]),
    DemoDay(offset: -10, resting: 1990, blocks: [toWork, homeward]),
]

/// A scale that writes to Health: once a week for most of a year, then on days without a typed entry.
private nonisolated let weights: [(offset: Int, kilograms: Rational)] =
    stride(from: -350, through: -21, by: 7).map { ($0, "84.2" + Rational(-$0 - 21, 70) + ($0 % 2 == 0 ? "0.2" : "-0.1")) }
        + [(-15, "84.0"), (-12, "83.8"), (-9, "83.7"), (-7, "83.4"), (-5, "83.2"), (-2, "83.0"), (0, "82.8")]
#endif
