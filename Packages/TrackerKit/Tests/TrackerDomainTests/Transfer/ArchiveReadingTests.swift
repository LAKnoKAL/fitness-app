import Foundation
import Testing
@testable import TrackerDomain

@Suite struct ArchiveReadingTests {
    private func diary() throws -> Workbench {
        let bench = Workbench()
        try bench.save(Sample.fishMeal(200))
        try bench.save(Sample.weight("82.35", "2026-12-21"))
        try bench.save(Sample.goal(2200, from: "2026-12-01"))
        return bench
    }

    /// Changes one record as a person with a text editor would, then signs the file again when asked to.
    private func edited(
        _ bench: Workbench, kind: String, signing: Bool = true, _ edit: (inout [String: Any]) throws -> Void
    ) throws -> Data {
        var file = try #require(try JSONSerialization.jsonObject(with: bench.export().encoded()) as? [String: Any])
        var records = try #require(file["records"] as? [[String: Any]])
        let index = try #require(records.firstIndex { $0["kind"] as? String == kind })
        try edit(&records[index])
        file["records"] = records
        return try signing ? Self.signed(file) : JSONSerialization.data(withJSONObject: file)
    }

    private static func signed(_ object: [String: Any]) throws -> Data {
        var file = object
        let records = try JSONText(JSONSerialization.data(withJSONObject: object["records"] ?? []))
        let texts = try #require(records.elements(records.root)).map(records.compact)
        file["checksum"] = SHA256Digest.hexString(Data(texts.joined(separator: Data("\n".utf8))))
        // Same options as above, so the record texts stay the ones that were hashed.
        return try JSONSerialization.data(withJSONObject: file)
    }

    private func problem(in file: Data) throws -> ArchiveProblem {
        let archive = try DiaryArchive(reading: file)
        #expect(archive.problems.count == 1)
        #expect(archive.records.count == 2, "The other records stay usable")
        return try #require(archive.problems.first)
    }

    // MARK: The file as a whole

