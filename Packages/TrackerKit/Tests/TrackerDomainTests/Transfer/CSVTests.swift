import Foundation
import Testing
@testable import TrackerDomain

@Suite struct CSVTests {
    private func cell(_ cell: CSVCell, _ dialect: CSVDialect = .comma, labels: [String: String] = [:]) -> String {
        let text = CSVTable(columns: ["c"], rows: [[cell]]).text(dialect, labels: labels)
        return String(text.dropFirst("c\r\n".count).dropLast())  // "\r\n" is one character.
    }

    // MARK: Writing

    @Test func quotesOnlyWhatNeedsIt() {
        #expect(cell(.text("Сирники")) == "Сирники")
        #expect(cell(.text("Риба, соус")) == "\"Риба, соус\"")
        #expect(cell(.text("a;b"), .comma) == "\"a;b\"")
        #expect(cell(.text("Кава \"Лате\"")) == "\"Кава \"\"Лате\"\"\"")
        #expect(cell(.text("два\nрядки")) == "\"два\nрядки\"")
        #expect(cell(.text("")) == "")
        #expect(cell(.text(" відступ ")) == "\" відступ \"")
    }

    @Test func formulasBecomeText() {
        for text in ["=1+1", "+380501234567", "-5 г солі", "@SUM(A1)", "＝1", "  =1+1", "\u{00A0}-1"] {
            #expect(cell(.text(text)).contains("'" + text), "\(text)")
        }
        #expect(cell(.text("=HYPERLINK(\"http://x\",\"y\")")) == "\"'=HYPERLINK(\"\"http://x\"\",\"\"y\"\")\"")
        #expect(cell(.text("\t=1+1")) == "\"'\t=1+1\"")
        #expect(cell(.text("\r=1+1")) == "\"'\r=1+1\"")
        #expect(cell(.text("a=b")) == "a=b")
        // Translations and headers go through the same door.
        #expect(cell(.code("state", "planned"), labels: ["state.planned": "=план"]) == "'=план")
        #expect(CSVTable(columns: ["c"], rows: []).text(.comma, labels: ["c": "-c"]) == "'-c\r\n")
        // A negative number is a number.
        #expect(cell(.number("-5.2")) == "-5.2")
    }

    @Test func numbersFollowTheDialect() {
        #expect(cell(.number("1234.56"), .comma) == "1234.56")
        #expect(cell(.number("1234.56"), .semicolon) == "1234,56")
        #expect(cell(.number(Rational(2, 3)), .semicolon) == "0,6667")
        #expect(cell(.number(200)) == "200")
        #expect(cell(.number("187.5", places: 0)) == "188")
        #expect(cell(.number(ifKnown: nil)) == "")
        #expect(cell(.number(ifKnown: 0)) == "0")
        #expect(cell(.date(day("2026-02-01"))) == "2026-02-01")
        #expect(cell(.time(LocalTime(text: "9:05")!)) == "09:05")
        #expect(cell(.flag(true)) == "yes" && cell(.flag(false), labels: ["flag.no": "ні"]) == "ні")
    }

    @Test func fileStartsWithAMarkOnRequest() {
        let table = CSVTable(columns: ["energy_kcal", "food"], rows: [[.number(260), .text("Риба")]])
        let marked = table.data(.semicolon, labels: ["energy_kcal": "Енергія, ккал"])
        #expect(Array(marked.prefix(3)) == [0xEF, 0xBB, 0xBF])
        #expect(String(decoding: marked.dropFirst(3), as: UTF8.self) == "\"Енергія, ккал\";food\r\n260;Риба\r\n")
        #expect(String(decoding: table.data(.comma, byteOrderMark: false), as: UTF8.self) == "energy_kcal,food\r\n260,Риба\r\n")
    }

