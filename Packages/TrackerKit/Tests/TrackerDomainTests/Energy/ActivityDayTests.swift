import Foundation
import Testing
@testable import TrackerDomain

@Suite struct ActivityDayTests {
    private let date = "2026-12-20"
    private var nextMorning: Date { at("2026-12-21", "08:00") }

    private func make(
        _ totals: [HealthDayTotal], readAt: Date? = nil, readableFrom: [HealthMetric: Date] = [:],
        rule: CoverageRule = CoverageRule()
    ) -> ActivityDay {
        ActivityDay(date: day(date), totals: totals, refreshedAt: readAt ?? nextMorning, calendar: kyiv,
                    readableFrom: readableFrom, rule: rule)
    }

    private func resting(
        _ value: Rational = 2000, from: String = "00:05", to: String = "23:55", covered: TimeInterval? = nil
    ) -> HealthDayTotal {
        HealthDayTotal(.restingEnergy, on: day(date), value: value, firstSample: at(date, from),
                       lastSample: at(date, to), covered: covered)
    }

    private func active(_ value: Rational) -> HealthDayTotal {
        HealthDayTotal(.activeEnergy, on: day(date), value: value, firstSample: at(date, "09:00"), lastSample: at(date, "19:00"))
    }

    @Test func aCoveredPastDayIsUsable() {
        let result = make([resting(), active(600)])
        #expect(result.limits.isEmpty)
        #expect(result[.restingEnergy].coverage == .usable)
        #expect(result[.activeEnergy].coverage == .usable, "Active energy stops at 19:00, resting energy vouches for the day")
        #expect(result[.activeEnergy].value == 600)
        #expect(result[.activeEnergy].firstSample == at(date, "09:00"))
    }

    @Test func oneSampleDoesNotProveAFullDay() {
        for (from, to) in [("00:10", "00:25"), ("13:00", "13:00"), ("23:40", "23:55")] {
            let result = make([resting(80, from: from, to: to), active(600)])
            #expect(result.limits == [.restingGaps], "\(from)-\(to)")
            #expect(result[.restingEnergy].coverage == .partial)
            #expect(result[.restingEnergy].value == 80)
        }
    }

    @Test func todayIsAlwaysPartial() {
        let evening = at(date, "23:59")
        let result = make([resting(), active(600)], readAt: evening)
        #expect(result.limits == [.readBeforeDayEnded])
        #expect(result[.restingEnergy].coverage == .partial && result[.activeEnergy].coverage == .partial)
        // The first moment of the next day is enough.
        #expect(make([resting()], readAt: at("2026-12-21", "00:00"))[.restingEnergy].coverage == .usable)
    }

