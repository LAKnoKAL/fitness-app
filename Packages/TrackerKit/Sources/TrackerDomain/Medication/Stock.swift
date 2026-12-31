import Foundation

/// A change to what is in the package. Doses are never stored here: they are subtracted when stock is read,
/// so undoing or correcting a dose puts the units back exactly once.
public struct StockEntry: DiaryRecord, Hashable {
    public static let kind = RecordKind.stock

    public enum Change: String, Sendable, Hashable, Codable, CaseIterable {
        /// Units counted by hand. Everything earlier stops mattering.
        case count
        /// Units added with a new package.
        case refill
        /// Units lost or found, with a sign.
        case adjustment
    }

    public var id: UUID
    public var productID: UUID
    public var change: Change
    public var units: Rational
    public var instant: Date
    public var note: String?

    public init(
        id: UUID = UUID(), productID: UUID, change: Change, units: Rational, instant: Date, note: String? = nil
    ) {
        self.id = id
        self.productID = productID
        self.change = change
        self.units = units
        self.instant = instant
        self.note = note
    }

    public var index: RecordIndex { RecordIndex(instant: instant, group: productID, status: change.rawValue) }

    var isPossible: Bool {
        switch change {
        case .count: !units.isNegative
        case .refill: units.isPositive
        case .adjustment: !units.isZero
        }
    }
}

public struct StockLevel: Sendable, Hashable {
    /// Counted units plus refills and adjustments minus confirmed doses since the count.
    public let units: Rational
    public let countedAt: Date
    public let threshold: Rational?

    public var needsRefill: Bool { threshold.map { units <= $0 } ?? false }
    /// More was recorded as taken than the package held, so the count needs a second look.
    public var needsRecount: Bool { units.isNegative }

    /// `nil` when stock is not tracked or nothing was ever counted. Refills alone do not say how much there is.
    ///
    /// `entries` and `doses` may contain other products and earlier times; both are ignored.
    public init?(product: MedicationProduct, entries: [StockEntry], doses: [DoseEvent]) {
        guard let tracking = product.stock else { return nil }
        let own = entries.filter { $0.productID == product.id }
        guard let count = own.filter({ $0.change == .count })
            .max(by: { ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString) }) else { return nil }
        let added = own.filter { $0.change != .count && $0.instant >= count.instant }.map(\.units).sum()
        // A dose taken before the count was already missing from the package when it was counted.
        let used = doses.filter { $0.productID == product.id && $0.instant >= count.instant }
            .map(\.confirmedUnits).sum()
        units = count.units + added - used
        countedAt = count.instant
        threshold = tracking.refillThreshold
    }
}

/// How long the stock lasts if every planned dose is taken as planned.
public enum StockOutlook: Sendable, Hashable {
    /// `runsOut` is the first date with a dose that is not fully covered, `days` the days until then.
    case lasts(days: Int, runsOut: LocalDate)
    /// The schedule ends first, or the package holds enough for years.
    case outlastsSchedule
    /// Nothing to calculate with: taken as needed, stopped, paused without an end, or the count is wrong.
    case unknown

    static let furthestDays = 1100
}

extension StockLevel {
    /// `schedules` may contain other products. `occurrences` are the stored ones from today on, so that doses
    /// answered already are not subtracted again.
    public func outlook(
        for productID: UUID, schedules: [ScheduleRevision], occurrences: [Occurrence], now: Date, deviceZone: TimeZone
    ) -> StockOutlook {
        // Every version that is not over yet: today can still belong to the old one while the new one waits for tomorrow.
        let windows = Dictionary(grouping: schedules.filter { $0.productID == productID }, by: \.scheduleID).values
            .flatMap(ScheduleWindow.windows).filter { $0.isOpen(at: now) }
        let isPredictable = windows.allSatisfy { window in
            window.revision.plan.recurrence != .asNeeded
                && !window.revision.pauses.contains { $0.contains(now) && $0.end == nil }
        }
        guard !windows.isEmpty, isPredictable, !needsRecount else { return .unknown }

        let answered = Set(occurrences.filter { $0.doseID != nil }.map(\.slot))
        let today = ReportingCalendar(zoneID: deviceZone.identifier).localDate(of: now)
        var left = units
        for day in 0..<StockOutlook.furthestDays {
            let date = today.adding(days: day)
            for window in windows where window.revision.plan.nextDay(onOrAfter: date) == date {
                let zone = window.revision.plan.timeZone(device: deviceZone)
                for dose in window.revision.plan.doses(on: date, in: zone) where window.contains(dose.instant) {
                    let slot = DoseSlotKey(
                        scheduleID: window.revision.scheduleID, slotID: dose.slot.id, date: date
                    )
                    if answered.contains(slot) || window.revision.isPaused(at: dose.instant) { continue }
                    left -= dose.slot.units
                }
            }
            if left.isNegative { return .lasts(days: day, runsOut: date) }
        }
        return .outlastsSchedule
    }
}
