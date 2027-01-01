import Foundation

public enum DoseState: String, Sendable, Hashable, CaseIterable {
    /// Still ahead.
    case later
    case due
    case overdue
    case taken, partial, skipped
    /// The planned day is over and nobody knows what happened. Not the same as skipped.
    case unlogged
    case paused
}

/// Planned doses joined with the one event that answers each of them. Lists, adherence, stock and nutrients
/// all read from here, so they cannot disagree about what counts.
public struct DoseLedger: Sendable, Equatable {
    public struct Entry: Sendable, Hashable, Identifiable {
        public let occurrence: Occurrence
        public let dose: DoseEvent?
        public let isPaused: Bool

        public var id: UUID { occurrence.id }

        /// Due and overdue depend only on the clock. Nothing here asks for a missed dose to be made up.
        public func state(at now: Date, overdueAfterMinutes: Int) -> DoseState {
            switch dose?.status {
            case .taken: return .taken
            case .partial: return .partial
            case .skipped: return .skipped
            case .closedUnlogged: return .unlogged
            case nil: break
            }
            return isPaused ? .paused : occurrence.stage(at: now, overdueAfterMinutes: overdueAfterMinutes)
        }
    }

    /// Active planned doses in time order. Superseded and cancelled ones are left out.
    public let entries: [Entry]
    /// Every event that counts, at most one per slot, in time order. Includes as-needed doses.
    public let doses: [DoseEvent]

    public init(occurrences: [Occurrence], doses: [DoseEvent], schedules: [ScheduleRevision]) {
        let latest = ScheduleRevision.latest(in: schedules)
        let active = occurrences.filter { $0.standing == .active }
        let chosen = Set(active.compactMap(\.doseID))

        var answers: [DoseSlotKey: DoseEvent] = [:]
        var asNeeded: [DoseEvent] = []
        for dose in doses {
            guard let slot = dose.planned?.slot else {
                asNeeded.append(dose)
                continue
            }
            // The store cannot hold two answers to one slot. An imported file could, so one of them has to win.
            if let other = answers[slot] {
                let isBetter = chosen.contains(dose.id) != chosen.contains(other.id)
                    ? chosen.contains(dose.id)
                    : (dose.recordedAt, dose.id.uuidString) > (other.recordedAt, other.id.uuidString)
                if !isBetter { continue }
            }
            answers[slot] = dose
        }
        entries = active.map { occurrence in
            Entry(
                occurrence: occurrence, dose: answers[occurrence.slot],
                isPaused: latest[occurrence.slot.scheduleID]?.isPaused(at: occurrence.instant) ?? false
            )
        }.sorted {
            ($0.occurrence.instant, $0.id.uuidString) < ($1.occurrence.instant, $1.id.uuidString)
        }
        self.doses = (asNeeded + answers.values).sorted {
            ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString)
        }
    }

    /// Everything planned on these dates or actually taken during them.
    public static func load(
        _ range: DayRange, calendar: ReportingCalendar, from reader: RecordReading
    ) throws -> DoseLedger {
        let planned = try reader.fetch(DoseEvent.self, RecordQuery(days: range)).map(\.value)
        let taken = try reader.fetch(DoseEvent.self, RecordQuery(instants: calendar.interval(of: range))).map(\.value)
        let known = Set(planned.map(\.id))
        return DoseLedger(
            occurrences: try reader.fetch(Occurrence.self, RecordQuery(days: range)).map(\.value),
            doses: planned + taken.filter { !known.contains($0.id) },
            schedules: try reader.fetch(ScheduleRevision.self, .all).map(\.value)
        )
    }

    /// Planned doses that came due without any answer, for the review list and for honest nutrient totals.
    public func unanswered(on range: DayRange, by cutoff: Date) -> [Entry] {
        entries.filter {
            range.contains($0.occurrence.slot.date) && $0.occurrence.instant <= cutoff && !$0.isPaused
                && ($0.dose == nil || $0.dose?.status == .closedUnlogged)
        }
    }
}

// MARK: - In-app list

/// What to show for one day. It needs no notification permission, so it stays right when alerts are denied,
/// silenced or lost. Pass the calendar of the phone: a plan can follow another clock, and the list still has to hold
/// every dose that waits for an answer now.
public struct DueList: Sendable, Equatable {
    public struct Item: Sendable, Hashable, Identifiable {
        public let product: MedicationProduct
        public let entry: DoseLedger.Entry
        public let state: DoseState
        public var id: UUID { entry.id }
        /// What a recorded dose was taken from. A new package does not change that.
        public var label: ProductLabel { entry.dose?.label ?? product.label }

        /// Set while a snoozed alert is still ahead. The dose itself stays due.
        public let snoozedUntil: Date?
    }

    public let day: LocalDate
    /// Doses planned for the day. For today these are all that wait for an answer now, whatever date they were planned
    /// for, the ones still ahead before midnight, and what is recorded.
    public let items: [Item]
    /// Doses from finished days that nobody answered or closed.
    public let needsReview: [Item]
    /// The earliest dose still waiting for an answer today, or the next one ahead.
    public let next: Item?
    /// The next moment with doses, today or on a later day, and everything planned for it.
    public let ahead: [Item]