    /// Any table read back by the rules of RFC 4180 has the same cells.
    @Test(arguments: 0..<20) func anyTextSurvivesReading(seed: Int) throws {
        var generator = SeededGenerator(seed: seed)
        let pieces = ["a", "ї", " ", ",", ";", "\"", "\n", "\r\n", "\r", "\t", "=", "-", "'", "1", "🥟", "\u{301}"]
        for dialect in CSVDialect.allCases {
            let rows = (0..<20).map { _ in
                (0..<4).map { _ in
                    (0..<Int.random(in: 0...5, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }.joined()
                }
            }
            let table = CSVTable(columns: ["a", "b", "c", "d"], rows: rows.map { $0.map(CSVCell.text) })
            let read = try CSVReader.rows(table.text(dialect), separator: dialect == .comma ? "," : ";")
            #expect(read.count == 21 && read[0] == ["a", "b", "c", "d"])
            for (written, found) in zip(rows.joined(), read.dropFirst().joined()) {
                #expect(found == written || found == "'" + written)
                let start = found.unicodeScalars.first { $0 != " " }
                #expect(!["=", "-", "\t", "\r", "\n"].contains(start), "\(found.debugDescription) would run as a formula")
            }
        }
    }

    // MARK: Meals

    private func column(_ name: String, of table: CSVTable, labels: [String: String] = [:]) throws -> [String] {
        let rows = try CSVReader.rows(table.text(.comma, labels: labels), separator: ",")
        let index = try #require(rows[0].firstIndex(of: name))
        return rows.dropFirst().map { $0[index] }
    }

    @Test func everyComponentIsOneRow() throws {
        let bench = Workbench()
        let shake = Sample.shake(createdAt: at("2026-12-20", "19:00"))
        let onlyCalories = Sample.food("Сирники", [197, nil, nil, nil])
        let lunch = Sample.meal([
            MealComponent(food: Sample.fish, quantity: EnteredQuantity(1, .package, fraction: Rational(2, 5))),
            MealComponent(food: onlyCalories, quantity: EnteredQuantity(174, .gram), evidence: .init(.visualEstimate)),
            MealComponent(food: Sample.powder, quantity: EnteredQuantity(6, .teaspoon, fill: .largeHeap)),
            MealComponent(food: Sample.fish, portion: .unknown(for: Sample.fish)),
        ], at: at("2026-12-21", "13:05"))
        var breakfast = Sample.half(of: shake, "2026-12-22", "09:00", state: .planned)
        breakfast.timePrecision = .mealSlot
        let skipped = Sample.meal([], at: at("2026-12-20", "09:00"), slot: .breakfast, state: .skipped)
        let draft = Sample.fishMeal(state: .draft)
        let table = DiaryTables.mealComponents([breakfast, draft, lunch, skipped], calendar: bench.calendar)

        #expect(table.text(.comma) == """
            date,time,zone,meal,state,food,amount,unit,energy_kcal,protein_g,fat_g,saturated_fat_g,carbohydrate_g,sugars_g,fiber_g,salt_g,\
            coverage,source,evidence,estimate,record_id
            2026-12-20,09:00,Europe/Kyiv,breakfast,skipped,,,,,,,,,,,,,,,,\(skipped.id)
            2026-12-21,13:05,Europe/Kyiv,lunch,consumed,Риба в томатному соусі,200,g,260,10.4,16.2,,16.6,,,,complete,manual,user,no,\(lunch.id)
            2026-12-21,13:05,Europe/Kyiv,lunch,consumed,Сирники,174,g,342.78,,,,,,,,partial,manual,visual_estimate,yes,\(lunch.id)
            2026-12-21,13:05,Europe/Kyiv,lunch,consumed,Протеїн,6,tsp,,,,,,,,,none,manual,user,no,\(lunch.id)
            2026-12-21,13:05,Europe/Kyiv,lunch,consumed,Риба в томатному соусі,,,,,,,,,,,none,manual,unknown,no,\(lunch.id)
            2026-12-22,,Europe/Kyiv,dinner,planned,Протеїновий коктейль,0.5,fraction_of_batch,165,22.9,1.66,,13.72,,,,complete,recipe,user,no,\(breakfast.id)

            """.replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(try column("meal", of: table, labels: ["meal.lunch": "обід"])[1] == "обід")
    }

    /// What a label states beyond calories and macros. Fibre that only one ingredient of a stew states is a
    /// part of the fibre, and the row says so.
    @Test func labelValuesHaveColumnsOfTheirOwn() throws {
        var oats = Sample.powder
        oats.nutrients[.fiber] = NutrientAmount(10)
        oats.nutrients[.salt] = NutrientAmount("0.5")
        let porridge = Batch(name: "Каша", createdAt: at("2026-12-21", "08:00"), zoneID: "Europe/Kyiv", ingredients: [
            MealComponent(food: oats, quantity: EnteredQuantity(100, .gram)), MealComponent(food: Sample.milk, quantity: EnteredQuantity(200, .milliliter)),
        ])
        let table = DiaryTables.mealComponents([
            Sample.meal([MealComponent(food: oats, quantity: EnteredQuantity(50, .gram))], at: at("2026-12-21", "08:00")),
            Sample.half(of: porridge, "2026-12-21", "09:00"),
        ], calendar: kyiv)
        #expect(try column("fiber_g", of: table) == ["5", "5"] && column("salt_g", of: table) == ["0.25", "0.25"])
        #expect(try column("sugars_g", of: table) == ["", ""] && column("coverage", of: table) == ["complete", "partial"])
    }

    /// Leftovers are not part of what was eaten.
    @Test func amountIsWhatWasEaten() throws {
        let plate = Sample.meal([MealComponent(
            food: Sample.fish, quantity: EnteredQuantity(300, .gram),
            deductions: [PortionDeduction(reason: .leftover, quantity: EnteredQuantity(100, .gram))]
        )], at: at("2026-12-21", "13:00"))
        let table = DiaryTables.mealComponents([plate], calendar: kyiv)
        #expect(try column("amount", of: table) == ["200"] && column("energy_kcal", of: table) == ["260"])
    }

    /// A meal after midnight abroad lands on the reporting day in both tables.
    @Test func bothTablesUseTheReportingZone() throws {
        var late = Sample.fishMeal(200, "2026-12-22", "00:30")
        late.zoneID = "Europe/London"
        let london = ReportingCalendar(zoneID: "Europe/London")
        for (calendar, date, time) in [(kyiv, "2026-12-22", "00:30"), (london, "2026-12-21", "22:30")] {
            let meals = DiaryTables.mealComponents([late], calendar: calendar)
            #expect(try column("date", of: meals) == [date] && column("time", of: meals) == [time])
            #expect(try column("zone", of: meals) == [calendar.zoneID])
            let ledger = IntakeLedger(range: calendar.week(containing: day("2026-12-21")), calendar: calendar,
                                      meals: [late], reviews: [])
            let summary = DiaryTables.dailySummary(ledger.days)
            let row = try #require(try column("date", of: summary).firstIndex(of: date))
            #expect(try column("energy_food_kcal", of: summary)[row] == "260")
        }
    }

    // MARK: Days

    @Test func unknownIsNeverZeroInTheSummary() throws {
        let start = day("2026-12-21")
        let onlyCalories = MealComponent(food: Sample.food("Сирники", [197, nil, nil, nil]), quantity: EnteredQuantity(174, .gram))
        let fish = MealComponent(food: Sample.fish, quantity: EnteredQuantity(200, .gram))
        let ledger = IntakeLedger(
            range: DayRange(start: start, end: start.adding(days: 5)), calendar: kyiv,
            meals: [
                Sample.meal([fish, onlyCalories], at: at("2026-12-21", "13:00")),
                Sample.meal([onlyCalories], at: at("2026-12-22", "13:00")),
                Sample.meal([fish], at: at("2026-12-23", "13:00"), state: .planned),
            ],
            reviews: [DayReview(date: start, intakeComplete: true), DayReview(date: start.adding(days: 3), intakeComplete: true)]
        )
        #expect(DiaryTables.dailySummary(ledger.days).text(.semicolon) == """
            date;energy_food_kcal;energy_coverage;protein_food_g;protein_coverage;fat_food_g;fat_coverage;carbohydrate_food_g;carbohydrate_coverage;day_complete
            2026-12-21;602,78;complete;10,4;partial;16,2;partial;16,6;partial;yes
            2026-12-22;342,78;complete;;none;;none;;none;no
            2026-12-23;;none;;none;;none;;none;no
            2026-12-24;0;complete;0;complete;0;complete;0;complete;yes
            2026-12-25;;none;;none;;none;;none;no

            """.replacingOccurrences(of: "\n", with: "\r\n"))
    }

    /// Eaten rows add up to the summary, so the two files never contradict each other.
    @Test(arguments: 0..<8) func rowsAddUpToTheSummary(seed: Int) throws {
        var generator = SeededGenerator(seed: seed)
        let bench = Workbench()
        try RandomDiary.fill(bench, using: &generator)
        let ledger = try bench.ledger(.month, "2026-12-15")
        let meals = try bench.engine.fetch(MealEntry.self).map(\.value)
        let table = DiaryTables.mealComponents(meals, calendar: bench.calendar)
        let date = 0, state = 4, energy = 8
        #expect(table.columns[date] == "date" && table.columns[state] == "state" && table.columns[energy] == "energy_kcal")
        for day in ledger.days {
            let eaten = table.rows.filter { $0[date] == .date(day.date) && $0[state] == .code("state", "consumed") }
            let values = eaten.compactMap { row -> Rational? in
                if case .number(let value, _) = row[energy] { return value }
                return nil
            }
            #expect((values.isEmpty ? nil : values.sum()) == day.totals[.energy].knownValue)
        }
    }
}

/// Reads RFC 4180 text the way a spreadsheet does. Tests only.
private enum CSVReader {
    struct Malformed: Error {}

    static func rows(_ text: String, separator: Unicode.Scalar) throws -> [[String]] {
        var rows: [[String]] = [[]]
        var field = String.UnicodeScalarView()
        var scalars = Array(text.unicodeScalars)[...]
        var isQuoted = false
        while let scalar = scalars.popFirst() {
            if isQuoted {
                if scalar != "\"" {
                    field.append(scalar)
                } else if scalars.first == "\"" {
                    field.append(scalars.removeFirst())
                } else {
                    isQuoted = false
                }
            } else if scalar == "\"" {
                guard field.isEmpty else { throw Malformed() }
                isQuoted = true
            } else if scalar == separator {
                rows[rows.count - 1].append(String(field))
                field = String.UnicodeScalarView()
            } else if scalar == "\r", scalars.first == "\n" {
                scalars.removeFirst()
                rows[rows.count - 1].append(String(field))
                field = String.UnicodeScalarView()
                rows.append([])
            } else {
                field.append(scalar)
            }
        }
        guard rows.removeLast().isEmpty, field.isEmpty, !isQuoted else { throw Malformed() }
        return rows
    }
}