    @Test func aRunningDayIsJudgedByTheHoursThatPassed() {
        #expect(make([resting(700, to: "09:30")], readAt: at(date, "10:00")).limits == [.readBeforeDayEnded])
        // The watch went on at eight: the night is missing even though the day is still young.
        #expect(make([resting(150, from: "08:00", to: "09:30")], readAt: at(date, "10:00")).limits
            == [.readBeforeDayEnded, .restingGaps])
    }

    /// Samples arrive late. The burn of a running day reaches as far as they do, not as far as the last read.
    @Test func aRunningDayReachesAsFarAsItsData() {
        let evening = make([resting(1470, from: "00:00", to: "17:40", covered: 17.5 * 3600)], readAt: at(date, "19:35"))
        #expect(evening.limits == [.readBeforeDayEnded], "Nothing is missing before 17:40")
        #expect(evening.recordedUntil == at(date, "17:40"))
        #expect(evening.unrecorded == 600)
        // Health can hold a sample that ends after the read.
        #expect(make([resting(1470, from: "00:00", to: "20:00")], readAt: at(date, "19:35")).recordedUntil == at(date, "19:35"))
        #expect(make([resting()]).recordedUntil == at("2026-12-21", "00:00"))
    }

    /// An iPhone without a watch records movement and nothing at rest.
    @Test func movementOfAFinishedDayCountsWithoutRestingEnergy() {
        let movement = [active(500)] + [(HealthMetric.steps, 8100), (.exerciseMinutes, 40)].map { metric, value in
            HealthDayTotal(metric, on: day(date), value: value)
        }
        let result = make(movement)
        #expect(result.limits == [.restingMissing], "The burn stays unknown")
        #expect(result[.restingEnergy] == .unavailable)
        for (metric, value) in [(HealthMetric.activeEnergy, 500), (.steps, 8100), (.exerciseMinutes, 40)] {
            #expect(result[metric].value == Rational(value))
            #expect(result[metric].coverage == .usable, "\(metric)")
            #expect(make(movement, readAt: at(date, "23:59"))[metric].coverage == .partial, "\(metric) of a day that still runs")
            #expect(make(movement, readableFrom: [metric: at(date, "10:00")])[metric].coverage == .partial, "\(metric) from ten on")
        }
    }

    /// Resting energy until nine shows that the watch stayed at home after that. The phone went on counting steps.
    @Test func hoursWithoutTheWatchLimitWhatTheWatchRecords() {
        let result = make([resting(750, from: "00:00", to: "09:00"), active(90)] + [(HealthMetric.steps, 4000), (.exerciseMinutes, 5)].map {
            HealthDayTotal($0, on: day(date), value: $1)
        })
        #expect(result.limits == [.restingGaps])
        for metric in [HealthMetric.restingEnergy, .activeEnergy, .exerciseMinutes] {
            #expect(result[metric].coverage == .partial, "\(metric)")
        }
        #expect(result[.steps].coverage == .usable)
        #expect(EnergyMath.burn(resting: result[.restingEnergy], active: result[.activeEnergy]) == nil)
    }

    @Test func missingIsNotZeroAndZeroIsNotMissing() {
        let result = make([resting(1900), active(0)])
        #expect(result[.activeEnergy].value == 0)
        #expect(result[.activeEnergy].coverage == .usable)
        #expect(result[.steps].value == nil)
        #expect(result[.steps].coverage == .unavailable)
        #expect(result.hasData)
        #expect(!make([]).hasData)
    }

    @Test func gapsAtTheEdgesUseTheRule() {
        #expect(make([resting(from: "01:00", to: "23:00")]).limits.isEmpty, "Exactly the allowed gap")
        #expect(make([resting(from: "01:00", to: "22:59")]).limits == [.restingGaps])
        #expect(make([resting(from: "01:01", to: "23:00")]).limits == [.restingGaps])
        #expect(make([resting(from: "01:00", to: "22:59")], rule: CoverageRule(allowedGap: 3 * 3600)).limits.isEmpty)
        // Sample times nobody reported, or that contradict each other, prove nothing.
        #expect(make([HealthDayTotal(.restingEnergy, on: day(date), value: 2000)]).limits == [.restingGaps])
        #expect(make([resting(from: "23:55", to: "00:05")]).limits == [.restingGaps])
    }

    /// Two samples at both ends of the day look complete until the covered time is known.
    @Test func coveredTimeRevealsAHiddenGap() {
        #expect(make([resting(700, covered: nil)]).limits.isEmpty)
        #expect(make([resting(700, covered: 9 * 3600)]).limits == [.restingGaps])
        #expect(make([resting(covered: 22 * 3600)]).limits.isEmpty)
        #expect(make([resting(covered: 22 * 3600 - 1)]).limits == [.restingGaps])
    }

    @Test func timeWithoutRestingEnergyIsKept() {
        #expect(make([resting(covered: 22.5 * 3600)]).unrecorded == 5400)
        #expect(make([resting(from: "00:30", to: "23:00")]).unrecorded == 5400, "Known from the first and the last sample alone")
        #expect(make([resting(covered: 30 * 3600)]).unrecorded == 600, "Overlapping samples never hide the edges")
        #expect(make([active(500)]).unrecorded == 86_400, "Without resting energy all of the day")
        #expect(make([resting(from: "23:55", to: "00:05")]).unrecorded == 86_400)
    }

    @Test func repeatedTotalsAreNeverAddedUp() {
        let result = make([resting(1000), resting(2000), active(600), active(600)])
        #expect(result[.restingEnergy].value == 2000)
        #expect(result[.activeEnergy].value == 600)
        let otherDay = HealthDayTotal(.activeEnergy, on: day("2026-12-19"), value: 900)
        #expect(make([resting(), otherDay])[.activeEnergy].value == nil)
        #expect(make([resting(), active(-5)])[.activeEnergy].value == nil, "A negative total is a broken reading")
    }

    @Test func limitedHistoryLeavesTheFirstDayPartial() {
        let from: [HealthMetric: Date] = [.activeEnergy: at(date, "10:00")]
        let first = make([resting(), active(300)], readableFrom: from)
        #expect(first.historyLimited == [.activeEnergy])
        #expect(first[.activeEnergy].coverage == .partial)
        #expect(first[.restingEnergy].coverage == .usable, "Only the metric with the limited history is affected")
        let whole = make([resting(), active(300)], readableFrom: [.activeEnergy: at(date, "00:00"), .bodyMass: at(date, "10:00")])
        #expect(whole[.activeEnergy].coverage == .usable)
    }

    /// 23 and 25 hour days are measured by their real length.
    @Test func clockChangeDays() {
        let berlin = ReportingCalendar(zoneID: "Europe/Berlin")
        for (iso, hours) in [("2026-03-29", 23.0), ("2026-10-25", 25.0)] {
            let interval = berlin.interval(of: day(iso))
            func read(_ covered: Double) -> ActivityDay {
                ActivityDay(date: day(iso), totals: [HealthDayTotal(
                    .restingEnergy, on: day(iso), value: 2000, firstSample: interval.lowerBound,
                    lastSample: interval.upperBound, covered: covered * 3600
                )], refreshedAt: interval.upperBound, calendar: berlin)
            }
            #expect(read(hours).limits.isEmpty)
            #expect(read(hours - 2).limits.isEmpty)
            #expect(read(hours - 2.1).limits == [.restingGaps])
        }
    }

    @Test func survivesStorageAndLaterFields() throws {
        let original = make([resting(), active("612.345")])
        let data = try RecordCoding.encoder().encode(original)
        #expect(try RecordCoding.decoder().decode(ActivityDay.self, from: data) == original)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["addedLater"] = 1
        let extended = try JSONSerialization.data(withJSONObject: object)
        #expect(try RecordCoding.decoder().decode(ActivityDay.self, from: extended) == original)
    }

    @Test func sensorValuesBecomeExactNumbers() {
        #expect(Rational(measured: 612.3400000000001) == "612.34")
        #expect(Rational(measured: 0) == 0)
        #expect(Rational(measured: 0.0004) == 0)
        #expect(Rational(measured: .nan) == nil)
        #expect(Rational(measured: .infinity) == nil)
        #expect(Rational(measured: 1e300) == nil)
    }
}
