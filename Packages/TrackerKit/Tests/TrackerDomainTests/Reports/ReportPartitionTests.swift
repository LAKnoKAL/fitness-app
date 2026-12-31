import Foundation
import Testing
@testable import TrackerDomain

/// A period is the sum of its days, however it is cut, and every record belongs to exactly one day.
@Suite struct ReportPartitionTests {
    private static let additive: [ReportMetric] = [
        .energyIntake, .nutrient(.protein), .nutrient(.vitaminD), .activeEnergy, .restingEnergy, .totalBurn, .balance,
        .steps, .trainingSessions, .trainingMinutes,
    ]

    private func sum(_ values: [Rational?]) -> Rational? {
        let known = values.compactMap { $0 }
        return known.isEmpty ? nil : known.reduce(0, +)
    }

    @Test(arguments: ["2026-12-20", "2026-03-31", "2026-10-26", "2024-02-29"]) func aMonthEqualsTheSumOfItsDays(_ iso: String) {
        var random = ReportRandom(seed: 11)
        let diary = ReportDiary.random(around: day(iso), using: &random)
        for scope in [ReportScope.week, .month, .last7Days] {
            let whole = diary.report(scope, iso)
            let days = whole.elapsed.days.map { diary.report(.day, $0.iso) }
            for metric in Self.additive {
                let parts = days.compactMap { $0[metric]?.figure }
                // A vitamin nobody recorded in the period has no line at all.
                guard let figure = whole[metric]?.figure else {
                    #expect(parts.isEmpty && metric == .nutrient(.vitaminD))
                    continue
                }
                #expect(parts.count == whole.elapsed.count)
                #expect(figure.actual == sum(parts.map(\.actual)), "\(scope) \(metric)")
                #expect(figure.observedDays == parts.map(\.observedDays).reduce(0, +), "\(scope) \(metric)")
                #expect(figure.completeDays == parts.map(\.completeDays).reduce(0, +), "\(scope) \(metric)")
                #expect(whole[metric]?.series.compactMap(\.value) == parts.compactMap(\.actual), "\(scope) \(metric)")
            }
            #expect(whole[.adherence(nil)]?.figure.doses
                == days.compactMap { $0[.adherence(nil)]?.figure.doses }.reduce(AdherenceCounts(), +))
            #expect(whole.energy.days == days.flatMap(\.energy.days))
        }
    }

    @Test func aWeekCanBeSplitAnywhere() {
        var random = ReportRandom(seed: 23)
        for iso in ["2026-12-20", "2026-03-31", "2026-10-26"] {
            let diary = ReportDiary.random(around: day(iso), using: &random)
            let whole = DayRange(start: day(iso).adding(days: -40), end: day(iso).adding(days: 1))
            let facts = ReportFacts(
                range: whole, today: kyiv.localDate(of: diary.now), input: diary.input, calendar: kyiv, now: diary.now
            )
            for _ in 0..<40 {
                let start = whole.start.adding(days: Int.random(in: 0...30, using: &random))
                let range = DayRange(start: start, end: start.adding(days: Int.random(in: 1...10, using: &random)))
                let cut = start.adding(days: Int.random(in: 0...range.count, using: &random))
                let left = DayRange(start: start, end: cut), right = DayRange(start: cut, end: range.end)
                for metric in Self.additive {
                    let all = facts.figure(metric, over: range)
                    let parts = [facts.figure(metric, over: left), facts.figure(metric, over: right)]
                    #expect(all.actual == sum(parts.map(\.actual)), "\(metric) \(range) at \(cut)")
                    #expect(all.completeDays == parts.map(\.completeDays).reduce(0, +))
                    #expect(all.observedDays == parts.map(\.observedDays).reduce(0, +))
                }
            }
        }
    }

    /// Totals are checked against plain integers and Foundation's calendar, not against the engine itself.
    @Test func totalsMatchAnIndependentCount() {
        var random = ReportRandom(seed: 5)
        for zone in ["Europe/Kyiv", "Europe/Berlin", "America/St_Johns"] {
            let calendar = ReportingCalendar(zoneID: zone)
            var foundation = Calendar(identifier: .gregorian)
            foundation.timeZone = calendar.zone
            var diary = ReportDiary(now: at("2026-11-15", "12:00", calendar))
            diary.calendar = calendar
            var log: [(instant: Date, kcal: Int)] = []
            let first = at("2026-10-01", "00:00", calendar), last = at("2026-11-15", "00:00", calendar)
            for _ in 0..<400 {
                let instant = first.addingTimeInterval(Double(Int.random(in: 0..<Int(last.timeIntervalSince(first)), using: &random)))
                let kcal = Int.random(in: 1...900, using: &random)
                log.append((instant, kcal))
                diary.input.meals.append(ReportDiary.meal(ReportDiary.food(Rational(kcal)), at: instant))
            }
            let october = log.filter { foundation.component(.month, from: $0.instant) == 10 }.map(\.kcal).reduce(0, +)
            #expect(diary.report(.month, "2026-10-10")[.energyIntake]?.figure.actual == Rational(october))
            let november = diary.report(.month, "2026-11-15")
            #expect(november[.energyIntake]?.figure.actual == Rational(log.map(\.kcal).reduce(0, +) - october))
            for point in november[.energyIntake]?.series.prefix(14) ?? [] {
                let expected = log.filter {
                    let parts = foundation.dateComponents([.month, .day], from: $0.instant)
                    return parts.month == point.date.month && parts.day == point.date.day
                }.map(\.kcal).reduce(0, +)
                #expect(point.value == (expected == 0 ? nil : Rational(expected)), "\(zone) \(point.date)")
            }
        }
    }

    /// S11: midnight, a skipped hour, a repeated hour and a trip between Kyiv and London.
    @Test func everyMealBelongsToExactlyOneDay() {
        let berlin = ReportingCalendar(zoneID: "Europe/Berlin")
        let gap = at("2026-03-29", "01:59", berlin)
        let firstTwoThirty = at("2026-10-25", "02:30", berlin)
        let instants = [
            at("2026-03-29", "00:00", berlin), gap, gap.addingTimeInterval(60), at("2026-03-29", "23:59", berlin),
            at("2026-10-25", "00:00", berlin), firstTwoThirty, firstTwoThirty.addingTimeInterval(3600),
            at("2026-10-26", "00:00", berlin).addingTimeInterval(-1), at("2026-10-26", "00:00", berlin),
            // Dinner in London at 22:30 is already the next day in Kyiv.
            at("2026-12-20", "22:30", ReportingCalendar(zoneID: "Europe/London")),
        ]
        for zone in ["Europe/Berlin", "Europe/Kyiv", "Europe/London"] {
            let calendar = ReportingCalendar(zoneID: zone)
            var diary = ReportDiary(now: at("2027-01-31", "12:00"))
            diary.calendar = calendar
            diary.input.meals = instants.map { ReportDiary.meal(ReportDiary.food(100), at: $0) }
            var seen: [UUID] = []
            var total: Rational = 0
            for iso in ["2026-03-29", "2026-10-25", "2026-12-20"] {
                for offset in -1...1 {
                    let report = diary.report(.day, day(iso).adding(days: offset).iso)
                    seen += report.days[0].intake.consumed.map(\.id)
                    total += report[.energyIntake]?.figure.actual ?? 0
                }
            }
            #expect(seen.count == instants.count && Set(seen).count == instants.count, "\(zone)")
            #expect(total == Rational(instants.count * 100), "\(zone)")
            let months = ["2026-03-01", "2026-10-01", "2026-12-01"].compactMap {
                diary.report(.month, $0)[.energyIntake]?.figure.actual
            }
            #expect(months.reduce(0, +) == total, "\(zone)")
        }
        var diary = ReportDiary(now: at("2026-12-31", "12:00"))
        diary.input.meals = [ReportDiary.meal(ReportDiary.food(100), at: instants[9])]
        #expect(diary.report(.day, "2026-12-21")[.energyIntake]?.figure.actual == 100)
        diary.calendar = ReportingCalendar(zoneID: "Europe/London")
        #expect(diary.report(.day, "2026-12-20")[.energyIntake]?.figure.actual == 100)
    }

    @Test func contributorsAddUpToTheFigure() {
        var random = ReportRandom(seed: 31)
        for iso in ["2026-12-20", "2026-10-26"] {
            let diary = ReportDiary.random(around: day(iso), using: &random)
            for scope in ReportScope.allCases {
                let report = diary.report(scope, iso)
                for metric in Self.additive {
                    let parts = report.contributors(to: metric)
                    #expect(sum(parts.map(\.value)) ?? 0 == report[metric]?.figure.actual ?? 0, "\(scope) \(metric)")
                    #expect(Set(parts.map(\.id)).count == parts.count)
                    #expect(parts.map(\.date) == parts.map(\.date).sorted())
                }
                let window = report.weight.end
                let weights = report.contributors(to: .weight).filter { window.range.contains($0.date) }.compactMap(\.value)
                #expect(weights.count == window.observedDays)
                if let mean = window.mean { #expect(weights.reduce(0, +) / Rational(weights.count) == mean) }
            }
        }
    }

    /// The order in which records arrive must not matter.
    @Test func reportsAreDeterministic() {
        var random = ReportRandom(seed: 3)
        let diary = ReportDiary.random(around: day("2026-12-20"), using: &random)
        var shuffled = diary
        shuffled.input.meals.shuffle(using: &random)
        shuffled.input.reviews.shuffle(using: &random)
        shuffled.input.activity.shuffle(using: &random)
        shuffled.input.workouts.shuffle(using: &random)
        shuffled.input.weights.shuffle(using: &random)
        for scope in ReportScope.allCases { #expect(shuffled.report(scope, "2026-12-20") == diary.report(scope, "2026-12-20")) }
    }
}
