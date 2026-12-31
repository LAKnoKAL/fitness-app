import Foundation

public enum ImportChoice: String, Sendable, Hashable, CaseIterable {
    case keepMine
    /// Replaces a conflicting record. Anything else is added next to what is here.
    case takeImported
}

public enum ImportError: Error, Sendable, Hashable {
    /// Part of the file could not be read, and the person has not agreed to import the rest.
    case problemsNotAccepted(Int)
    /// These choices would take more from a batch than was made. Correct the batch or a portion first.
    case exceedsBatch(RecordKey)
}

/// What an archive would change, record by record. Nothing is stored until the transaction is applied.
public struct ImportPreview: Sendable, Equatable {
    public enum Status: String, Sendable, Hashable, CaseIterable {
        case new
        /// Already here with the same content.
        case identical
        /// Here with different content, or another answer to the same planned dose.
        case conflict
        /// Deleted here since the export. It stays deleted unless the person wants it back.
        case deletedHere
        /// Another entry here looks like the same meal, batch, weight, product or dose.
        case possibleDuplicate
        /// Takes more of a batch than is left of it. Possible only when another portion gives way.
        case exceedsBatch
        /// Would change a goal or a medication schedule that already applies here.
        case changesPlan

        /// Never overwrites, revives or counts anything twice.
        public var defaultChoice: ImportChoice { self == .new ? .takeImported : .keepMine }
    }

    public struct Item: Sendable, Equatable, Identifiable {
        public let status: Status
        public let imported: RecordEnvelope
        /// The diary's own record: the same one, or the one that `imported` competes with.
        public let mine: RecordEnvelope?
        let writes: [Write]
        /// Records of the file without which this one would say something untrue: a dose without its product has no
        /// name, a schedule without its doses would count them all as missed, a package without them would be too
        /// full, and a complete day without its food would be a day of 0 kcal.
        let needs: Set<RecordKey>

        public var id: RecordKey { imported.key }

        /// The diary has this record, or one that stands for it, whatever is chosen.
        fileprivate var isHere: Bool {
            switch status {
            case .identical, .conflict: true
            // The same meal or dose under another identity. A second product is another product.
            case .possibleDuplicate: id.kind != .product
            case .new, .deletedHere, .exceedsBatch, .changesPlan: false
            }
        }
    }

    enum Write: Sendable, Equatable {
        /// `replacing` is the row the decision was based on, deleted or not. `nil` for a record that was never here.
        case save(RecordEnvelope, replacing: RecordEnvelope?)
        case update(Occurrence, replacing: Int)
        /// `nil` adds a new version.
        case schedule(ScheduleRevision, replacing: Int?)
        case remove(Versioned<DoseEvent>)
    }

    /// In file order. All versions of a schedule are one item. Of the planned doses only the missed ones are listed, the
    /// others follow the dose or the schedule they belong to.
    public let items: [Item]
    public let problems: [ArchiveProblem]
    private let batches: BatchAccounts
    private let schedules: ImportedSchedules
    private let zone: ImportedZone?
    private let checksum: String
    private let exportedAt: Date

    public init(of archive: DiaryArchive, against engine: StoreEngine, calendar: ReportingCalendar) throws {
        var stored: [RecordKey: RecordEnvelope] = [:]
        for kind in RecordKind.allCases {
            guard let section = ArchiveSection(kind), archive.sections.contains(section) else { continue }
            for envelope in try engine.envelopes(of: kind, includeDeleted: true) { stored[envelope.key] = envelope }
        }
        batches = try BatchAccounts(for: archive, stored: stored)
        schedules = try ImportedSchedules(for: archive, against: engine)
        zone = try ImportedZone(for: archive, against: engine, calendar: calendar)
        var rivals = try ImportRivals(for: archive, stored: stored, batches: batches, calendar: calendar)
        let food = Self.food(in: archive)
        items = try archive.records.filter(rivals.isAskedAbout).map { record in
            let match: ImportRivals.Match
            if let mine = stored[record.key] {
                let status: Status = mine.isDeleted ? .deletedHere
                    : RecordTypes.haveSameContent(mine, record) ? .identical : .conflict
                match = (status, mine)
            } else {
                match = try rivals.match(for: record) ?? (.new, nil)
            }
            let companions = try rivals.companions(of: record).flatMap { earlier in
                try [Write.save(earlier, replacing: stored[earlier.key])] + rivals.occurrences(with: earlier)
            }
            return Item(
                status: match.status, imported: record, mine: match.mine,
                writes: try companions + Self.writes(for: record, match) + rivals.occurrences(with: record),
                needs: try record.key.kind == .dayReview ? Self.food(of: record, in: food) : rivals.needs(of: record)
            )
        }
        problems = archive.problems
        checksum = archive.checksum
        exportedAt = archive.exportedAt
    }

    /// What was eaten on each day, by the dates of the file.
    private static func food(in archive: DiaryArchive) -> [LocalDate: Set<RecordKey>] {
        let calendar = ReportingCalendar(zoneID: archive.reportingZoneID, weekStart: archive.weekStart)
        return archive.records.reduce(into: [:]) { days, record in
            guard record.key.kind == .meal, record.index.status == MealState.consumed.rawValue,
                  let instant = record.index.instant else { return }
            days[calendar.localDate(of: instant), default: []].insert(record.key)
        }
    }

    private static func food(of record: RecordEnvelope, in days: [LocalDate: Set<RecordKey>]) throws -> Set<RecordKey> {
        let review = try RecordCoding.decode(DayReview.self, from: record).value
        return review.intakeComplete ? days[review.date] ?? [] : []
    }

