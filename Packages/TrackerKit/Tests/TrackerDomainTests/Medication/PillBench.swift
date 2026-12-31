import Foundation
import Testing
@testable import TrackerDomain

/// A diary with a movable clock and phone zone, for everything about pills.
final class PillBench {
    let clock: TestClock
    let backend = InMemoryBackend()
    let engine: StoreEngine
    var zone: TimeZone
    var preferences = Preferences()
    private var ids: Random

    init(_ iso: String = "2026-12-21", _ time: String = "06:00", zone: String = "Europe/Kyiv", seed: UInt64 = 1) {
        ids = Random(seed: seed)
        self.zone = TimeZone(identifier: zone)!
        clock = TestClock(at(iso, time, ReportingCalendar(zoneID: zone)))
        engine = StoreEngine(backend: backend, clock: clock)
    }

    var calendar: ReportingCalendar { ReportingCalendar(zoneID: zone.identifier) }
    var editor: MedicationEditor { MedicationEditor(reader: engine, clock: clock, deviceZone: zone) }
    var planner: OccurrencePlanner { OccurrencePlanner(reader: engine, clock: clock, deviceZone: zone) }
    var recorder: DoseRecorder { DoseRecorder(reader: engine, clock: clock, zoneID: zone.identifier) }
    var reminders: ReminderPlanner {
        ReminderPlanner(reader: engine, clock: clock, deviceZone: zone, preferences: preferences)
    }

    /// Wall time in the phone's current zone.
    func moment(_ iso: String, _ time: String) -> Date { at(iso, time, calendar) }
    func go(_ iso: String, _ time: String) { clock.now = moment(iso, time) }

    @discardableResult
    func apply(_ transaction: DiaryTransaction?) throws -> TransactionReceipt? {
        try transaction.map { try engine.apply($0) }
    }

    @discardableResult
    func refresh() throws -> TransactionReceipt? { try apply(try planner.refresh()) }

    // MARK: Setting up

    /// Identifiers decide the order of equal times, so they repeat too. Otherwise a test could fail only sometimes.
    func id() -> UUID { StableID.make("bench", String(ids.next())) }

    func product(
        _ name: String = "Препарат", category: ProductLabel.Category = .medication, panel: IngredientPanel? = nil,
        stock: Rational? = nil, threshold: Rational? = nil
    ) throws -> MedicationProduct {
        let product = MedicationProduct(
            id: id(), label: ProductLabel(category: category, name: name, form: .tablet, unit: .tablet, panel: panel),
            stock: stock.map { _ in StockTracking(refillThreshold: threshold) }
        )
        try apply(try editor.save(product))
        if let stock {
            try apply(try editor.addStock(StockEntry(
                id: id(), productID: product.id, change: .count, units: stock, instant: clock.now
            )))
        }
        return product
    }

    func plan(
        _ times: [String], units: Rational = 1, _ recurrence: Recurrence = .daily, from first: String? = nil,
        through last: String? = nil, zone: ScheduleZone? = nil, reminders: Bool = true
    ) -> SchedulePlan {
        SchedulePlan(
            recurrence: recurrence, slots: times.map { DoseSlot(id: id(), time: LocalTime(text: $0)!, units: units) },
            firstDay: first.map(day) ?? calendar.localDate(of: clock.now), lastDay: last.map(day),
            zone: zone ?? .fixed(self.zone.identifier), remindersEnabled: reminders
        )
    }

    /// Saves a schedule and returns its identifier.
    func schedule(_ plan: SchedulePlan, for product: MedicationProduct) throws -> UUID {
        let id = id()
        try apply(try editor.addSchedule(plan, productID: product.id, scheduleID: id).transaction)
        return id
    }

    func currentPlan(_ scheduleID: UUID) throws -> SchedulePlan {
        try #require(try revisions(scheduleID).last).plan
    }

    func revisions(_ scheduleID: UUID) throws -> [ScheduleRevision] {
        try engine.fetch(ScheduleRevision.self, RecordQuery(linkedTo: scheduleID)).map(\.value)
            .sorted { $0.revision < $1.revision }
    }

