import Foundation

/// Why a file as a whole was refused.
public enum ArchiveError: Error, Sendable, Hashable {
    case tooLarge(bytes: Int, limit: Int)
    /// Some other kind of file.
    case notAnArchive
    /// Cut off, for example by an interrupted copy.
    case truncated
    /// A diary export that is no longer readable.
    case damaged
    /// Written by a newer version of the app.
    case newerVersion(Int)
    /// The records were changed after the export.
    case checksumMismatch
    /// A stored record is broken, so the export would be incomplete.
    case unreadableRecord(RecordKey)
}

/// A record in a file that was refused. The rest of the file can still be used, but only once the person
/// has agreed to go on without it.
public struct ArchiveProblem: Sendable, Hashable, Identifiable {
    public enum Reason: Error, Sendable, Hashable {
        /// A required field is missing or has the wrong type.
        case malformed
        /// `kind` is one this version does not know.
        case unknownKind
        /// Never exported by this app, or from a section the file does not announce.
        case notAccepted
        /// The same record appears earlier in the file.
        case repeated
        /// Saved by a newer version of the app.
        case newerPayload(Int)
        case undecodable
        /// Name of the field.
        case impossibleValue(String)
    }

    /// Place in the file, starting at 0.
    public let position: Int
    public let kind: String?
    public let recordID: UUID?
    public let reason: Reason

    public var id: Int { position }
}

/// Chosen sections of the diary as one readable JSON file, and the same file read back.
///
/// Records keep their identity, revision, dates and exact payload. Decode one with
/// `RecordCoding.decode(MealEntry.self, from: record)`.
public struct DiaryArchive: Sendable, Equatable {
    public static let format = "tracker-diary"
    public static let schemaVersion = 1
    /// A busy year takes about 7 MB. Reading needs several times the size of the file in memory, which rules out more.
    public static let maximumBytes = 128 << 20

    public let exportedAt: Date
    public let reportingZoneID: String
    public let weekStart: Weekday
    public let sections: Set<ArchiveSection>
    public let records: [RecordEnvelope]
    /// SHA-256 of the records. The same diary content gives the same value whenever it is exported.
    public let checksum: String
    /// Always empty for an archive made from the diary.
    public let problems: [ArchiveProblem]

    /// Records the way a person counts them: a recorded dose and the plan it answers are one, and so are all versions of a
    /// schedule.
    public var entries: [RecordEnvelope] {
        var schedules: Set<Set<UUID>> = []
        return records.filter { record in
            switch record.key.kind {
            case .occurrence: record.index.status != Occurrence.answeredStatus
            case .schedule: schedules.insert(record.index.links).inserted
            default: true
            }
        }
    }

    /// Collects the chosen sections. Nothing is written and nothing leaves the phone.
    public init(
        exporting sections: Set<ArchiveSection>, from engine: StoreEngine, calendar: ReportingCalendar, at now: Date
    ) throws {
        var found: [RecordEnvelope] = []
        for kind in RecordKind.allCases {
            guard let section = ArchiveSection(kind), sections.contains(section) else { continue }
            found += try engine.envelopes(of: kind).filter(ArchiveSection.accepts).sorted { $0.fileOrder < $1.fileOrder }
        }
        let leftOut = ArchiveSection.plansLeftOut(of: found, at: now)
        exportedAt = now
        reportingZoneID = calendar.zoneID
        weekStart = calendar.weekStart
        self.sections = sections
        records = found.filter { !leftOut.contains($0.key) }
        checksum = Self.checksum(of: try records.map(Self.text(of:)))
        problems = []
    }

    // MARK: Writing

    public func encoded() throws -> Data {
        let encoder = ArchiveCoding.encoder()
        let version = ArchiveCoding.Version(format: Self.format, schemaVersion: Self.schemaVersion)
        let header = ArchiveCoding.Header(
            exportedAt: exportedAt, reportingZone: reportingZoneID, weekStart: ArchiveCoding.name(of: weekStart),
            sections: ArchiveSection.allCases.filter(sections.contains).map(\.rawValue), checksum: checksum
        )
        return JSONText.indented(JSONText.merged(
            try encoder.encode(version), try encoder.encode(header),
            JSONText.object("records", JSONText.array(try records.map(Self.text(of:))))
        ))
    }

