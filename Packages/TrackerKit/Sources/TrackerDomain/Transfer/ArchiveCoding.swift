import Foundation

/// The parts of an archive around the payloads. Payloads themselves are copied as text, see `JSONText`.
enum ArchiveCoding {
    /// Comes first in the file and is read before anything else: a newer version may have changed the rest.
    struct Version: Codable {
        var format: String
        var schemaVersion: Int
    }

    struct Header: Codable {
        var exportedAt: Date
        var reportingZone: String
        var weekStart: String
        /// Plain names, so a section added later does not make the whole file unreadable.
        var sections: [String]
        var checksum: String
    }

    struct Record: Codable {
        /// `RecordIndex` with its links in a fixed order, so equal records give equal text.
        struct Index: Codable {
            var instant: Date?
            var day: LocalDate?
            var group: UUID?
            var status: String?
            var links: [UUID]?
        }

        var kind: String
        var id: UUID
        var revision: Int
        var updatedAt: Date
        var payloadVersion: Int
        var index: Index

        init(_ envelope: RecordEnvelope) {
            kind = envelope.key.kind.rawValue
            id = envelope.key.id
            revision = envelope.revision
            updatedAt = envelope.updatedAt
            payloadVersion = envelope.payloadVersion
            let links = envelope.index.links.sorted { $0.uuidString < $1.uuidString }
            index = Index(
                instant: envelope.index.instant, day: envelope.index.day, group: envelope.index.group,
                status: envelope.index.status, links: links.isEmpty ? nil : links
            )
        }

        func envelope(kind: RecordKind, payload: Data) -> RecordEnvelope {
            // The store gives imported content a new identity, so `stateID` only has to be something stable here.
            RecordEnvelope(
                key: RecordKey(kind, id), revision: revision, stateID: id, isDeleted: false, updatedAt: updatedAt,
                index: RecordIndex(
                    instant: index.instant, day: index.day, group: index.group, status: index.status,
                    links: Set(index.links ?? [])
                ),
                payloadVersion: payloadVersion, payload: payload
            )
        }
    }

    /// Whatever can still be said about a record that could not be read.
    struct Label: Decodable {
        var kind: String?
        var id: UUID?

        private enum CodingKeys: CodingKey { case kind, id }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            kind = try? container.decode(String.self, forKey: .kind)
            id = try? container.decode(UUID.self, forKey: .id)
        }
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(UTCTimestamp.text(date))
        }
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = UTCTimestamp.date(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid timestamp \(text)")
            }
            return date
        }
        return decoder
    }

    private static let weekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]

    static func name(of weekday: Weekday) -> String { weekdays[weekday.rawValue - 1] }
    static func weekday(named name: String) -> Weekday? {
        weekdays.firstIndex(of: name).flatMap { Weekday(rawValue: $0 + 1) }
    }
}

/// "2026-12-21T18:00:00.000Z" in integer arithmetic. `Date.ISO8601FormatStyle` cuts the fraction off
/// instead of rounding, which loses a millisecond for about half of all instants.
enum UTCTimestamp {
    private static let day = 86_400_000

    static func text(_ date: Date) -> String {
        let total = Int((date.timeIntervalSince1970 * 1000).rounded())
        let days = total.flooringDivision(by: day)
        let clock = total - days * day
        func pad(_ value: Int, _ width: Int) -> String {
            let text = String(value)
            return String(repeating: "0", count: width - text.count) + text
        }
        return LocalDate(dayNumber: days).iso + "T" + pad(clock / 3_600_000, 2) + ":" + pad(clock / 60_000 % 60, 2)
            + ":" + pad(clock / 1000 % 60, 2) + "." + pad(clock % 1000, 3) + "Z"
    }

    static func date(_ text: String) -> Date? {
        let parts = text.split { "T:.Z".contains($0) }
        // The fixed length also keeps the numbers below far too short to overflow.
        guard text.utf8.count == 24, parts.count == 5, let date = LocalDate(iso: String(parts[0])),
              let hour = Int(parts[1]), let minute = Int(parts[2]), let second = Int(parts[3]),
              let millisecond = Int(parts[4]) else { return nil }
        let clock = ((hour * 60 + minute) * 60 + second) * 1000 + millisecond
        let instant = Date(timeIntervalSince1970: Double(date.dayNumber * day + clock) / 1000)
        // Writing it back catches whatever the parsing let through, such as an hour of 25.
        return Self.text(instant) == text ? instant : nil
    }
}
