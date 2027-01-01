import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// The sentences under a number, made by the app's own code from invented weeks. Whoever reads only the report has to be
/// able to trust them, so an amount and the target next to it always cover the same days.
@MainActor
@Suite struct ReportWordsTests {
    private let kyiv = ReportingCalendar(zoneID: "Europe/Kyiv")

    private func day(_ iso: String) -> LocalDate { LocalDate(iso: iso)! }
    private func at(_ iso: String, _ time: String) -> Date { kyiv.instant(on: day(iso), at: LocalTime(text: time)!) }
    /// Days from Monday 21 December on.
    private func days(_ count: Int = 7, from iso: String = "2026-12-21") -> [LocalDate] { (0..<count).map { day(iso).adding(days: $0) } }

    private func meal(_ kilocalories: Rational?, on day: LocalDate) -> MealEntry {
        let food = FoodSnapshot(
            name: "Їжа", basis: Measure(1, .serving),
            nutrients: NutrientVector(energy: kilocalories, protein: nil, fat: nil, carbohydrate: nil)
        )
        return MealEntry(
            slot: .lunch, state: .consumed, instant: at(day.iso, "13:00"), zoneID: kyiv.zoneID,
            components: [MealComponent(food: food, quantity: EnteredQuantity(1, .serving))]
        )
    }

    private func goal(
        _ metric: GoalMetric, _ style: GoalTarget.Style, _ value: Rational, _ period: ReportPeriod = .day, from iso: String = "2020-01-01"
    ) -> GoalRevision {
        GoalRevision(metric: metric, period: period, target: GoalTarget(style, value), effectiveFrom: day(iso), createdAt: at("2020-01-01", "10:00"))
    }

    /// A week that is eaten and marked complete, day by day, with 2400 kcal burned on each. The watch can be off for a while.
    private func diary(
        _ eaten: Rational, days count: Int = 7, complete: Int? = nil, hoursOff: Double = 0, _ goals: GoalRevision...
    ) -> ReportInput {
        let days = days(count)
        return ReportInput(
            meals: days.map { meal(eaten, on: $0) }, reviews: days.prefix(complete ?? count).map { DayReview(date: $0, intakeComplete: true) },
            activity: days.map { date in
                let interval = kyiv.interval(of: date)
                return ActivityDay(
                    date: date, totals: [
                        HealthDayTotal(
                            .restingEnergy, on: date, value: 2000, firstSample: interval.lowerBound, lastSample: interval.upperBound,
                            covered: (24 - hoursOff) * 3600
                        ),
                        HealthDayTotal(.activeEnergy, on: date, value: 400), HealthDayTotal(.steps, on: date, value: 6000),
                    ],
                    refreshedAt: interval.upperBound.addingTimeInterval(3600), calendar: kyiv
                )
            },
            goals: GoalBook(revisions: goals, overrides: [])
        )
    }

    private func line(
        _ metric: ReportMetric, _ input: ReportInput, _ scope: ReportScope = .week, on iso: String = "2026-12-21",
        now: Date? = nil, language: AppLanguage = .ukrainian
    ) throws -> (name: String, caption: String, number: String, unit: String, value: String, notes: [String], details: [String], progress: Double?) {
        Localizer.use(language)
        defer { Localizer.use(.ukrainian) }
        var preferences = Preferences()
        preferences.language = language
        let engine = ReportEngine(calendar: kyiv, clock: FixedTimeSource(now ?? at("2026-12-28", "09:00")))
        let report = engine.report(scope, containing: day(iso), from: input)
        let words = MetricLine(
            try #require(report[metric]), in: report, MetricFormat(metric: metric, display: Display(preferences: preferences))
        )
        func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{00A0}", with: " ") }
        return (
            plain(words.name), words.caption, plain(words.number), words.unit, plain(words.value), words.notes.map(plain), words.details.map(plain),
            words.progress
        )
    }

    private var wednesday: Date { at("2026-12-23", "20:00") }

    // MARK: Records