    private static func writes(for record: RecordEnvelope, _ match: ImportRivals.Match) throws -> [Write] {
        if let mine = match.mine, mine.key == record.key { return [.save(record, replacing: mine)] }
        guard match.status == .conflict, let mine = match.mine else { return [.save(record, replacing: nil)] }
        // Two answers to one planned dose would count twice, so the one here has to go.
        return [.remove(try RecordCoding.decode(DoseEvent.self, from: mine)), .save(record, replacing: nil)]
    }

    /// Items these choices would write.
    public func accepted(_ choices: [RecordKey: ImportChoice] = [:]) -> [Item] {
        let (wanted, missing) = chosen(choices)
        return wanted.filter { $0.needs.isDisjoint(with: missing) }
    }

    /// Items that were chosen and stay out all the same, with the kind of record each of them is missing.
    public func heldBack(_ choices: [RecordKey: ImportChoice] = [:]) -> [RecordKey: RecordKind] {
        let (wanted, missing) = chosen(choices)
        return wanted.reduce(into: [:]) { found, item in
            let kinds = Set(item.needs.intersection(missing).map(\.kind))
            // Without the product its doses are missing as well, and a missed dose is a dose.
            found[item.id] = kinds.contains(.product) ? .product : kinds.contains(.occurrence) ? .dose : kinds.first
        }
    }

    private func chosen(_ choices: [RecordKey: ImportChoice]) -> (wanted: [Item], missing: Set<RecordKey>) {
        let wanted = items.filter {
            $0.status != .identical && (choices[$0.id] ?? $0.status.defaultChoice) == .takeImported
        }
        return (wanted, Set(items.filter { !$0.isHere }.map(\.id)).subtracting(wanted.map(\.id)))
    }

    /// Everything that is saved with these choices, also what only follows an item.
    private func written(_ choices: [RecordKey: ImportChoice]) -> Set<RecordKey> {
        Set(accepted(choices).flatMap { $0.writes.map(\.key) })
    }

    /// Whether these choices bring schedules that this phone does not remind about yet. It starts to only when
    /// somebody asks for it, see `transaction`.
    public func startsReminders(_ choices: [RecordKey: ImportChoice] = [:], at now: Date) -> Bool {
        schedules.startReminders(with: written(choices), at: now)
    }

    /// Parts of the day that have another hour in these schedules than on this phone.
    public func changedHours(_ choices: [RecordKey: ImportChoice] = [:], at now: Date) -> [ImportHourChange] {
        schedules.changedHours(with: written(choices), at: now)
    }

    /// Records that change their date with these choices. `nil` when the file counts its days like the diary here.
    public func zoneChange(_ choices: [RecordKey: ImportChoice] = [:]) -> ImportZoneChange? {
        zone?.change(with: Set(accepted(choices).map(\.id)))
    }

    /// One transaction for the whole import, or `nil` when there is nothing to change. Undoing it reverts everything.
    ///
    /// Schedules come in without alerts unless `remindingHere` is set, and follow the hours of this phone from `now`
    /// on. `now` is the moment of the export when nothing else is known.
    ///
    /// The operation ID follows from the file, the choices and the revisions they were based on. A retry is
    /// recognised, while asking for the imported version again after a later edit is a new operation.
    public func transaction(
        _ choices: [RecordKey: ImportChoice] = [:], skippingProblems: Bool = false, remindingHere: Bool = false,
        at now: Date? = nil, in zone: TimeZone = .current
    ) throws -> DiaryTransaction? {
        guard problems.isEmpty || skippingProblems else { throw ImportError.problemsNotAccepted(problems.count) }
        let accepted = accepted(choices), now = now ?? exportedAt
        if let batch = try batches.overdrawn(by: accepted.map(\.imported)) { throw ImportError.exceedsBatch(batch) }
        var written: Set<RecordKey> = []
        var writes = accepted.flatMap(\.writes).filter { written.insert($0.key).inserted }
        guard !writes.isEmpty else { return nil }
        writes = try schedules.fitted(writes, remindingHere: remindingHere, at: now, in: zone)
        let rings = remindingHere && startsReminders(choices, at: now)
        let operationID = StableID.make(
            "diary-import", parts: [checksum] + writes.map(\.fingerprint) + (rings ? ["reminding"] : [])
        )
        var transaction = DiaryTransaction(operationID: operationID, action: .importData)
        for write in writes {
            switch write {
            case .save(let record, let current): transaction.appendImported(record, replacing: current)
            case .update(let occurrence, let revision): try transaction.update(occurrence, expecting: revision)
            case .schedule(let schedule, let revision?): try transaction.update(schedule, expecting: revision)
            case .schedule(let schedule, nil): try transaction.create(schedule)
            case .remove(let dose): try transaction.delete(dose)
            }
        }
        return transaction
    }
}

extension ImportPreview.Write {
    var key: RecordKey {
        switch self {
        case .save(let record, _): record.key
        case .update(let occurrence, _): occurrence.key
        case .schedule(let schedule, _): schedule.key
        case .remove(let dose): dose.value.key
        }
    }

    fileprivate var fingerprint: String {
        switch self {
        case .save(_, let current): "\(key)#\(current?.revision ?? 0)"
        case .update(_, let revision): "\(key)#\(revision)"
        case .schedule(_, let revision): "\(key)#\(revision ?? 0)"
        case .remove(let dose): "\(key)#\(dose.revision)-"
        }
    }
}
