import Foundation
import Testing
@testable import TrackerDomain

/// Imported totals for one day. Resting energy spans the whole day and the day was read the next morning,
/// unless a test says otherwise.
func importedDay(
    _ iso: String, resting: Rational? = nil, active: Rational? = nil, steps: Rational? = nil,
    exercise: Rational? = nil, from: String = "00:05", to: String = "23:50", hoursOff: Double = 0, readAt: Date? = nil,
    in calendar: ReportingCalendar = kyiv
) -> ActivityDay {
    let date = day(iso)
    let first = at(iso, from, calendar), last = at(iso, to, calendar)
    let values: [(HealthMetric, Rational?)] = [
        (.restingEnergy, resting), (.activeEnergy, active), (.steps, steps), (.exerciseMinutes, exercise),
    ]
    return ActivityDay(
        date: date,
        totals: values.compactMap { metric, value in
            value.map {
                HealthDayTotal(
                    metric, on: date, value: $0, firstSample: first, lastSample: last,
                    covered: last.timeIntervalSince(first) - hoursOff * 3600
                )
            }
        },
        refreshedAt: readAt ?? calendar.interval(of: date).upperBound.addingTimeInterval(8 * 3600), calendar: calendar
    )
}

/// Synthetic diary for the report engine. The clock stands well after the days unless a test moves it.
struct ReportDiary {
    var calendar = kyiv
    var now: Date
    var input = ReportInput()

    init(now: Date) { self.now = now }

    static func food(_ energy: Rational?, _ protein: Rational? = nil) -> FoodSnapshot {
        Sample.food("Їжа", [energy, protein, nil, nil], basis: Measure(1, .serving))
    }

    /// One serving of a food, eaten at an exact moment.
    static func meal(_ food: FoodSnapshot, at instant: Date, state: MealState = .consumed) -> MealEntry {
        Sample.meal([MealComponent(food: food, quantity: EnteredQuantity(1, .serving))], at: instant, state: state)
    }

    @discardableResult
    mutating func eat(
        _ energy: Rational?, protein: Rational? = nil, on iso: String, at time: String = "13:00",
        state: MealState = .consumed
    ) -> MealEntry {
        let meal = Self.meal(Self.food(energy, protein), at: at(iso, time, calendar), state: state)
        input.meals.append(meal)
        return meal
    }

    mutating func markComplete(_ dates: String...) {
        input.reviews += dates.map { DayReview(date: day($0), intakeComplete: true) }
    }

    mutating func weigh(_ kilograms: Rational, on iso: String, at time: String = "08:00") {
        input.weights.append(WeightEntry(kilograms: kilograms, instant: at(iso, time, calendar), zoneID: calendar.zoneID))
    }

    /// Daily goal that has been in force for a long time, or from a given day.
    static func goal(
        _ metric: GoalMetric, _ style: GoalTarget.Style, _ value: Rational, upper: Rational? = nil,
        period: ReportPeriod = .day, from iso: String = "2020-01-01"
    ) -> GoalRevision {
        GoalRevision(metric: metric, period: period, target: GoalTarget(style, value, upper: upper),
                     effectiveFrom: day(iso), createdAt: at("2020-01-01", "10:00"))
    }

    var engine: ReportEngine { ReportEngine(calendar: calendar, clock: FixedTimeSource(now)) }

    func report(_ scope: ReportScope, _ iso: String) -> Report {
        engine.report(scope, containing: day(iso), from: input)
    }
}

/// Repeatable random numbers, so a failing case can be run again.
struct ReportRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

extension ReportDiary {
    /// About four months of messy data up to a few days after `center`: gaps, unresolved food, plans, partial
    /// Health days, workouts across midnight and doses.
    static func random(
        around center: LocalDate, calendar: ReportingCalendar = kyiv, using random: inout ReportRandom
    ) -> ReportDiary {
        func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }
        let last = center.adding(days: Int.random(in: -3...3, using: &random))
        var diary = ReportDiary(now: calendar.interval(of: last).lowerBound.addingTimeInterval(15 * 3600))
        diary.calendar = calendar
        let product = StableID.make("report-random", center.iso)
        for offset in -110...4 {
            let date = last.adding(days: offset)
            let interval = calendar.interval(of: date)
            let length = interval.upperBound.timeIntervalSince(interval.lowerBound)
            func instant() -> Date { interval.lowerBound.addingTimeInterval(Double(Int.random(in: 0..<Int(length), using: &random))) }
            if chance(80) {
                for _ in 0..<Int.random(in: 1...4, using: &random) {
                    let food = Sample.food("Їжа", [
                        chance(95) ? Rational(Int.random(in: 1...900, using: &random)) : nil,
                        chance(70) ? Rational(Int.random(in: 0...400, using: &random), 10) : nil, nil, nil,
                    ])
                    let share = Rational(Int.random(in: 1...6, using: &random), Int.random(in: 6...11, using: &random))
                    diary.input.meals.append(Sample.meal(
                        [MealComponent(food: food, quantity: EnteredQuantity(300, .gram, fraction: share))],
                        at: instant(), state: offset > 0 || chance(10) ? .planned : .consumed
                    ))
                }
            }
            if offset <= 0, chance(60) { diary.input.reviews.append(DayReview(date: date, intakeComplete: chance(90))) }
            if offset <= 0, chance(85) {
                diary.input.activity.append(ActivityDay(
                    date: date,
                    totals: [
                        HealthDayTotal(.restingEnergy, on: date, value: Rational(Int.random(in: 1500...2100, using: &random)),
                                       firstSample: interval.lowerBound.addingTimeInterval(chance(85) ? 60 : 20_000),
                                       lastSample: interval.upperBound),
                        HealthDayTotal(.activeEnergy, on: date, value: Rational(Int.random(in: 0...9000, using: &random), 10)),
                        HealthDayTotal(.steps, on: date, value: Rational(Int.random(in: 0...15_000, using: &random))),
                    ],
                    refreshedAt: min(diary.now, interval.upperBound.addingTimeInterval(3600)), calendar: calendar
                ))
            }
            if offset <= 0, chance(30) {
                let start = instant()
                diary.input.workouts.append(HealthWorkout(
                    start: start, end: start.addingTimeInterval(Double(Int.random(in: 60...20_000, using: &random))), activityCode: 50
                ))
            }
            if chance(70) {
                diary.input.weights.append(WeightEntry(
                    kilograms: Rational(Int.random(in: 790...820, using: &random), 10), instant: instant(), zoneID: calendar.zoneID
                ))
            }
            if offset <= 0 {
                diary.input.adherence[product, default: [:]][date] = AdherenceCounts(
                    taken: Int.random(in: 0...2, using: &random), skipped: Int.random(in: 0...1, using: &random),
                    unlogged: Int.random(in: 0...1, using: &random)
                )
                diary.input.supplements[date] = [.vitaminD: NutrientTotal(
                    known: Rational(Int.random(in: 0...50, using: &random)), knownCount: 1, unknownCount: chance(20) ? 1 : 0
                )]
            }
        }
        diary.input.goals = GoalBook(revisions: [
            goal(.energyIntake, .atMost, 2200), goal(.energyIntake, .atMost, 2050, from: center.adding(days: -9).iso),
            goal(.steps, .atLeast, 8000, from: center.adding(days: -40).iso),
            goal(.trainingSessions, .atLeast, 2, period: .week), goal(.weight, .atMost, 78),
        ], overrides: [
            GoalOverride(metric: .energyIntake, period: .day, start: center, target: GoalTarget(.atMost, 3100)),
        ])
        return diary
    }
}