    /// Canonical text of one record: compact JSON with the payload exactly as stored.
    private static func text(of record: RecordEnvelope) throws -> Data {
        guard let payload = try? JSONText(record.payload) else { throw ArchiveError.unreadableRecord(record.key) }
        return JSONText.merged(
            try ArchiveCoding.encoder().encode(ArchiveCoding.Record(record)),
            JSONText.object("payload", payload.compact(payload.root))
        )
    }

    private static func checksum(of records: [Data]) -> String {
        SHA256Digest.hexString(Data(records.joined(separator: Data("\n".utf8))))
    }

    // MARK: Reading

    /// Reads a file made by `encoded()`. A file that cannot be trusted as a whole throws `ArchiveError`.
    /// A single bad record is left out and listed in `problems`.
    public init(reading file: Data, maximumBytes: Int = DiaryArchive.maximumBytes) throws {
        guard file.count <= maximumBytes else { throw ArchiveError.tooLarge(bytes: file.count, limit: maximumBytes) }
        // Tells a broken export from some other file: the format name opens every file this app writes.
        let looksFamiliar = file.prefix(64).range(of: Data("\"\(Self.format)\"".utf8)) != nil
        let text: JSONText
        do {
            text = try JSONText(file)
        } catch {
            guard looksFamiliar else { throw ArchiveError.notAnArchive }
            throw error == .endsEarly ? ArchiveError.truncated : ArchiveError.damaged
        }
        let decoder = ArchiveCoding.decoder()
        guard let (rest, list) = text.split(text.root, at: "records"),
              let version = try? decoder.decode(ArchiveCoding.Version.self, from: rest),
              version.format == Self.format else { throw ArchiveError.notAnArchive }
        guard version.schemaVersion <= Self.schemaVersion else {
            throw ArchiveError.newerVersion(version.schemaVersion)
        }
        guard version.schemaVersion > 0, let header = try? decoder.decode(ArchiveCoding.Header.self, from: rest),
              let weekStart = ArchiveCoding.weekday(named: header.weekStart),
              let elements = text.elements(list) else { throw ArchiveError.damaged }
        guard Self.checksum(of: elements.map(text.compact)) == header.checksum else {
            throw ArchiveError.checksumMismatch
        }
        exportedAt = header.exportedAt
        reportingZoneID = header.reportingZone
        self.weekStart = weekStart
        checksum = header.checksum
        sections = Set(header.sections.compactMap(ArchiveSection.init(rawValue:)))

        var records: [RecordEnvelope] = []
        var problems: [ArchiveProblem] = []
        var positions: [RecordKey: Int] = [:]
        for (position, element) in elements.enumerated() {
            do throws(ArchiveProblem.Reason) {
                let record = try Self.record(element, in: text, decoder: decoder, sections: sections)
                guard positions.updateValue(position, forKey: record.key) == nil else { throw .repeated }
                records.append(record)
            } catch {
                let label = try? decoder.decode(ArchiveCoding.Label.self, from: text.compact(element))
                problems.append(ArchiveProblem(position: position, kind: label?.kind, recordID: label?.id, reason: error))
            }
        }
        let refused = ArchiveSection.plansLeftOut(of: records, at: exportedAt)
        problems += refused.map { key in
            ArchiveProblem(
                position: positions[key] ?? 0, kind: key.kind.rawValue, recordID: key.id, reason: .notAccepted
            )
        }
        self.records = records.filter { !refused.contains($0.key) }
        self.problems = problems.sorted { $0.position < $1.position }
    }

    private static func record(
        _ range: Range<Int>, in text: JSONText, decoder: JSONDecoder, sections: Set<ArchiveSection>
    ) throws(ArchiveProblem.Reason) -> RecordEnvelope {
        guard let (rest, payload) = text.split(range, at: "payload"),
              let head = try? decoder.decode(ArchiveCoding.Record.self, from: rest) else { throw .malformed }
        guard let kind = RecordKind(rawValue: head.kind) else { throw .unknownKind }
        let envelope = try RecordTypes.checked(head.envelope(kind: kind, payload: text.compact(payload)))
        // Checked with the rebuilt index: a draft must not get in by claiming to be something else.
        guard let section = ArchiveSection(kind), sections.contains(section), ArchiveSection.accepts(envelope) else {
            throw .notAccepted
        }
        return envelope
    }
}

extension RecordEnvelope {
    /// Oldest first within a kind, so the file reads like a diary and equal content gives equal text.
    fileprivate var fileOrder: (Date, String) {
        let day = index.day.map { Date(timeIntervalSince1970: Double($0.dayNumber) * 86_400) }
        return (index.instant ?? day ?? .distantPast, key.id.uuidString)
    }
}