    /// Takes over everything another phone has, the way a person would who picks the file's version each time. `nil`
    /// when the file brings nothing new.
    func importEverything(from other: PillBench) throws -> UUID? {
        let archive = try DiaryArchive(
            exporting: Set(ArchiveSection.allCases), from: other.engine, calendar: other.calendar, at: other.clock.now
        )
        let preview = try ImportPreview(of: archive, against: engine, calendar: calendar)
        let choices = Dictionary(uniqueKeysWithValues: preview.items.map { ($0.id, ImportChoice.takeImported) })
        return try preview.transaction(choices, remindingHere: true).map { try engine.apply($0).operation.id }
    }

    // MARK: Reading

    func stored(_ iso: String) throws -> [Occurrence] {
        try engine.fetch(Occurrence.self, RecordQuery(days: DayRange(day: day(iso)))).map(\.value)
            .sorted { ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString) }
    }

    /// Doses in force on one planned date, earliest first.
    func doses(_ iso: String) throws -> [Occurrence] { try stored(iso).filter { $0.standing == .active } }

    func dose(_ iso: String, _ time: String) throws -> Occurrence {
        try #require(try doses(iso).first { $0.time.text == time }, "No dose at \(time) on \(iso)")
    }

    func times(_ iso: String) throws -> [String] { try doses(iso).map(\.time.text) }

    func events() throws -> [DoseEvent] {
        try engine.fetch(DoseEvent.self).map(\.value)
            .sorted { ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString) }
    }

    func ledger(_ from: String, _ through: String) throws -> DoseLedger {
        try DoseLedger.load(DayRange(start: day(from), end: day(through).adding(days: 1)), calendar: calendar, from: engine)
    }

    func adherence(_ from: String, _ through: String? = nil, cutoff: Date? = nil) throws -> AdherenceReport {
        let last = through ?? from
        return AdherenceReport(
            ledger: try ledger(from, last), range: DayRange(start: day(from), end: day(last).adding(days: 1)),
            cutoff: cutoff ?? clock.now, calendar: calendar
        )
    }

    func stock(_ product: MedicationProduct) throws -> Rational? {
        let current = try #require(try engine.find(MedicationProduct.self, product.id)).value
        return StockLevel(
            product: current, entries: try engine.fetch(StockEntry.self).map(\.value), doses: try events()
        )?.units
    }

    func supplements(_ from: String, _ through: String? = nil, calendar: ReportingCalendar? = nil) throws -> SupplementIntake {
        let last = through ?? from
        return SupplementIntake(
            range: DayRange(start: day(from), end: day(last).adding(days: 1)), calendar: calendar ?? self.calendar,
            ledger: try ledger(day(from).adding(days: -1).iso, day(last).adding(days: 1).iso),
            products: try engine.fetch(MedicationProduct.self).map(\.value), now: clock.now
        )
    }

    /// `complete` marks every day as fully logged.
    func intake(
        _ from: String, _ through: String? = nil, food: [MealEntry] = [], complete: Bool = false
    ) throws -> NutrientIntake {
        let supplements = try supplements(from, through)
        let reviews = complete ? supplements.range.days.map { DayReview(date: $0, intakeComplete: true) } : []
        return NutrientIntake(
            food: IntakeLedger(range: supplements.range, calendar: calendar, meals: food, reviews: reviews),
            supplements: supplements
        )
    }

    // MARK: Alerts

    /// "Taken" on an alert records at once.
    func recordsFromAlerts() {
        preferences.reminders.showsNamesOnLockScreen = true
        preferences.reminders.recordsFromNotification = true
    }

    /// What the system would hand back when someone uses the alert that is planned for a dose now.
    func response(_ occurrence: Occurrence, _ action: ReminderAction) throws -> ReminderResponse {
        try #require(try plannedResponse(occurrence, action), "No alert is planned")
    }

    func plannedResponse(_ occurrence: Occurrence, _ action: ReminderAction) throws -> ReminderResponse? {
        let id = ReminderIntent.id(for: occurrence.id)
        return try reminders.plan().requests.first { $0.id == id }
            .map { ReminderResponse(id: $0.id, fingerprint: $0.fingerprint, action: action.rawValue) }
    }

    @discardableResult
    func press(_ response: ReminderResponse) throws -> ReminderOutcome {
        let outcome = try recorder.respond(to: response, preferences: preferences.reminders)
        if case .apply(let transaction) = outcome { try engine.apply(transaction) }
        return outcome
    }
}

extension PillBench {
    /// Repeatable randomness.
    struct Random: RandomNumberGenerator {
        private var state: UInt64
        init(seed: UInt64) { state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
