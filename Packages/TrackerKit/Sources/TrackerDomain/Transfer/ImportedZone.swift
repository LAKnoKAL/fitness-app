import Foundation

/// What an import does to dates when the file counts its days in another zone. Records keep their moments. Whichever
/// zone the diary has afterwards, near midnight the records of the other side land on another date.
public struct ImportZoneChange: Sendable, Equatable {
    public struct Move: Sendable, Equatable, Identifiable {
        public let record: RecordEnvelope
        public let from: LocalDate
        public let to: LocalDate
        public var id: RecordKey { record.key }
    }

    /// Zone the diary counts its days in after the import, and the one that gives way.
    public let zoneID: String
    public let otherZoneID: String
    /// The zone comes with the settings of the file, so records that were here before move. Otherwise it is records of
    /// the file.
    public let isTaken: Bool
    /// In the order they happened.
    public let moves: [Move]

    /// Dates that gain or lose something. A "fully logged" mark stays on its date, so these deserve another look.
    public var days: [LocalDate] { Set(moves.flatMap { [$0.from, $0.to] }).sorted() }
}

struct ImportedZone: Sendable, Equatable {
    private let here: ReportingCalendar
    private let inFile: ReportingCalendar
    private let mine: [ImportZoneChange.Move]
    private let theirs: [ImportZoneChange.Move]

    /// `nil` when both sides count alike.
    init?(for archive: DiaryArchive, against engine: StoreEngine, calendar: ReportingCalendar) throws {
        let zoneID = try archive.records.decoded(Preferences.self).first?.value.reportingZoneID ?? archive.reportingZoneID
        here = calendar
        inFile = ReportingCalendar(zoneID: zoneID)
        guard inFile.zoneID != here.zoneID else { return nil }
        mine = try Self.moves(of: [.meal, .weight].flatMap { try engine.envelopes(of: $0) }, from: here, to: inFile)
        theirs = try Self.moves(of: archive.records, from: inFile, to: here)
    }

    func change(with accepted: Set<RecordKey>) -> ImportZoneChange {
        let isTaken = accepted.contains(RecordKey(.preferences, Preferences.recordID))
        return ImportZoneChange(
            zoneID: isTaken ? inFile.zoneID : here.zoneID, otherZoneID: isTaken ? here.zoneID : inFile.zoneID,
            isTaken: isTaken, moves: isTaken ? mine : theirs.filter { accepted.contains($0.id) }
        )
    }

    private static func moves(
        of records: [RecordEnvelope], from old: ReportingCalendar, to new: ReportingCalendar
    ) throws -> [ImportZoneChange.Move] {
        let byKey = Dictionary(records.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return ZoneChangePreview(
            meals: try records.decoded(MealEntry.self).map(\.value), weights: try records.decoded(WeightEntry.self).map(\.value),
            from: old, to: new
        ).moves.compactMap { move in
            byKey[move.record].map { ImportZoneChange.Move(record: $0, from: move.from, to: move.to) }
        }
    }
}
