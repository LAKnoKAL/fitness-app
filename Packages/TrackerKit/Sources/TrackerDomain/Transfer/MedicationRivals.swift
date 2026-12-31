import Foundation

/// Fits products, schedules and doses from a file into the medication plan that is here. Whatever is imported,
/// each slot keeps one planned dose with one answer, so nothing is reminded about, counted or subtracted twice.
struct MedicationRivals {
    private let stored: [RecordKey: RecordEnvelope]
    private let inFile: Set<RecordKey>
    private let exportedAt: Date
    private let exportDay: LocalDate
    /// Products here that look like one in the file, by the identity the file uses.
    private let twins: [UUID: UUID]
    /// Latest first.
    private let schedules: [ScheduleRevision]
    /// Schedules of which nothing is left here, with the last version there was.
    private let deleted: [UUID: RecordEnvelope]
    /// The last version of every schedule in the file.
    private let latest: [UUID: ScheduleRevision]
    /// The one version of each schedule in the file that is asked about, with the others that come in together with it.
    ///
    /// All versions stand or fall together. One that has ended, without the one that runs after it, would end the schedule
    /// that rings here.
    private let companions: [UUID: [RecordEnvelope]]
    /// Answers and planned doses here, on the days the file has some too.
    private let answers: [DoseSlotKey: DoseEvent]
    private let planned: [DoseSlotKey: Versioned<Occurrence>]
    /// Planned doses in the file.
    private let imported: [UUID: RecordEnvelope]
    /// Those among them that were due, got no answer and are not here, by the version of the schedule that planned them.
    private let unanswered: [UUID: [RecordEnvelope]]
    /// Unanswered doses that count as missed even without their schedule.
    private let missed: Set<UUID>
    /// Doses in the file, recorded or missed, whose slot has no dose here, by schedule.
    private let doses: [UUID: Set<RecordKey>]
    /// Doses in the file that were taken since the package was last counted there, by product. One that was deleted here
    /// is not among them: the diary knows about it.
    private let used: [UUID: Set<RecordKey>]

