import Foundation
import TrackerDomain

/// Planned doses joined with their answers: a week back for the ones nobody answered, ahead as far as anything is
/// planned.
nonisolated struct DosePlan: Sendable {
    /// Products in use. Whatever is archived has nothing due.
    let products: [MedicationProduct]
    let ledger: DoseLedger
    /// Latest confirmed intake of each product, planned or not.
    let lastIntakes: [UUID: DoseEvent]
    /// At least one running schedule asks for alerts.
    let wantsAlerts: Bool

    static func load(from store: StoreEngine, now: Date, calendar: ReportingCalendar) throws -> DosePlan {
        let today = calendar.localDate(of: now)
        let range = DayRange(start: today.adding(days: -7), end: today.adding(days: 40_000))
        let running = ScheduleRevision.running(in: try store.fetch(ScheduleRevision.self).map(\.value), at: now)
        let products = try store.fetch(MedicationProduct.self).map(\.value).filter { !$0.isArchived }
        let ledger = try DoseLedger.load(range, calendar: calendar, from: store)
        // The ledger is in time order, so the latest one stays. Only a product not taken for a week needs a look of its own.
        var lastIntakes = Dictionary(ledger.doses.filter(\.status.isIntake).map { ($0.productID, $0) }, uniquingKeysWith: { $1 })
        let recorder = DoseRecorder(reader: store, clock: FixedTimeSource(now), zoneID: calendar.zoneID)
        for product in products where lastIntakes[product.id] == nil { lastIntakes[product.id] = try recorder.lastIntake(of: product.id) }
        return DosePlan(
            products: products, ledger: ledger, lastIntakes: lastIntakes,
            wantsAlerts: running.contains { $0.plan.remindersEnabled && $0.plan.recurrence != .asNeeded }
        )
    }

    func due(on day: LocalDate, now: Date, calendar: ReportingCalendar, preferences: ReminderPreferences) -> DueList {
        DueList(day: day, ledger: ledger, products: products, now: now, calendar: calendar, preferences: preferences)
    }

    /// Next dose of one product that is not paused.
    func next(of productID: UUID, after now: Date) -> Occurrence? {
        ledger.entries.first {
            $0.occurrence.productID == productID && $0.dose == nil && !$0.isPaused && $0.occurrence.instant > now
        }?.occurrence
    }
}

/// Everything the Pills tab shows.
nonisolated struct PillsOverview: Sendable {
    let plan: DosePlan
    let products: [ProductStatus]
    let archived: [MedicationProduct]

    var isEmpty: Bool { products.isEmpty && archived.isEmpty }

    /// `calendar` is the one of the phone.
    static func load(from store: StoreEngine, clock: any TimeSource, calendar: ReportingCalendar) throws -> PillsOverview {
        let plan = try DosePlan.load(from: store, now: clock.now, calendar: calendar)
        return PillsOverview(
            plan: plan,
            products: try plan.products
                .map { try ProductStatus.load($0, plan: plan, from: store, clock: clock, deviceZone: calendar.zone) }
                .sorted { $0.product.label.name.localizedStandardCompare($1.product.label.name) == .orderedAscending },
            archived: try store.fetch(MedicationProduct.self).map(\.value).filter(\.isArchived)
                .sorted { $0.label.name.localizedStandardCompare($1.label.name) == .orderedAscending }
        )
    }
}

/// One product with its schedules and what is left of it.
nonisolated struct ProductStatus: Sendable, Identifiable {
    let product: MedicationProduct
    /// Schedules that were not stopped, paused ones included.
    let schedules: [ScheduleRevision]
    let lastIntake: DoseEvent?
    /// `nil` when nothing was ever counted.
    let stock: StockLevel?
    let outlook: StockOutlook

    var id: UUID { product.id }
    /// False for a product that is taken as needed or has no schedule at all.
    var isPlanned: Bool { schedules.contains { $0.plan.recurrence != .asNeeded } }
    var isAsNeeded: Bool { !isPlanned && !schedules.isEmpty }

    static func load(
        _ product: MedicationProduct, plan: DosePlan, from store: StoreEngine, clock: any TimeSource, deviceZone: TimeZone
    ) throws -> ProductStatus {
        let now = clock.now, id = product.id
        let versions = try store.fetch(ScheduleRevision.self, RecordQuery(group: id)).map(\.value)
        let schedules = ScheduleRevision.running(in: versions, at: now)
        let entries = try store.fetch(StockEntry.self, RecordQuery(group: id)).map(\.value)
        let counted = entries.filter { $0.change == .count }.map(\.instant).max()
        let doses = try counted.map {
            try store.fetch(DoseEvent.self, RecordQuery(instants: $0..<Date.distantFuture)).map(\.value)
        }
        let stock = StockLevel(product: product, entries: entries, doses: doses ?? [])
        return ProductStatus(
            product: product, schedules: schedules,
            lastIntake: try plan.lastIntakes[id] ?? DoseRecorder(reader: store, clock: clock, zoneID: deviceZone.identifier).lastIntake(of: id),
            stock: stock,
            outlook: stock?.outlook(
                for: id, schedules: versions, occurrences: plan.ledger.entries.map(\.occurrence), now: now,
                deviceZone: deviceZone
            ) ?? .unknown
        )
    }
}