    @Test func aChangedAmountIsNoticed() throws {
        let file = String(decoding: try diary().export().encoded(), as: UTF8.self)
        let tampered = file.replacingOccurrences(of: #""kilograms": "82.35""#, with: #""kilograms": "72.35""#)
        #expect(tampered != file)
        #expect(throws: ArchiveError.checksumMismatch) { try DiaryArchive(reading: Data(tampered.utf8)) }
        let resigned = file.replacing(/"checksum": "(..)/) { "\"checksum\": \"" + ($0.1 == "00" ? "11" : "00") }
        #expect(throws: ArchiveError.checksumMismatch) { try DiaryArchive(reading: Data(resigned.utf8)) }
        // Removing a whole record is noticed too.
        let shortened = try edited(diary(), kind: "weight", signing: false) { $0 = [:] }
        #expect(throws: ArchiveError.checksumMismatch) { try DiaryArchive(reading: shortened) }
    }

    @Test func aCutFileIsReportedAsCut() throws {
        let file = try diary().export().encoded()
        let end = file.count - 2  // The last bytes are the closing brace and a line break.
        for length in [60, 200, file.count / 2, end - 10, end] {
            #expect(throws: ArchiveError.truncated, "\(length)") { try DiaryArchive(reading: file.prefix(length)) }
        }
        #expect(throws: ArchiveError.damaged) { try DiaryArchive(reading: file.dropLast(20) + Data("}]!".utf8)) }
    }

    @Test func aNewerFormatAsksForAnUpdate() throws {
        let file = String(decoding: try diary().export().encoded(), as: UTF8.self)
        let newer = file.replacingOccurrences(of: #""schemaVersion": 1"#, with: #""schemaVersion": 7"#)
        #expect(throws: ArchiveError.newerVersion(7)) { try DiaryArchive(reading: Data(newer.utf8)) }
        // The answer does not depend on understanding anything else in the file.
        let redesigned = #"{"format":"tracker-diary","schemaVersion":2,"records":{"meal":[]},"checksum":null}"#
        #expect(throws: ArchiveError.newerVersion(2)) { try DiaryArchive(reading: Data(redesigned.utf8)) }
    }

    @Test func otherFilesAreNotArchives() {
        for text in ["", "  ", "%PDF-1.7", "[]", "{}", "12", #"{"records":[]}"#, #"{"format":"other","schemaVersion":1,"records":[]}"#,
                     "date;kcal\r\n2026-12-21;260", #"{"unfinished":"#, #"{"format":"tracker-diary","schemaVersion":1}"#] {
            #expect(throws: ArchiveError.notAnArchive, "\(text)") { try DiaryArchive(reading: Data(text.utf8)) }
        }
        #expect(throws: ArchiveError.notAnArchive) { try DiaryArchive(reading: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00])) }
    }

    @Test func aBrokenHeaderIsDamage() throws {
        let file = String(decoding: try diary().export().encoded(), as: UTF8.self)
        for (good, bad) in [(#""weekStart": "monday""#, #""weekStart": "someday""#), (#""schemaVersion": 1"#, #""schemaVersion": 0"#),
                            (#""exportedAt": "2026-12-21T18"#, #""exportedAt": "2026-12-21T28"#), (#""reportingZone""#, #""zone""#)] {
            let broken = file.replacingOccurrences(of: good, with: bad)
            #expect(broken != file)
            #expect(throws: ArchiveError.damaged, "\(bad)") { try DiaryArchive(reading: Data(broken.utf8)) }
        }
    }

    @Test func hugeFilesAreRefusedBeforeReading() throws {
        let file = try diary().export().encoded()
        #expect(throws: ArchiveError.tooLarge(bytes: file.count, limit: 100)) {
            try DiaryArchive(reading: file, maximumBytes: 100)
        }
        #expect(throws: ArchiveError.damaged) {
            let bomb = #"{"format":"tracker-diary","schemaVersion":1,"records":"# + String(repeating: "[", count: 200_000)
            return try DiaryArchive(reading: Data(bomb.utf8))
        }
    }

    /// Whatever one flipped byte does to a file, a changed record never gets through.
    @Test(arguments: 0..<6) func flippedBytesNeverChangeARecord(seed: Int) throws {
        var generator = SeededGenerator(seed: seed)
        let original = try diary().export()
        let file = try original.encoded()
        let genuine = Dictionary(uniqueKeysWithValues: original.records.map { ($0.key, $0.payload) })
        var refused = 0
        for _ in 0..<50 {
            var bytes = [UInt8](file)
            bytes[Int.random(in: 0..<bytes.count, using: &generator)] ^= 1 << UInt8.random(in: 0..<7, using: &generator)
            guard let archive = try? DiaryArchive(reading: Data(bytes)) else {
                refused += 1
                continue
            }
            for record in archive.records { #expect(record.payload == genuine[record.key]) }
        }
        #expect(refused > 0)
    }

    // MARK: Single records

    @Test func brokenRecordsAreListedOneByOne() throws {
        let bench = try diary()
        let weight = try #require(try bench.engine.fetch(WeightEntry.self).first).value

        let unknown = try problem(in: edited(bench, kind: "weight") { $0["kind"] = "mood" })
        #expect(unknown.reason == .unknownKind && unknown.kind == "mood" && unknown.recordID == weight.id)
        #expect(unknown.position == 1)

        #expect(try problem(in: edited(bench, kind: "weight") { $0["revision"] = "two" }).reason == .malformed)
        #expect(try problem(in: edited(bench, kind: "weight") { $0["payload"] = nil }).reason == .malformed)
        #expect(try problem(in: edited(bench, kind: "weight") { $0["id"] = "x" }).recordID == nil)
        #expect(try problem(in: edited(bench, kind: "weight") { $0["payload"] = ["kilograms": "82"] }).reason == .undecodable)
        #expect(try problem(in: edited(bench, kind: "weight") { $0["payload"] = "text" }).reason == .undecodable)
        #expect(try problem(in: edited(bench, kind: "weight") { $0["payloadVersion"] = 9 }).reason == .newerPayload(9))
        #expect(try problem(in: edited(bench, kind: "weight") { $0["kind"] = "message" }).reason == .notAccepted)
        #expect(try problem(in: edited(bench, kind: "weight") { $0["id"] = UUID().uuidString }).reason == .impossibleValue("id"))
    }

    @Test func impossibleValuesAreRefused() throws {
        let bench = try diary()
        func reason(_ kind: String, _ edit: @escaping (inout [String: Any]) throws -> Void) throws -> ArchiveProblem.Reason {
            try problem(in: edited(bench, kind: kind) { record in
                var payload = try #require(record["payload"] as? [String: Any])
                try edit(&payload)
                record["payload"] = payload
            }).reason
        }
        #expect(try reason("weight") { $0["kilograms"] = "-82" } == .impossibleValue("kilograms"))
        #expect(try reason("weight") { $0["kilograms"] = "82350" } == .impossibleValue("kilograms"))
        #expect(try reason("weight") { $0["kilograms"] = "1/0" } == .undecodable)
        #expect(try reason("weight") { $0["instant"] = Int64.max } == .impossibleValue("instant"))
        #expect(try reason("goal") { $0["effectiveFrom"] = "2026-02-30" } == .undecodable)
        #expect(try reason("goal") { $0["effectiveFrom"] = "0001-01-01" } == .impossibleValue("index"))
        #expect(try reason("goal") { $0["target"] = ["style": "atMost", "value": "-5"] } == .impossibleValue("target"))
        #expect(try reason("goal") { $0["target"] = ["style": "range", "value": "5", "upper": "4"] } == .impossibleValue("target"))
        #expect(try reason("meal") { $0["state"] = "proposed" } == .notAccepted)
        #expect(try reason("meal") { $0["state"] = "eaten" } == .undecodable)
        func editFood(_ edit: @escaping (inout [String: Any]) -> Void) throws -> ArchiveProblem.Reason {
            try reason("meal") { meal in
                var components = try #require(meal["components"] as? [[String: Any]])
                var food = try #require(components[0]["food"] as? [String: Any])
                edit(&food)
                components[0]["food"] = food
                meal["components"] = components
            }
        }
        #expect(try editFood { $0["basis"] = ["amount": "0", "unit": "g"] } == .impossibleValue("basis"))
        #expect(try editFood { $0["nutrients"] = ["energy": ["v": "-130"]] } == .impossibleValue("nutrients"))
    }

    /// Records with a derived identity must carry the one that belongs to their content.
    @Test func derivedIdentitiesAreChecked() throws {
        func field<R: PlausibilityChecked>(_ record: R) -> String? { record.impossibleField }
        var review = DayReview(date: day("2026-12-21"), intakeComplete: true)
        #expect(field(review) == nil)
        review.date = day("2026-12-22")
        #expect(field(review) == "id")
        var habit = try #require(FoodHabit(
            spelling: "протеїн", component: MealComponent(food: Sample.powder, quantity: EnteredQuantity(40, .gram)),
            at: at("2026-12-21", "19:00")
        ))
        #expect(field(habit) == nil)
        habit.id = UUID()
        #expect(field(habit) == "id")
        var override = GoalOverride(metric: .steps, period: .day, start: day("2026-12-21"), target: GoalTarget(.atLeast, 9000))
        #expect(field(override) == nil)
        override.period = .week
        #expect(field(override) == "id")
        var preferences = Preferences()
        #expect(field(preferences) == nil)
        preferences.expenditure = .formula(activityFactor: -1)
        #expect(field(preferences) == "expenditure")
        preferences.upperReferences = [PersonalUpperReference(nutrient: .vitaminD, value: 100, scope: .total)]
        #expect(field(preferences) == "expenditure")
        preferences.upperReferences.append(PersonalUpperReference(nutrient: .zinc, value: 0, scope: .supplementsOnly))
        #expect(field(preferences) == "upperReferences")
        // Morning, midday, evening: two at one hour or the wrong way round could not be corrected one by one.
        for (morning, midday, evening) in [("13:00", "13:00", "19:00"), ("08:00", "20:00", "19:00")] {
            preferences.reminders.morning = LocalTime(text: morning)!
            preferences.reminders.midday = LocalTime(text: midday)!
            preferences.reminders.evening = LocalTime(text: evening)!
            #expect(field(preferences) == "reminders")
        }
        preferences.reminders = ReminderPreferences()
        preferences.reminders.snoozeMinutes = 0
        #expect(field(preferences) == "reminders")
        preferences.profile.birthYear = 26
        #expect(field(preferences) == "profile")
        preferences.id = UUID()
        #expect(field(preferences) == "id")

        var shake = Sample.shake(createdAt: at("2026-12-21", "19:00"))
        shake.discards = [BatchDiscard(fraction: Rational(1, 2), instant: at("2026-12-21", "20:00"), reason: .spilled)]
        #expect(field(shake) == nil)
        shake.discards.append(BatchDiscard(fraction: Rational(2, 3), instant: at("2026-12-21", "20:00"), reason: .spoiled))
        #expect(field(shake) == "discards")
    }

    @Test func theSameRecordTwiceIsAProblem() throws {
        let bench = try diary()
        var file = try #require(try JSONSerialization.jsonObject(with: bench.export().encoded()) as? [String: Any])
        let records = try #require(file["records"] as? [[String: Any]])
        file["records"] = records + [records[0]]
        let archive = try DiaryArchive(reading: Self.signed(file))
        #expect(archive.records.count == 3)
        #expect(archive.problems.map(\.reason) == [.repeated] && archive.problems[0].position == 3)
    }

    /// A file that says "food only" and brings doses along is not what the person agreed to import.
    @Test func recordsOutsideTheAnnouncedSectionsAreRefused() throws {
        let file = String(decoding: try diary().export([.food, .weight, .goals]).encoded(), as: UTF8.self)
        let hidden = file.replacingOccurrences(of: "    \"weight\"\n", with: "    \"notes\"\n")
        #expect(hidden != file)
        #expect(try problem(in: Data(hidden.utf8)).reason == .notAccepted)
    }

    /// Fields this version does not know stay in the payload for the version that does.
    @Test func unknownFieldsAreKept() throws {
        let bench = try diary()
        let file = try edited(bench, kind: "weight") { record in
            var payload = try #require(record["payload"] as? [String: Any])
            payload["bodyFat"] = "21.5"
            record["payload"] = payload
            record["comment"] = "later version"
        }
        let archive = try DiaryArchive(reading: file)
        #expect(archive.problems.isEmpty)
        let weight = try #require(archive.records.first { $0.key.kind == .weight })
        #expect(String(decoding: weight.payload, as: UTF8.self).contains(#""bodyFat":"21.5""#))
    }

    @Test func timestampsAreExact() {
        var generator = SeededGenerator(seed: 1)
        for _ in 0..<5000 {
            let milliseconds = Int.random(in: -2_000_000_000_000...7_000_000_000_000, using: &generator)
            let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            #expect(UTCTimestamp.date(UTCTimestamp.text(date)) == date)
        }
        #expect(UTCTimestamp.text(at("2026-12-21", "20:00")) == "2026-12-21T18:00:00.000Z")
        for bad in ["2026-12-21T18:00:00Z", "2026-12-21T24:00:00.000Z", "2026-02-30T10:00:00.000Z", "2026-12-21 18:00:00.000Z",
                    "2026-12-21T18:00:00.000+", "2026-12-21T1:1:99999999.1Z", ""] {
            #expect(UTCTimestamp.date(bad) == nil, "\(bad)")
        }
    }
}
