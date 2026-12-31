import Foundation

/// What the person said about one dose. There is at most one per planned slot; corrections change this record
/// and the store keeps every earlier version.
public struct DoseEvent: DiaryRecord, Hashable {
    public static let kind = RecordKind.dose

    public enum Status: String, Sendable, Hashable, Codable, CaseIterable {
        /// At least the planned amount.
        case taken
        /// Less than the planned amount.
        case partial
        case skipped
        /// Reviewed later and still not known. It counts as unlogged, not as skipped.
        case closedUnlogged = "closed_unlogged"

        /// Something was swallowed for sure. Only these change stock and nutrients.
        public var isIntake: Bool { self == .taken || self == .partial }
    }

    public enum Source: String, Sendable, Hashable, Codable, CaseIterable { case app, notification, appleHealth, imported }

    /// The plan this event answers, copied so that history reads the same after the schedule is gone.
    public struct Planned: Sendable, Hashable, Codable {
        public let occurrenceID: UUID
        public let slot: DoseSlotKey
        public let instant: Date
        /// Zone of the plan. The answer can be given in another one.
        public internal(set) var zoneID: String?
        public internal(set) var part: DosePart?
        public let units: Rational
    }

    public let id: UUID
    public let productID: UUID
    /// `nil` for a dose taken as needed.
    public let planned: Planned?
    public internal(set) var status: Status
    /// When it was taken. For the other statuses, when the person answered.
    public internal(set) var instant: Date
    /// Set when the person named only the part of the day. `instant` is then its usual hour.
    public internal(set) var part: DosePart?
    public internal(set) var zoneID: String
    /// Units taken. Zero when skipped, `nil` when nobody knows.
    public internal(set) var units: Rational?
    public internal(set) var reason: String?
    public internal(set) var note: String?
    public let source: Source
    /// Apple Health identifier once the two entries are confirmed to be the same dose.
    public internal(set) var externalID: String?
    /// Label at the time of recording.
    public let label: ProductLabel
    public let recordedAt: Date

    init(
        id: UUID, productID: UUID, planned: Planned?, status: Status, instant: Date, part: DosePart? = nil, zoneID: String,
        units: Rational?,
        reason: String? = nil, note: String? = nil, source: Source = .app, externalID: String? = nil,
        label: ProductLabel, recordedAt: Date
    ) {
        self.id = id
        self.productID = productID
        self.planned = planned
        self.status = status
        self.instant = instant
        self.part = part
        self.zoneID = zoneID
        self.units = units
        self.reason = reason
        self.note = note
        self.source = source
        self.externalID = externalID
        self.label = label
        self.recordedAt = recordedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        productID = try container.decode(UUID.self, forKey: .productID)
        planned = try container.decodeIfPresent(Planned.self, forKey: .planned)
        status = try container.decode(Status.self, forKey: .status)
        instant = try container.decode(Date.self, forKey: .instant)
        part = try container.decodeIfPresent(DosePart.self, forKey: .part)
        zoneID = try container.decode(String.self, forKey: .zoneID)
        units = try container.decodeIfPresent(Rational.self, forKey: .units)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        source = try container.decodeIfPresent(Source.self, forKey: .source) ?? .app
        externalID = try container.decodeIfPresent(String.self, forKey: .externalID)
        label = try container.decode(ProductLabel.self, forKey: .label)
        recordedAt = try container.decode(Date.self, forKey: .recordedAt)
    }

    /// `day` is the planned date, which adherence counts on. `instant` is the actual time, which nutrients and
    /// stock count on.
    public var index: RecordIndex {
        RecordIndex(
            instant: instant, day: planned?.slot.date, group: productID, status: status.rawValue,
            links: planned.map { [$0.occurrenceID, $0.slot.scheduleID] } ?? []
        )
    }

    /// Units that left the package for sure.
    public var confirmedUnits: Rational { status.isIntake ? units ?? 0 : 0 }
}

/// What an intake without a plan is called. "As needed" says that a product may be taken that way, so only a schedule
/// that says the same can give an intake this name.
public enum UnplannedKind: String, Sendable, Hashable, CaseIterable {
    case asNeeded
    /// An extra one next to a schedule with fixed days.
    case offSchedule
    /// Nothing was planned for the product at that time.
    case noSchedule

    /// `instant` is when the intake was entered. It can have been taken before the product was here.
    public init(of productID: UUID, enteredAt instant: Date, schedules: [ScheduleRevision]) {
        let running = schedules.filter {
            $0.productID == productID && $0.effectiveFrom <= instant && ($0.effectiveUntil.map { instant < $0 } ?? true)
        }
        self = running.contains { $0.plan.recurrence == .asNeeded } ? .asNeeded : running.isEmpty ? .noSchedule : .offSchedule
    }
}