    /// Too much vitamin D on a day in September has to lead to the doses of that day, not to the last seven days.
    @Test func everyContributionOpensItsOriginal() throws {
        let product = UUID(), lunch = meal(500, on: day("2026-09-10"))
        var input = ReportInput(meals: [lunch], reviews: [])
        input.supplements = [day("2026-09-10"): [.vitaminD: NutrientTotal(known: 200, knownCount: 1, unknownCount: 0)]]
        input.adherence = [product: [day("2026-09-11"): AdherenceCounts(taken: 1)]]
        let engine = ReportEngine(calendar: kyiv, clock: FixedTimeSource(at("2026-12-21", "12:00")))
        let report = engine.report(.month, containing: day("2026-09-10"), from: input)
        #expect(report.contributors(to: .nutrient(.vitaminD)).map(\.route) == [.meal(lunch.id), .doseHistory(nil, on: day("2026-09-10"))])
        #expect(report.contributors(to: .adherence(nil)).map(\.route) == [.doseHistory(product, on: day("2026-09-11"))])
        #expect(report.contributors(to: .energyIntake).map(\.route) == [.meal(lunch.id)])
    }

    // MARK: Goals

    @Test func aGoalForSomeDaysIsComparedWithThoseDays() throws {
        let thursday = diary(2100, goal(.energyIntake, .atMost, 2400, from: "2026-12-24"))
        #expect(try line(.energyIntake, thursday).notes.prefix(2) == ["4 дні з ціллю: 8400 з 9600 ккал", "Разом 14 700 ккал"])
        #expect(try line(.energyIntake, thursday, language: .english).notes.prefix(2)
            == ["4 days with a goal: 8,400 of 9,600 kcal", "14,700 kcal in total"])
        let friday = diary(2100, days: 3, goal(.energyIntake, .atMost, 2400, from: "2026-12-25"))
        #expect(try line(.energyIntake, friday, now: wednesday).notes.prefix(2) == ["Ціль на 3 дні: 7200 ккал", "Поки що 6300 ккал"])
        let started = diary(2100, days: 5, goal(.energyIntake, .atMost, 2400, from: "2026-12-24"))
        let words = try line(.energyIntake, started, now: at("2026-12-25", "20:00"))
        #expect(words.notes.prefix(2) == ["2 дні з ціллю: 4200 з 4800 ккал", "Поки що 10 500 ккал"])
        #expect(words.details == ["Ціль на 4 дні: 9600 ккал"])
    }

    /// The whole amount stands against the target of the whole week, whatever daily ones there are.
    @Test func aTargetForTheWeekIsMeasuredWithTheWeek() throws {
        let both = diary(
            2100, days: 3, goal(.energyIntake, .atMost, 16_000, .week), goal(.energyIntake, .atMost, 2400, from: "2026-12-23")
        )
        let running = try line(.energyIntake, both, now: wednesday)
        #expect(running.notes.prefix(2) == ["Поки що 6300 ккал · лишилось 9700 ккал", "Ціль на весь тиждень: 16 000 ккал"])
        #expect(running.progress == 6300.0 / 16_000)
        let alone = try line(.energyIntake, diary(2100, goal(.energyIntake, .atMost, 16_000, .week)))
        #expect(alone.notes[0] == "Разом 14 700 з 16 000 ккал", "Nothing is left of a week that is over")
        #expect(alone.progress == 14_700.0 / 16_000)
        #expect(try line(.steps, diary(2100, goal(.steps, .atLeast, 45_000, .week))).progress == 42_000.0 / 45_000)
    }

    /// "Difference -4,000" between the two goals read as steps that were missing.
    @Test func theTwoGoalsOfAWeekAreComparedInWords() throws {
        func note(_ week: Rational) throws -> String? {
            let engine = ReportEngine(calendar: kyiv, clock: FixedTimeSource(at("2026-12-28", "09:00")))
            let goals = diary(2100, goal(.steps, .atLeast, 7000), goal(.steps, .atLeast, week, .week))
            let target = try #require(engine.report(.week, containing: day("2026-12-21"), from: goals)[.steps]?.target)
            let words = GoalText.rolledNote(target, MetricFormat(metric: .steps, display: Display(preferences: Preferences())))
            return words?.replacing("\u{00A0}", with: " ")
        }
        #expect(try note(45_000) == "на 4000 більше, ніж ціль на весь період")
        #expect(try note(50_000) == "на 1000 менше, ніж ціль на весь період")
        #expect(try note(49_000) == nil)
    }

    @Test func whatIsLeftIsSaidWhileTheDayRuns() throws {
        let today = diary(2100, days: 1, complete: 0, goal(.energyIntake, .atMost, 2400))
        let evening = at("2026-12-21", "20:00")
        #expect(try line(.energyIntake, today, .day, now: evening).notes[0] == "Ціль: не більше 2400 ккал · лишилось 300 ккал")
        #expect(try line(.energyIntake, today, .day, now: evening, language: .english).notes[0] == "Goal: at most 2,400 kcal · 300 kcal left")
        #expect(try line(.energyIntake, today, .day).notes[0] == "Ціль: не більше 2400 ккал", "Yesterday leaves nothing to eat")
        let past = diary(2500, days: 1, complete: 0, goal(.energyIntake, .atMost, 2400))
        #expect(try line(.energyIntake, past, .day, now: evening).notes[0] == "Ціль: не більше 2400 ккал")
        let nothing = diary(2100, days: 0, goal(.energyIntake, .atMost, 2400))
        #expect(try line(.energyIntake, nothing, .day, now: evening).notes[0] == "Ціль: не більше 2400 ккал")
        // Something eaten has no known calories, so less may be left.
        var unknown = today
        unknown.meals.append(meal(nil, on: day("2026-12-21")))
        #expect(try line(.energyIntake, unknown, .day, now: evening).notes[0] == "Ціль: не більше 2400 ккал · лишилось ≤ 300 ккал")
        // Seven daily targets have no common rest.
        let days = try line(.energyIntake, diary(2100, days: 3, goal(.energyIntake, .atMost, 2400)), now: wednesday)
        #expect(days.notes[0] == "Поки що 6300 з 7200 ккал" && days.details == ["Ціль на весь тиждень: 16 800 ккал"])
    }

    /// Five days have passed and two are fully logged. The bar compares the two, and the sentence about them comes first.
    @Test func theBarSaysWhichDaysItCompares() throws {
        let friday = at("2026-12-25", "20:00")
        let words = try line(.energyIntake, diary(2100, days: 5, complete: 2, goal(.energyIntake, .atMost, 2400)), now: friday)
        #expect(words.notes == ["2 повні дні з 5: 4200 з 4800 ккал", "Поки що 10 500 з 12 000 ккал"])
        #expect(words.progress == 4200.0 / 4800)
        #expect(try line(.energyIntake, diary(2100, goal(.energyIntake, .atMost, 2400))).notes[1] == "7 повних днів з 7")
        // Four days are complete, and the goal covers one of them.
        let late = diary(2100, days: 5, complete: 4, goal(.energyIntake, .atMost, 2400, from: "2026-12-24"))
        let some = try line(.energyIntake, late, now: friday)
        #expect(some.notes == ["1 повний день із ціллю: 2100 з 2400 ккал", "Поки що 10 500 ккал", "4 повні дні з 5"])
        #expect(some.details == ["2 дні з ціллю: 4200 з 4800 ккал", "Ціль на 4 дні: 9600 ккал"], "Too much for a row")
        #expect(some.progress == 2100.0 / 2400)
    }

    /// On Wednesday only Monday to Wednesday of the week before count, so "the previous week" would be wrong.
    @Test func aRunningPeriodNamesTheDaysItIsComparedWith() throws {
        var input = diary(2100, days: 3)
        let before = days(7, from: "2026-12-14")
        input.meals += before.map { meal(2000, on: $0) }
        input.reviews += before.map { DayReview(date: $0, intakeComplete: true) }
        #expect(try line(.energyIntake, input, now: wednesday).notes.last == "3 повні дні з 3 · +100 ккал проти 14–16 грудня")
        #expect(try line(.energyIntake, input, now: wednesday, language: .english).notes.last == "3 full days of 3 · +100 kcal vs 14–16 December")
        #expect(try line(.energyIntake, input).notes.last == "3 повні дні з 7 · +100 ккал проти попереднього тижня", "A week that is over")
        let product = UUID()
        input.adherence = [product: [day("2026-12-15"): AdherenceCounts(taken: 1), day("2026-12-19"): AdherenceCounts(unlogged: 1)]]
        #expect(try line(.adherence(product), input, now: wednesday).notes.last == "14–16 грудня: 1 із 1")
    }

    /// English puts a comma between the thousands, and the unit began at it: "7,014 ,014 steps".
    @Test func theUnitRepeatsNothingOfTheNumber() throws {
        var input = diary(2100)
        for index in input.activity.indices {
            input.activity[index] = ActivityDay(
                date: input.activity[index].date, totals: [HealthDayTotal(.steps, on: input.activity[index].date, value: 7014)],
                refreshedAt: at("2026-12-28", "08:00"), calendar: kyiv
            )
        }
        let english = try line(.steps, input, language: .english), ukrainian = try line(.steps, input)
        #expect(english.number == "7,014" && english.unit == "steps")
        #expect(ukrainian.number == "7014" && ukrainian.unit == "кроків")
    }

    // MARK: Burn and balance

    @Test func theBurnIsAnEstimateAndItsReferenceIsNoGoal() throws {
        let words = try line(.totalBurn, diary(2490, goal(.totalBurnReference, .about, 2600)))
        #expect(words.value == "2400 ккал на день")
        #expect(words.notes == ["Оцінка Apple Health", "Разом 16 800 ккал", "Орієнтир витрат: близько 2600 ккал на день", "7 повних днів з 7"])
        #expect(words.progress == nil, "Nobody is meant to fill it up")
        let day = try line(.totalBurn, diary(2490, goal(.totalBurnReference, .about, 2600)), .day, language: .english)
        #expect(day.notes == ["Apple Health estimate", "Burn reference: about 2,600 kcal per day"])
    }

    @Test func theBalanceHasItsSignAndItsWord() throws {
        let surplus = try line(.balance, diary(2490)), deficit = try line(.balance, diary(1800), language: .english)
        #expect(surplus.value == "+90 ккал на день" && surplus.notes[0] == "Надлишок: з’їдено більше, ніж витрачено")
        #expect(surplus.notes[1] == "Разом +630 ккал")
        #expect(deficit.value == "\u{2212}600 kcal per day" && deficit.notes[0] == "Deficit: more burned than eaten")
        #expect(try line(.balance, diary(2400)).notes[0] == "З’їдено стільки ж, скільки витрачено")
    }

    /// Charging the watch for an hour and a half a day still makes whole days. The real burn is higher every day.
    @Test func missingHoursShowInEveryPeriod() throws {
        let charged = diary(1800, hoursOff: 1.5)
        let burn = try line(.totalBurn, charged), balance = try line(.balance, charged)
        #expect(burn.value == "≥ 2400 ккал на день" && burn.caption == "У середньому за день із записами")
        #expect(burn.notes == ["Оцінка Apple Health", "Разом ≥ 16 800 ккал", "Дані за 7 днів з 7", "Без даних близько 10,5 год"])
        #expect(balance.value == "≤ \u{2212}600 ккал на день")
        #expect(balance.notes[0] == "Дефіцит: витрачено більше, ніж з’їдено" && balance.notes[1] == "Разом ≤ \u{2212}4200 ккал")
        #expect(balance.notes.last == "Без даних близько 10,5 год")
        #expect(try line(.balance, diary(2500, hoursOff: 1.5), language: .english).notes[0] == "More eaten than the recorded burn")
        #expect(try line(.balance, diary(2400, hoursOff: 1.5)).notes[0] == "Дефіцит: витрачено більше, ніж з’їдено")
        #expect(try line(.totalBurn, charged, .day).value == "≥ 2400 ккал")
        #expect(try line(.balance, charged, .day).value == "≤ \u{2212}600 ккал")
        #expect(try line(.activeEnergy, charged).value == "400 ккал на день", "Resting energy alone shows the gap")
    }

    /// In the evening the report about the day says what Today says: how far the numbers reach.
    @Test func aRunningDayHasItsBurnAndBalanceSoFar() throws {
        let date = day("2026-12-21"), evening = at("2026-12-21", "19:05")
        var input = diary(900, days: 1, complete: 0)
        input.activity = [ActivityDay(
            date: date, totals: [
                HealthDayTotal(
                    .restingEnergy, on: date, value: 1400, firstSample: at("2026-12-21", "00:00"), lastSample: at("2026-12-21", "19:00"),
                    covered: 19 * 3600
                ),
                HealthDayTotal(.activeEnergy, on: date, value: 300),
            ], refreshedAt: evening, calendar: kyiv
        )]
        let burn = try line(.totalBurn, input, .day, now: evening), balance = try line(.balance, input, .day, now: evening)
        #expect(burn.name == "Витрачено до 19:00" && burn.value == "1700 ккал")
        #expect(balance.name == "Баланс до 19:00" && balance.value == "\u{2212}800 ккал")
        #expect(balance.notes == ["Дефіцит: витрачено більше, ніж з’їдено"])
        #expect(try line(.totalBurn, input, now: evening).value == "—", "One running day makes no week")
        // Without anything from Health there is a reason instead of a number.
        input.activity = []
        let unknown = try line(.totalBurn, input, .day, now: evening)
        #expect(unknown.value == "Невідомо" && unknown.notes == ["Немає даних, які можна прочитати"])
        #expect(try line(.balance, input, .day, now: evening).value == "Невідомо")
    }

    /// Six hours without the watch: the day counts in no mean, and what was recorded is still shown.
    @Test func aPatchyDayShowsWhatWasRecorded() throws {
        let patchy = diary(1800, hoursOff: 6)
        let burn = try line(.totalBurn, patchy, .day), balance = try line(.balance, patchy, .day)
        #expect(burn.name == "Записана частина витрат" && burn.value == "≥ 2400 ккал")
        #expect(burn.notes == ["Оцінка Apple Health", "Без даних близько 6 год"])
        #expect(balance.value == "Невідомо" && balance.number == "—" && balance.notes == ["Витрати записано з перервами"])
        #expect(try line(.totalBurn, patchy).value == "—")
    }

    /// reports-4: the activity screen named only the lower end of "8 000 to 12 000".
    @Test func aTargetWithTwoEndsNamesBoth() {
        let steps = MetricFormat(metric: .steps, display: Display(preferences: Preferences()))
        func text(_ target: GoalTarget) -> String { steps.target(target).replacing("\u{00A0}", with: "") }
        #expect(text(GoalTarget(.range, 8000, upper: 12_000)) == "8000–12000" && text(GoalTarget(.atLeast, 8000)) == "8000")
    }

    // MARK: Supplements and weight

    @Test func calorieFreeDaysDoNotPullTheMeanDown() throws {
        var input = ReportInput(meals: days(3).map { meal(2000, on: $0) })
        input.supplements = Dictionary(uniqueKeysWithValues: days().map {
            ($0, [.energy: NutrientTotal(known: 120, knownCount: 1, unknownCount: 0)])
        })
        let words = try line(.energyIntake, input)
        #expect(words.value == "≥ 2120 ккал на день" && words.notes == ["Разом 6840 ккал", "Дані за 3 дні з 7"])
    }

    @Test func theWeighInsOfThePeriodAreCounted() throws {
        func weighed(_ count: Int) -> ReportInput {
            ReportInput(weights: days(count, from: "2026-12-01").map { WeightEntry(kilograms: 80, instant: at($0.iso, "08:00"), zoneID: kyiv.zoneID) })
        }
        #expect(try line(.weight, weighed(28), .month, on: "2026-12-28").notes[0] == "28 днів зі зважуванням · середнє за останні 7 днів")
        #expect(try line(.weight, weighed(25), .month, on: "2026-12-28").notes[0] == "25 днів зі зважуванням · середнє за 4 з останніх 7 днів")
        #expect(try line(.weight, weighed(28)).notes[0] == "7 днів зі зважуванням", "The week is the window")
        let early = try line(.weight, weighed(10), .month, on: "2026-12-28")
        #expect(early.value == "—")
        #expect(early.notes == ["Для середнього потрібні зважування щонайменше 4 днів із 7.", "10 днів зі зважуванням"])
    }
}
