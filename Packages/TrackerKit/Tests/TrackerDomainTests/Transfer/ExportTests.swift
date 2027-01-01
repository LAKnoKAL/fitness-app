import Foundation
import Testing
@testable import TrackerDomain

/// Tables and printed reports: they agree with the screens and hold only what was chosen.
@Suite struct ExportTests {
    private static let everything = Set(ExportPart.allCases)
    private static let withoutDoses = everything.subtracting([.doses])

    // MARK: Pills

    /// Two diaries differ in nothing but pills. Without the part "doses" their files are the same.
    @Test(arguments: 0..<6) func aFileWithoutPillsHoldsNoTraceOfThem(seed: Int) throws {
        var generator = SeededGenerator(seed: seed)
        let plain = Workbench(now: at("2026-12-20", "20:00")), pills = Workbench(now: at("2026-12-20", "20:00"))
        try RandomDiary.fill(plain, using: &generator)
        let vitamin = Sample.goal(25, from: "2026-12-01", metric: .nutrient(.vitaminD)), weight = Sample.goal(78, from: "2026-12-01", metric: .weight)
        try plain.save(vitamin, weight)
        try pills.importing(plain.export().encoded())
        let product = try pills.takeDaily(Self.powder, from: "2026-12-10", through: "2026-12-20")
        try pills.save(Sample.goal(1, from: "2026-12-01", metric: .adherence(product.id)))

        for scope in [ReportScope.day, .week, .month] {
            for parts in [Self.withoutDoses, []] {
                let (one, other) = (try plain.exported(scope, parts), try pills.exported(scope, parts))
                #expect(one.content.tables.map(\.table) == other.content.tables.map(\.table))
                #expect(one.report == other.report)
                #expect(one.content.supplements == nil && one.content.doses == nil && one.content.products.isEmpty)
            }
            #expect(try plain.exported(scope, Self.everything).report != pills.exported(scope, Self.everything).report)
        }
        #expect(try pills.exported(.week, Self.withoutDoses).content.tables.first { $0.id == "days" }?.table.columns
            == ["date", "energy_food_kcal", "energy_coverage", "protein_food_g", "protein_coverage", "fat_food_g", "fat_coverage",
                "carbohydrate_food_g", "carbohydrate_coverage", "day_complete", "note"])
    }

    /// Food, supplements and their sum side by side, and the sum is the number on Today and in the Diary.
    @Test func dailyTotalsAgreeWithTheScreens() throws {
        let bench = Workbench(now: at("2026-12-22", "20:00"))
        try bench.save(Sample.fishMeal(200, "2026-12-21"))
        try bench.save(DayReview(date: day("2026-12-21"), intakeComplete: true))
        try bench.takeDaily(Self.powder, from: "2026-12-21", through: "2026-12-22")
        let content = try bench.exported(.week, [.doses]).content
        let table = try #require(content.tables.first { $0.id == "days" }).table
        #expect(table.text(.comma) == """
            date,energy_food_kcal,energy_supplements_kcal,energy_total_kcal,energy_coverage,\
            protein_food_g,protein_supplements_g,protein_total_g,protein_coverage,\
            fat_food_g,fat_supplements_g,fat_total_g,fat_coverage,\
            carbohydrate_food_g,carbohydrate_supplements_g,carbohydrate_total_g,carbohydrate_coverage,day_complete
            2026-12-21,260,120,380,complete,10.4,20,30.4,complete,16.2,,16.2,complete,16.6,,16.6,complete,yes
            2026-12-22,,120,120,none,,20,20,none,,,,none,,,,none,no

            """.replacingOccurrences(of: "\n", with: "\r\n"))
        let today = try IntakeLedger.load(content.range, calendar: kyiv, now: bench.clock.now, from: bench.engine)
        #expect(today.days.prefix(2).map(\.eatenEnergy) == [380, 120] && content.days == today)
    }

    // MARK: Days and nutrients

    /// A day that has not come yet is no gap. Its plans are in the list of meals.
    @Test func daysAheadAreNotListedAsEmpty() throws {
        let bench = Workbench(now: at("2026-12-23", "09:00"))
        try bench.save(Sample.fishMeal(200, "2026-12-21"), Sample.fishMeal(200, "2026-12-24", state: .planned))
        let content = try bench.exported(.week, []).content
        #expect(content.startedDays.map(\.date.iso) == ["2026-12-21", "2026-12-22", "2026-12-23"])
        #expect(content.tables.first { $0.id == "days" }?.table.rows.count == 3)
        #expect(content.tables.first { $0.id == "meals" }?.table.rows.map { $0[4] } == [.code("state", "consumed"), .code("state", "planned")])
    }

    /// A few words about a day, even about one that is still ahead. They follow the switch for notes.
    @Test func aNoteStandsNextToItsDay() throws {
        let bench = Workbench(now: at("2026-12-22", "20:00"))
        try bench.save(Sample.fishMeal(200, "2026-12-21"))
        try bench.save(DayReview(date: day("2026-12-21"), intakeComplete: true, note: "Свято"),
                       DayReview(date: day("2026-12-24"), intakeComplete: false, note: "Гості"))
        func days(_ parts: Set<ExportPart>) throws -> CSVTable {
            try #require(try bench.exported(.week, parts).content.tables.first { $0.id == "days" }).table
        }
        let table = try days([.notes])
        #expect(table.columns.last == "note")
        #expect(table.rows.compactMap(\.first) == ["2026-12-21", "2026-12-22", "2026-12-24"].map { .date(day($0)) })
        #expect(table.rows.compactMap(\.last) == [.text("Свято"), .empty, .text("Гості")])
        #expect(try days(Self.everything.subtracting([.notes])).columns.last == "day_complete" && days([]).rows.count == 2)
    }

    /// Whatever the reports count is in a table too, with its unit and with what is unknown.
    @Test func everyNutrientIsInATable() throws {
        let bench = Workbench(now: at("2026-12-22", "20:00"))
        var fish = Sample.fish
        fish.nutrients[.vitaminD] = NutrientAmount(5)
        fish.nutrients[.salt] = NutrientAmount("1.2")
        func meal(_ food: FoodSnapshot, _ iso: String) -> MealEntry {
            Sample.meal([MealComponent(food: food, quantity: EnteredQuantity(200, .gram))], at: at(iso, "13:00"))
        }
        try bench.save(meal(fish, "2026-12-21"), meal(Sample.powder, "2026-12-21"))
        try bench.takeDaily(Self.vitaminD, from: "2026-12-22", through: "2026-12-22")
        func rows(_ parts: Set<ExportPart>) throws -> String {
            try #require(try bench.exported(.week, parts).content.tables.first { $0.id == "nutrients" }).table.text(.comma)
        }
        #expect(try rows([]) == """
            date,nutrient,nutrient_unit,amount_food,coverage,day_complete
            2026-12-21,salt,g,2.4,partial,no
            2026-12-21,vitamin_d,ug,10,partial,no

            """.replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(try rows([.doses]) == """
            date,nutrient,nutrient_unit,amount_food,amount_supplements,amount_total,coverage,day_complete
            2026-12-21,salt,g,2.4,,2.4,partial,no
            2026-12-21,vitamin_d,ug,10,,10,partial,no
            2026-12-22,vitamin_d,ug,,25,25,partial,no

            """.replacingOccurrences(of: "\n", with: "\r\n"), "What was eaten on Tuesday is unknown, so 25 is not all of it")
        let content = try bench.exported(.week, [.doses])
        let stated = Set(content.report.metrics.filter { $0.figure.actual != nil }.compactMap { line -> String? in
            if case .nutrient(let id) = line.metric { id.rawValue } else { nil }
        })
        let main = ["energy", "protein", "fat", "carbohydrate"]
        #expect(stated == Set(main + ["salt", "vitamin_d"]))
    }

    /// "The whole diary" reaches from the first record to the last plan and holds goals that start later.
    @Test func theWholeDiaryIsWhole() throws {
        let bench = Workbench(now: at("2026-12-21", "20:00"))
        #expect(try ExportContent.wholeDiary(calendar: kyiv, now: bench.clock.now, from: bench.engine) == DayRange(day: day("2026-12-21")))
        try bench.save(Sample.weight(82, "2026-12-03"), Sample.weight(81, "2026-11-20", source: .health))
        try bench.save(Sample.fishMeal(200, "2026-12-05"), Sample.fishMeal(200, "2026-12-23", state: .planned),
                       Sample.fishMeal(200, "2026-10-01", state: .voided), Sample.fishMeal(200, "2027-02-01", state: .proposed))
        try bench.save(Sample.goal(2200, from: "2026-12-01"), Sample.goal(2000, from: "2027-01-01"))
        try bench.save(GoalOverride(metric: .energyIntake, period: .day, start: day("2026-12-31"), target: GoalTarget(.atMost, 3100)))
        let range = try ExportContent.wholeDiary(calendar: kyiv, now: bench.clock.now, from: bench.engine)
        #expect(range == DayRange(start: day("2026-12-03"), end: day("2026-12-24")))

        func rows(isWhole: Bool, _ id: String) throws -> Int? {
            let content = try ExportContent.load(
                range, isWhole: isWhole, parts: [], calendar: kyiv, now: bench.clock.now, preferences: Preferences(), health: nil, from: bench.engine
            )
            return content.tables.first { $0.id == id }?.table.rows.count
        }
        #expect(try rows(isWhole: true, "goals") == 3 && rows(isWhole: false, "goals") == 1)
        #expect(try rows(isWhole: true, "meals") == 2 && rows(isWhole: true, "days") == 19)

        // A dose nobody answered is the first thing this diary knows about.
        try bench.takeDaily(Self.powder, from: "2026-11-30", through: "2026-11-30", answered: false)
        #expect(try ExportContent.wholeDiary(calendar: kyiv, now: bench.clock.now, from: bench.engine).start == day("2026-11-30"))
    }

    // MARK: Doses, movement and profile

    /// "875/125 мг" is one strength, and a tablet more than the daily plan was not taken "as needed".
    @Test func aDoseIsNamedLikeOnTheScreens() throws {
        let bench = Workbench(now: at("2026-12-21", "20:00"))
        let label = ProductLabel(category: .medication, name: "Препарат", strength: ProductStrength(875, others: [125], "мг"), unit: .tablet)
        let product = try bench.takeDaily(label, from: "2026-12-21", through: "2026-12-21")
        let recorder = DoseRecorder(reader: bench.engine, clock: bench.clock, zoneID: "Europe/Kyiv")
        try bench.engine.apply(recorder.recordAsNeeded(product.id, units: 1, operationID: UUID()))
        let content = try bench.exported(.week, [.doses]).content
        let table = try #require(content.tables.first { $0.id == "doses" }).table, strength = try #require(table.columns.firstIndex(of: "strength"))
        #expect(table.rows.map { $0[strength] } == [.text("875/125 мг"), .text("875/125 мг")])
        #expect(try content.unplannedKind(of: #require(content.doses?.doses.first { $0.planned == nil })) == .offSchedule)
    }

    /// "Yesterday, evening" is stored at the hour of the settings. Nobody took it at 19:00, so no table says so.
    @Test func aPartOfTheDayIsNoClockTime() throws {
        let bench = Workbench(now: at("2026-12-20", "08:00")), product = MedicationProduct(label: Self.vitaminD)
        let editor = MedicationEditor(reader: bench.engine, clock: bench.clock, deviceZone: kyiv.zone)
        try bench.engine.apply(editor.save(product))
        let plan = SchedulePlan(
            recurrence: .daily, slots: [DoseSlot(.evening, units: 1, hours: ReminderPreferences())], firstDay: day("2026-12-20"),
            lastDay: day("2026-12-20"), zone: .followLocal
        )
        try bench.engine.apply(editor.addSchedule(plan, productID: product.id).transaction)
        bench.clock.now = at("2026-12-21", "09:00")
        let evening = try #require(try bench.engine.fetch(Occurrence.self).first?.value)
        let recorder = DoseRecorder(reader: bench.engine, clock: bench.clock, zoneID: "Europe/Kyiv")
        try bench.engine.apply(#require(try recorder.record(.taken(), for: evening.id, at: at("2026-12-20", "19:00"), part: .evening)))
        let table = try #require(try bench.exported(.week, containing: "2026-12-20", [.doses]).content.tables.first { $0.id == "doses" }).table
        let row = Dictionary(uniqueKeysWithValues: zip(table.columns, try #require(table.rows.first)))
        #expect(row["planned_part"] == .code("dose_part", "evening") && row["planned_time"] == .time(LocalTime(text: "19:00")!))
        #expect(row["taken_part"] == .code("dose_part", "evening") && row["taken_time"] == .empty)
    }

    /// The diary counts in Kyiv time, and the person took the 08:00 dose in London at 08:05.
    @Test func bothTimesOfADoseAreInTheZoneOfThePlan() throws {
        let bench = Workbench(now: at("2026-12-21", "07:00")), london = ReportingCalendar(zoneID: "Europe/London")
        let product = try bench.takeDaily(Self.powder, from: "2026-12-21", through: "2026-12-21", zoneID: "Europe/London", at: "08:05")
        let recorder = DoseRecorder(reader: bench.engine, clock: bench.clock, zoneID: "Europe/Kyiv")
        bench.clock.now = at("2026-12-21", "21:30", london)
        try bench.engine.apply(recorder.recordAsNeeded(product.id, units: 2, at: at("2026-12-21", "13:00"), part: .midday, operationID: UUID()))
        let table = try #require(try bench.exported(.week, [.doses]).content.tables.first { $0.id == "doses" }).table
        #expect(table.text(.comma) == """
            planned_date,planned_part,planned_time,zone,product,strength,dose_unit,planned_units,dose_state,\
            taken_date,taken_part,taken_time,taken_units,reason,note
            2026-12-21,,08:00,Europe/London,Протеїн з вітаміном D,,scoop,1,taken,2026-12-21,,08:05,1,,
            ,,,Europe/Kyiv,Протеїн з вітаміном D,,scoop,,taken,2026-12-21,midday,,2,,

            """.replacingOccurrences(of: "\n", with: "\r\n"))
    }

    /// An hour and a half without the watch is no whole day. The steps of an iPhone without a watch are, and those of a day
    /// that still runs are not.
    @Test func hoursWithoutDataAreCounted() throws {
        let bench = Workbench(now: at("2026-12-24", "09:00"))
        var health = HealthSnapshot(basis: .init(zoneID: "Europe/Kyiv", metrics: Set(HealthMetric.allCases)))
        func resting(_ iso: String, from: String) -> HealthDayTotal {
            HealthDayTotal(.restingEnergy, on: day(iso), value: 1900, firstSample: at(iso, from), lastSample: at(iso, "23:59"))
        }
        health.replace(
            DayRange(start: day("2026-12-21"), end: day("2026-12-25")),
            totals: [
                resting("2026-12-21", from: "00:10"), resting("2026-12-22", from: "01:30"),
                HealthDayTotal(.steps, on: day("2026-12-23"), value: 8000), HealthDayTotal(.steps, on: day("2026-12-24"), value: 900),
            ],
            workouts: [], bodyMass: [], refreshedAt: at("2026-12-24", "08:00")
        )
        let table = try #require(try bench.exported(.week, [.health], health: health).content.tables.first { $0.id == "activity" }).table
        #expect(table.text(.comma) == """
            date,active_energy_kcal,resting_energy_kcal,steps,exercise_minutes,whole_day,hours_without_data,burn_estimate_kcal
            2026-12-21,,1900,,,yes,,
            2026-12-22,,1900,,,no,1.5,
            2026-12-23,,,8000,,yes,,
            2026-12-24,,,900,,no,,

            """.replacingOccurrences(of: "\n", with: "\r\n"))
    }

    /// Which workout it was, how long it took, and the estimate next to what Health knows.
    @Test func movementSaysWhatAndHowLong() throws {
        let bench = Workbench(now: at("2026-12-23", "09:00"))
        var health = HealthSnapshot(basis: .init(zoneID: "Europe/Kyiv", metrics: Set(HealthMetric.allCases)))
        let start = at("2026-12-21", "18:00")
        health.replace(
            DayRange(day: day("2026-12-21")), totals: [HealthDayTotal(.activeEnergy, on: day("2026-12-21"), value: 600)],
            workouts: [HealthWorkout(start: start, end: start.addingTimeInterval(5400), activityCode: 50, kilocalories: 350, recordedTime: 4920)],
            bodyMass: [], refreshedAt: at("2026-12-22", "08:00")
        )
        var preferences = Preferences()
        preferences.expenditure = .manual(kilocalories: 2450)
        func text(_ id: String, _ preferences: Preferences) throws -> String? {
            try bench.exported(.week, [.health], preferences: preferences, health: health).content.tables.first { $0.id == id }?.table.text(.comma)
        }
        let workouts = "date,start,end,workout,length_min,workout_energy_kcal,distance_m\r\n2026-12-21,18:00,19:30,50,82,350,\r\n"
        #expect(try text("workouts", preferences) == workouts)
        #expect(try text("activity", preferences) == """
            date,active_energy_kcal,resting_energy_kcal,steps,exercise_minutes,whole_day,hours_without_data,burn_estimate_kcal
            2026-12-21,600,,,,yes,,2450
            2026-12-22,,,,,,,2450
            2026-12-23,,,,,,,2450

            """.replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(try text("activity", Preferences())?.split(separator: "\r\n").count == 2, "Without an estimate only days that Health knows")
        #expect(try bench.exported(.week, [], preferences: preferences, health: health).report.modeled.total == nil)
        #expect(try bench.exported(.week, [.health], preferences: preferences, health: health).report.modeled.total == 7350)
    }

    /// Only a scale says when somebody stood on it.
    @Test func aTypedWeightHasNoHour() throws {
        let bench = Workbench(now: at("2026-12-23", "09:00"))
        try bench.save(Sample.weight(82, "2026-12-21"), Sample.weight("81.5", "2026-12-22", source: .health))
        let table = try bench.exported(.week, [.weight]).content.tables.first { $0.id == "weight" }?.table.text(.comma)
        #expect(table == """
            date,time,weight_kg,weight_source
            2026-12-21,,82,manual
            2026-12-22,08:00,81.5,health

            """.replacingOccurrences(of: "\n", with: "\r\n"))
    }

    /// The profile has kept the goal from the first start, and the goal has changed since.
    @Test func theGoalWeightIsTheOneInForce() throws {
        let bench = Workbench(now: at("2026-12-21", "20:00"))
        try bench.save(Sample.goal(76, from: "2026-12-01", metric: .weight), Sample.goal(72, from: "2026-12-15", metric: .weight),
                       Sample.goal(70, from: "2026-12-27", metric: .weight))
        var preferences = Preferences()
        preferences.profile.goalWeightKilograms = 76
        preferences.profile.heightCentimeters = 171
        func goal(_ iso: String, _ parts: Set<ExportPart>) throws -> GoalTarget? {
            try bench.exported(.week, containing: iso, parts, preferences: preferences).content.goalWeight
        }
        #expect(try goal("2026-12-21", [.profile])?.value == 72, "The one for the 27th has not begun")
        #expect(try goal("2026-12-08", [.profile])?.value == 76 && goal("2026-12-21", []) == nil)
        let table = try bench.exported(.week, [.profile], preferences: preferences).content.tables.last
        #expect(table?.id == "profile" && table?.table.rows == [[.empty, .number(171), .empty, .number(72)]])
    }

    static let powder = ProductLabel(
        category: .supplement, name: "Протеїн з вітаміном D", form: .powder, unit: .scoop,
        panel: IngredientPanel(servingUnits: 1, lines: [
            IngredientLine(.energy, StatedAmount(120, .kcal)), IngredientLine(.protein, StatedAmount(20, .g)),
            IngredientLine(.vitaminD, StatedAmount(10, .ug)),
        ])
    )
    static let vitaminD = ProductLabel(
        category: .supplement, name: "Вітамін D", form: .softgel, unit: .softgel,
        panel: IngredientPanel(servingUnits: 1, lines: [IngredientLine(.vitaminD, StatedAmount(25, .ug))])
    )
}

extension Workbench {
    fileprivate func exported(
        _ scope: ReportScope, containing iso: String? = nil, _ parts: Set<ExportPart>, preferences: Preferences = Preferences(),
        health: HealthSnapshot? = nil
    ) throws -> (content: ExportContent, report: Report) {
        let reports = ReportEngine(calendar: calendar, clock: clock), day = iso.map(day) ?? calendar.localDate(of: clock.now)
        return (
            try ExportContent.load(
                reports.range(scope, containing: day), parts: parts, calendar: calendar, now: clock.now, preferences: preferences,
                health: health, from: engine
            ),
            try ExportContent.report(
                scope, containing: day, parts: parts, engine: reports, preferences: preferences, health: health, from: engine
            )
        )
    }

    /// One unit at 08:00 on each of these days, taken unless `answered` is false.
    @discardableResult
    fileprivate func takeDaily(
        _ label: ProductLabel, from first: String, through last: String, zoneID: String = "Europe/Kyiv", at time: String = "08:00",
        answered: Bool = true
    ) throws -> MedicationProduct {
        let later = clock.now, phone = ReportingCalendar(zoneID: zoneID), product = MedicationProduct(label: label)
        clock.now = TrackerDomainTests.at(first, "06:00", phone)
        let editor = MedicationEditor(reader: engine, clock: clock, deviceZone: phone.zone)
        try engine.apply(editor.save(product))
        let plan = SchedulePlan(
            recurrence: .daily, slots: [DoseSlot(time: LocalTime(text: "08:00")!, units: 1)], firstDay: day(first), lastDay: day(last),
            zone: .fixed(zoneID)
        )
        try engine.apply(editor.addSchedule(plan, productID: product.id).transaction)
        for occurrence in try engine.fetch(Occurrence.self).map(\.value) where occurrence.productID == product.id && answered {
            clock.now = TrackerDomainTests.at(occurrence.slot.date.iso, time, phone)
            try engine.apply(#require(try DoseRecorder(reader: engine, clock: clock, zoneID: zoneID).record(.taken(), for: occurrence.id)))
        }
        clock.now = later
        return product
    }
}