    /// `stored` holds every medication record here, deleted ones included.
    init(for archive: DiaryArchive, stored: [RecordKey: RecordEnvelope], calendar: ReportingCalendar) throws {
        let current = stored.values.filter { !$0.isDeleted }
        let inFile = Set(archive.records.map(\.key))

        // A product the file contains itself is accounted for. Of several look-alikes an active one matters most.
        let candidates = try current.decoded(MedicationProduct.self).map(\.value).filter { !inFile.contains($0.key) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        var twins: [UUID: UUID] = [:]
        for product in try archive.records.decoded(MedicationProduct.self).map(\.value) where stored[product.key] == nil {
            let alike = candidates.filter { $0.looksLike(product) }
            twins[product.id] = (alike.first { !$0.isArchived } ?? alike.first)?.id
        }

        // Only days the file knows about can clash, which spares decoding years of planned doses.
        let occurrences = archive.records.filter { $0.key.kind == .occurrence }
        let days = Set((occurrences + archive.records.filter { $0.key.kind == .dose }).compactMap(\.index.day))
        let sameDays = current.filter { $0.index.day.map(days.contains) ?? false }
        answers = Dictionary(
            try sameDays.decoded(DoseEvent.self).map(\.value).compactMap { dose in dose.planned.map { ($0.slot, dose) } },
            uniquingKeysWith: { first, _ in first }
        )
        let planned = Dictionary(
            try sameDays.decoded(Occurrence.self).filter { $0.value.standing == .active }.map { ($0.value.slot, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let imported = Dictionary(uniqueKeysWithValues: occurrences.map { ($0.key.id, $0) })
        let absent = try occurrences.decoded(Occurrence.self).map(\.value).filter { planned[$0.slot] == nil }
        let unanswered = absent.filter { $0.doseID == nil && stored[$0.key]?.isDeleted != false }
        self.unanswered = Dictionary(
            grouping: unanswered, by: { ScheduleRevision.id(scheduleID: $0.slot.scheduleID, revision: $0.revision) }
        ).mapValues { $0.compactMap { imported[$0.id] } }
        schedules = try current.decoded(ScheduleRevision.self).map(\.value).sorted { $0.effectiveFrom > $1.effectiveFrom }
        // Where the schedule is known, the plan here says what was due. A pause is written in the schedule too, so
        // without it nobody would see that nothing was due.
        let known = Set(schedules.map(\.scheduleID))
        let gone = stored.values.filter { $0.isDeleted && $0.key.kind == .schedule && $0.index.links.isDisjoint(with: known) }
        deleted = Dictionary(
            gone.flatMap { record in record.index.links.map { ($0, record) } },
            uniquingKeysWith: { ($0.index.instant ?? .distantPast) > ($1.index.instant ?? .distantPast) ? $0 : $1 }
        )
        let versions = try archive.records.decoded(ScheduleRevision.self).map(\.value), latest = ScheduleRevision.latest(in: versions)
        self.latest = latest
        let records = Dictionary(uniqueKeysWithValues: archive.records.map { ($0.key, $0) })
        companions = Dictionary(grouping: versions, by: \.scheduleID).values.reduce(into: [:]) { found, versions in
            let chain = versions.sorted { $0.revision < $1.revision }.compactMap { records[$0.key] }
            let changed = chain.filter { record in
                stored[record.key].map { $0.isDeleted || !RecordTypes.haveSameContent($0, record) } ?? true
            }
            if let last = changed.last ?? chain.last { found[last.key.id] = changed.dropLast() }
        }
        let missed = Set(unanswered.filter { occurrence in
            let product = RecordKey(.product, occurrence.productID), scheduleID = occurrence.slot.scheduleID
            return !known.contains(scheduleID) && latest[scheduleID]?.isPaused(at: occurrence.instant) != true
                && (inFile.contains(product) || stored[product]?.isDeleted == false)
        }.map(\.id))
        self.missed = missed
        doses = absent.reduce(into: [:]) { found, occurrence in
            let key = occurrence.doseID.map { RecordKey(.dose, $0) } ?? (missed.contains(occurrence.id) ? occurrence.key : nil)
            if let key { found[occurrence.slot.scheduleID, default: []].insert(key) }
        }

        let counts = archive.records.filter { $0.key.kind == .stock && $0.index.status == StockEntry.Change.count.rawValue }
        let counted = Dictionary(counts.compactMap { count in
            count.index.group.flatMap { product in count.index.instant.map { (product, $0) } }
        }, uniquingKeysWith: max)
        used = archive.records.filter { $0.key.kind == .dose }.reduce(into: [:]) { found, dose in
            guard let product = dose.index.group, let instant = dose.index.instant, let count = counted[product], instant >= count,
                  dose.index.status.flatMap(DoseEvent.Status.init(rawValue:))?.isIntake == true,
                  stored[dose.key]?.isDeleted != true else { return }
            found[product, default: []].insert(dose.key)
        }
        exportedAt = archive.exportedAt
        exportDay = calendar.localDate(of: exportedAt)
        self.stored = stored
        self.inFile = inFile
        self.twins = twins
        self.planned = planned
        self.imported = imported
    }

    // MARK: Rivals

    /// Identity to compare products by: the one here for a look-alike.
    func productID(for id: UUID) -> UUID { twins[id] ?? id }

    func match(for product: MedicationProduct) -> ImportRivals.Match? {
        twins[product.id].map { (.possibleDuplicate, stored[RecordKey(.product, $0)]) }
    }

    /// Whatever the file adds to a schedule that runs here changes what lies ahead, also that it has ended. Two running
    /// schedules for one product would remind twice, unless both run side by side in the file. Any other schedule that
    /// ended before the export is history. One that gives way tomorrow is not history yet.
    func match(for schedule: ScheduleRevision) -> ImportRivals.Match? {
        if let mine = schedules.first(where: { $0.scheduleID == schedule.scheduleID }) {
            return isRunning(mine) || isRunning(schedule) ? (.changesPlan, stored[mine.key]) : nil
        }
        if let deleted = deleted[schedule.scheduleID] { return (.deletedHere, deleted) }
        guard isRunning(schedule) else { return nil }
        let productID = productID(for: schedule.productID)
        return schedules.first { mine in
            mine.productID == productID && isRunning(mine) && latest[mine.scheduleID].map(isRunning) != true
        }.map { (.changesPlan, stored[$0.key]) }
    }

    /// Another answer to the same planned dose. Its identity differs when one of the two was taken back and given anew.
    func match(for dose: DoseEvent) -> ImportRivals.Match? {
        dose.planned.flatMap { answers[$0.slot] }.map { (.conflict, stored[$0.key]) }
    }

    private func isRunning(_ schedule: ScheduleRevision) -> Bool {
        schedule.effectiveUntil.map { $0 > exportedAt } != false && schedule.plan.nextDay(onOrAfter: exportDay) != nil
    }

    // MARK: Planned doses

    /// Whether the record is a question of its own. Of the planned doses that is one that is history by itself: it was due,
    /// nobody answered it, and the diary here does not know it.
    func isAskedAbout(_ record: RecordEnvelope) -> Bool {
        switch record.key.kind {
        case .occurrence: missed.contains(record.key.id)
        case .schedule: companions[record.key.id] != nil
        default: true
        }
    }

    /// Earlier versions of the same schedule that are saved together with this one.
    func companions(of record: RecordEnvelope) -> [RecordEnvelope] { companions[record.key.id] ?? [] }

    /// Records of the file that have to be here for this one to make sense.
    func needs(of record: RecordEnvelope) -> Set<RecordKey> {
        guard ArchiveSection(record.key.kind) == .medication, let product = record.index.group else { return [] }
        let needed: Set<RecordKey> = switch record.key.kind {
        case .schedule: Set(record.index.links.flatMap { doses[$0, default: []] })
        case .stock: used[product, default: []]
        default: []
        }
        return needed.union([RecordKey(.product, product)])
    }

    /// Planned doses that are saved together with `record`. The plan of a recorded dose is never offered on its own:
    /// left open it could be recorded twice.
    func occurrences(with record: RecordEnvelope) throws -> [ImportPreview.Write] {
        switch record.key.kind {
        case .schedule:
            return unanswered[record.key.id, default: []].map { .save($0, replacing: stored[$0.key]) }
        case .dose:
            guard let plan = try RecordCoding.decode(DoseEvent.self, from: record).value.planned,
                  let occurrence = imported[plan.occurrenceID] else { return [] }
            let mine = stored[occurrence.key]
            if let mine, !mine.isDeleted, RecordTypes.haveSameContent(mine, occurrence) { return [] }
            var writes = [ImportPreview.Write.save(occurrence, replacing: mine)]
            // After an edit here another version may hold the slot. It steps aside for the one that was answered.
            if let other = planned[plan.slot], other.id != occurrence.key.id {
                var replaced = other.value
                replaced.standing = .superseded
                replaced.doseID = nil
                writes.append(.update(replaced, replacing: other.revision))
            }
            return writes
        default:
            return []
        }
    }
}

extension MedicationProduct {
    /// Connected to the same Apple Health medication, or the same name with no strength that says otherwise. Older files
    /// know only the first number of "875/125 мг".
    fileprivate func looksLike(_ other: MedicationProduct) -> Bool {
        if let link = healthLink?.medicationID, link == other.healthLink?.medicationID { return true }
        guard TextNormalizer.words(label.name) == TextNormalizer.words(other.label.name) else { return false }
        guard let mine = label.strength, let theirs = other.label.strength else { return true }
        return mine.unit == theirs.unit && mine.value == theirs.value
            && (mine.others == theirs.others || mine.others.isEmpty || theirs.others.isEmpty)
    }
}