    /// The ledger decides how far the list looks: back for `needsReview`, ahead for `next`.
    public init(
        day: LocalDate, ledger: DoseLedger, products: [MedicationProduct], now: Date, calendar: ReportingCalendar,
        preferences: ReminderPreferences
    ) {
        let byID = Dictionary(products.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Doses of one hour in the same order every day.
        func key(_ item: Item) -> (Date, String, String) {
            (item.entry.occurrence.instant, item.product.label.name, item.id.uuidString)
        }
        let all = ledger.entries.compactMap { entry -> Item? in
            guard let product = byID[entry.occurrence.productID] else { return nil }
            let state = entry.state(at: now, overdueAfterMinutes: preferences.overdueAfterMinutes)
            let snooze = entry.dose == nil ? entry.occurrence.snoozedUntil : nil
            return Item(
                product: product, entry: entry, state: state, snoozedUntil: snooze.flatMap { $0 > now ? $0 : nil }
            )
        }.sorted { key($0) < key($1) }
        let isToday = calendar.localDate(of: now) == day
        let items = all.filter { item in
            let occurrence = item.entry.occurrence
            guard isToday else { return occurrence.slot.date == day }
            switch item.state {
            case .due, .overdue: return true
            case .later: return calendar.localDate(of: occurrence.instant) == day
            // Where the plan has another date than the phone, a dose of its finished day is a question, not a record.
            case .unlogged where item.entry.dose == nil: return false
            // A dose of last night or of tomorrow, answered today. Its answer would be nowhere otherwise.
            default: return occurrence.slot.date == day || item.entry.dose.map { calendar.localDate(of: $0.recordedAt) == day } == true
            }
        }
        self.day = day
        self.items = items
        needsReview = all.filter { item in
            item.state == .unlogged && item.entry.dose == nil && !items.contains { $0.id == item.id }
        }
        next = all.first { [.due, .overdue, .later].contains($0.state) }
        let later = all.filter { $0.state == .later }
        ahead = later.filter { $0.entry.occurrence.instant == later[0].entry.occurrence.instant }
    }
}

// MARK: - Adherence

/// Recorded completion over planned dates. Percentages are never averaged; counts are added.
public struct AdherenceReport: Sendable, Equatable {
    public struct Product: Sendable, Hashable {
        /// Outcomes by planned date. A date on which nothing was due is absent.
        public internal(set) var days: [LocalDate: AdherenceCounts] = [:]
        /// Units taken as needed, during a pause or above the planned amount. Shown next to the counts, never
        /// inside them. One entry for each unit the product was counted in: capsules and drops have no sum.
        public internal(set) var offSchedule: [OffScheduleUnits] = []

        public var counts: AdherenceCounts { days.values.reduce(AdherenceCounts(), +) }
    }

    public struct OffScheduleUnits: Sendable, Hashable {
        /// Taken from one of these doses. All of them are counted in its unit.
        public internal(set) var label: ProductLabel
        public internal(set) var units: Rational
    }

    public let range: DayRange
    public let products: [UUID: Product]

    /// Outcomes per product and planned date, the form reports are built from.
    public var daily: [UUID: [LocalDate: AdherenceCounts]] { products.mapValues(\.days).filter { !$0.value.isEmpty } }

    /// Counts doses planned on dates in `range` that were due by `cutoff`. Future, paused, cancelled and
    /// as-needed doses are not eligible. As-needed doses are placed by actual date in `calendar`.
    public init(ledger: DoseLedger, range: DayRange, cutoff: Date, calendar: ReportingCalendar) {
        self.range = range
        var products: [UUID: Product] = [:]
        func addOffSchedule(_ dose: DoseEvent, units: Rational) {
            guard units.isPositive else { return }
            var extra = products[dose.productID, default: Product()].offSchedule
            if let index = extra.firstIndex(where: { ($0.label.unit, $0.label.customUnit) == (dose.label.unit, dose.label.customUnit) }) {
                extra[index] = OffScheduleUnits(label: dose.label, units: extra[index].units + units)
            } else {
                extra.append(OffScheduleUnits(label: dose.label, units: units))
            }
            products[dose.productID, default: Product()].offSchedule = extra
        }

        var matched: Set<UUID> = []
        for entry in ledger.entries where range.contains(entry.occurrence.slot.date) {
            if let dose = entry.dose { matched.insert(dose.id) }
            guard entry.occurrence.instant <= cutoff else { continue }
            if entry.isPaused {
                if let dose = entry.dose { addOffSchedule(dose, units: dose.confirmedUnits) }
                continue
            }
            let outcome = switch entry.dose?.status {
            case .taken: AdherenceCounts(taken: 1)
            case .partial: AdherenceCounts(partial: 1)
            case .skipped: AdherenceCounts(skipped: 1)
            case .closedUnlogged, nil: AdherenceCounts(unlogged: 1)
            }
            let date = entry.occurrence.slot.date
            var product = products[entry.occurrence.productID, default: Product()]
            product.days[date] = product.days[date, default: AdherenceCounts()] + outcome
            products[entry.occurrence.productID] = product
            if let dose = entry.dose { addOffSchedule(dose, units: dose.confirmedUnits - entry.occurrence.units) }
        }
        for dose in ledger.doses where !matched.contains(dose.id) && dose.instant <= cutoff {
            let date = dose.planned?.slot.date ?? calendar.localDate(of: dose.instant)
            if range.contains(date) { addOffSchedule(dose, units: dose.confirmedUnits) }
        }
        self.products = products
    }

    public var combined: AdherenceCounts { products.values.map(\.counts).reduce(AdherenceCounts(), +) }

    /// Medication and supplements apart. Counts are added, so a product with few doses does not weigh more.
    public func counts(for category: ProductLabel.Category, among products: [MedicationProduct]) -> AdherenceCounts {
        products.filter { $0.label.category == category }.compactMap { self.products[$0.id]?.counts }
            .reduce(AdherenceCounts(), +)
    }
}
