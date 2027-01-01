import Foundation
import Testing
@testable import TrackerDomain

@Suite struct WeightTrendTests {
    private func entry(_ kilograms: Rational, _ iso: String, _ time: String = "08:00") -> WeightEntry {
        WeightEntry(kilograms: kilograms, instant: at(iso, time), zoneID: "Europe/Kyiv")
    }

    /// One weight per day, counted from the first date. `nil` is a day without a measurement.
    private func trend(_ values: [Rational?], from iso: String) -> WeightTrend {
        WeightTrend(entries: values.enumerated().compactMap { offset, value in
            value.map { entry($0, day(iso).adding(days: offset).iso) }
        }, calendar: kyiv)
    }

    @Test func theEarliestMeasurementStandsForTheDay() {
        let morning = entry("80.2", "2026-12-20", "07:10")
        let trend = WeightTrend(entries: [
            entry("81.6", "2026-12-20", "22:00"), morning, entry("80.9", "2026-12-20", "13:00"), entry(80, "2026-12-21"),
        ].shuffled(), calendar: kyiv)
        #expect(trend.days.map(\.date) == [day("2026-12-20"), day("2026-12-21")])
        #expect(trend.days[0].kilograms == "80.2")
        #expect(trend.days[0].entryID == morning.id)
        #expect(trend.days[0].measurements == 3)
    }

    @Test func fourObservedDaysAreNeeded() {
        let three = trend([80, nil, 81, nil, 82, nil, nil], from: "2026-12-14").window(endingOn: day("2026-12-20"))
        #expect(three.observedDays == 3)
        #expect(three.mean == nil)
        let four = trend([80, nil, 81, nil, 82, nil, 83], from: "2026-12-14").window(endingOn: day("2026-12-20"))
        #expect(four.observedDays == 4)
        #expect(four.mean == "81.5")
        #expect(four.range == DayRange(start: day("2026-12-14"), end: day("2026-12-21")))
    }

    @Test func theWindowIsSevenCalendarDays() {
        // The day before the window is heavy on purpose.
        let values = trend([200, 80, 80, 80, 80, 80, 80, 80], from: "2026-12-13")
        #expect(values.window(endingOn: day("2026-12-20")).mean == 80)
        #expect(values.window(endingOn: day("2026-12-19")).mean == Rational(200 + 6 * 80, 7))
        #expect(values.window(endingOn: day("2026-12-13")).observedDays == 1)
    }

    @Test func adjacentWindowsAreComparedOnlyWhenBothQualify() throws {
        let values = trend([81, 81, 81, 81, nil, nil, nil, "80.5", "80.5", "80.5", "80.5", "80.5", nil, nil], from: "2026-12-07")
        let change = try #require(values.recentChange(endingOn: day("2026-12-20")))
        #expect(change.kilograms == "-0.5")
        #expect(change.direction == .down)
        #expect(change.earlier.observedDays == 4 && change.later.observedDays == 5)
        #expect(change.earlier.range.end == change.later.range.start)
        #expect(!change.isNoticeable)
        // One measurement fewer in the first week and there is nothing to compare.
        let sparse = trend([81, 81, 81, nil, nil, nil, nil, "80.5", "80.5", "80.5", "80.5"], from: "2026-12-07")
        #expect(sparse.recentChange(endingOn: day("2026-12-20")) == nil)
    }

    @Test func overlappingWindowsAreNeverCompared() {
        let values = trend(Array(repeating: 80, count: 30), from: "2026-12-01")
        #expect(WeightChange(from: values.window(endingOn: day("2026-12-14")), to: values.window(endingOn: day("2026-12-20"))) == nil)
        #expect(WeightChange(from: values.window(endingOn: day("2026-12-14")), to: values.window(endingOn: day("2026-12-21"))) != nil)
        #expect(WeightChange(from: values.window(endingOn: day("2026-12-21")), to: values.window(endingOn: day("2026-12-14"))) == nil)
    }

    @Test func directionAndNoticeAreGentle() throws {
        func change(_ before: Rational, _ after: Rational) throws -> WeightChange {
            let values = trend(Array(repeating: before, count: 7) + Array(repeating: after, count: 7), from: "2026-12-07")
            return try #require(values.recentChange(endingOn: day("2026-12-20")))
        }
        #expect(try change(80, "80.09").direction == .steady)
        #expect(try change(80, "80.1").direction == .up)
        #expect(try change(80, "79.9").direction == .down)
        #expect(try !change(80, "79.2").isNoticeable, "Exactly one percent in a week")
        #expect(try change(80, "79.1").isNoticeable)
        #expect(try change(80, "81").isNoticeable)
        // The same difference over three weeks is slower and stays quiet.
        let before: [Rational?] = Array(repeating: 80, count: 7), pause: [Rational?] = Array(repeating: nil, count: 14)
        let slow = trend(before + pause + Array(repeating: "78.5", count: 7), from: "2026-11-23")
        let overMonth = try #require(WeightChange(
            from: slow.window(endingOn: day("2026-11-29")), to: slow.window(endingOn: day("2026-12-20"))
        ))
        #expect(overMonth.kilograms == "-1.5")
        #expect(!overMonth.isNoticeable)
    }

    /// Nobody is asked for the hour of a weighing.
    @Test func aWeightForADayGetsItsMoment() {
        let evening = at("2026-12-20", "19:40")
        #expect(WeightEntry.instant(on: day("2026-12-20"), now: evening, in: kyiv) == evening)
        #expect(WeightEntry.instant(on: day("2026-12-19"), now: evening, in: kyiv) == at("2026-12-19", "08:00"))
        // Half past midnight in Kyiv is still the evening before in New York. The diary's zone decides.
        let newYork = ReportingCalendar(zoneID: "America/New_York"), night = at("2026-12-21", "00:30")
        #expect(WeightEntry.instant(on: day("2026-12-20"), now: night, in: newYork) == night)
        #expect(WeightEntry.instant(on: day("2026-12-20"), now: night, in: kyiv) == at("2026-12-20", "08:00"))
        #expect(WeightEntry.instant(on: day("2026-03-29"), now: evening, in: kyiv) == at("2026-03-29", "08:00"), "The clocks changed at three")
    }

    /// The first weight of a day counts. One that is added later must not push it aside, typed or from a scale.
    @Test func aWeightAddedToAnEarlierDayComesAfterTheOnesThatAreThere() {
        let now = at("2026-12-21", "19:40"), friday = day("2026-12-18")
        func add(_ kilograms: Rational, to others: [WeightEntry]) -> [WeightEntry] {
            others + [WeightEntry(
                kilograms: kilograms, instant: WeightEntry.instant(on: friday, now: now, in: kyiv, besides: others), zoneID: kyiv.zoneID
            )]
        }
        let typed = add("84.1", to: add("82.9", to: [entry("83.5", "2026-12-17", "23:30")]))
        #expect(typed.map(\.instant).dropFirst() == [at("2026-12-18", "08:00"), at("2026-12-18", "08:01")])
        #expect(WeightTrend(entries: typed, calendar: kyiv)[friday] == "82.9")
        #expect(WeightTrend(entries: add("84.1", to: [entry("83", "2026-12-18", "09:30")]), calendar: kyiv)[friday] == 83)
        let midnight = add("84.1", to: [entry("83", "2026-12-18", "23:59")]).last
        #expect(midnight.map { kyiv.localDate(of: $0.instant) } == friday, "It stays on its day")
    }

    /// 84.3 was typed instead of 83.4.
    @Test func aCorrectionKeepsTheMomentUnlessTheDayChanges() {
        // Typed on a trip. The entry keeps that zone, the day is always one of the diary.
        let typed = WeightEntry(kilograms: "84.3", instant: at("2026-12-20", "07:30"), zoneID: "Asia/Tokyo")
        let now = at("2026-12-28", "20:00")
        let right = typed.corrected(to: "83.4", on: day("2026-12-20"), now: now, in: kyiv)
        #expect(right.id == typed.id && right.kilograms == "83.4" && right.instant == typed.instant)
        #expect(typed.corrected(to: "84.3", on: day("2026-12-20"), now: now, in: kyiv) == typed, "Nothing to store")
        let moved = typed.corrected(to: "83.4", on: day("2026-12-19"), now: now, in: kyiv)
        #expect(moved.id == typed.id && moved.instant == at("2026-12-19", "08:00") && moved.zoneID == typed.zoneID)
        #expect(typed.corrected(to: "83.4", on: day("2026-12-28"), now: now, in: kyiv).instant == now)
    }

    // MARK: Pace

    /// 0.1 kg a day for weeks. Which days were weighed must not change what that means.
    private func losing(_ days: [Int]) -> WeightTrend {
        WeightTrend(entries: days.map { entry(84 - Rational($0 - 14, 10), "2026-12-\($0)") }, calendar: kyiv)
    }

    @Test func thePaceIsMeasuredBetweenTheDaysThatWereWeighed() throws {
        // The means are ten days apart, so one kilogram is 0.7 a week and no "more than 1%".
        let wide = try #require(losing([14, 15, 16, 17, 24, 25, 26, 27]).recentChange(endingOn: day("2026-12-27")))
        #expect(wide.kilograms == -1 && wide.weekly == Rational(-7, 10))
        #expect(!wide.isNoticeable)
        let daily = try #require(losing(Array(14...27)).recentChange(endingOn: day("2026-12-27")))
        #expect(daily.kilograms == Rational(-7, 10) && daily.weekly == Rational(-7, 10))
    }

    @Test func theOutlookKeepsItsPaceWhicheverDaysWereWeighed() throws {
        // At 0.1 kg a day the mean of 18 to 24 January is 80.2.
        for days in [[17, 18, 19, 20, 21, 22, 23, 24], Array(14...27), [15, 16, 18, 19, 22, 24, 25, 27]] {
            let outlook = try #require(losing(days).outlook(endingOn: day("2026-12-27")), "\(days)")
            #expect((outlook.kilograms.lowerBound + outlook.kilograms.upperBound) / 2 == Rational(802, 10), "\(days)")
        }
    }

    // MARK: Outlook

    /// Two weeks of daily weighing. Every value is off its weekly mean by `noise`, up and down in turn.
    private func twoWeeks(_ before: Rational, _ after: Rational, noise: Rational) -> WeightTrend {
        let swing = [noise, -noise, noise, -noise, noise, -noise, 0]
        return trend(swing.map { before + $0 } + swing.map { after + $0 }, from: "2026-12-07")
    }

    @Test func theOutlookContinuesTheObservedChangeAsARange() throws {
        // 0.6 kg down in a week. The daily values are 0.35 kg off their mean: six of seven days by 7/6 of that.
        let outlook = try #require(twoWeeks("83.6", "83", noise: Rational(35 * 7, 600)).outlook(endingOn: day("2026-12-20")))
        #expect(WeightOutlook.weeks == 4)
        #expect(outlook.kilograms == (83 - 4 * Rational(95, 100))...(83 - 4 * Rational(25, 100)))
        let gain = try #require(twoWeeks(83, "83.6", noise: Rational(35 * 7, 600)).outlook(endingOn: day("2026-12-20")))
        #expect(gain.kilograms == (Rational(836, 10) + 1)...(Rational(836, 10) + Rational(38, 10)))
    }

    /// Whatever is shown keeps the direction of the change and is never a single number.
    @Test func theOutlookIsNeverExact() throws {
        let steady = try #require(twoWeeks(80, "79.5", noise: 0).outlook(endingOn: day("2026-12-20")))
        #expect(steady.kilograms == "76.5"..."78.5", "A scale that repeats itself still leaves a glass of water open")
        for noise: Rational in [0, "0.1", "0.3", "0.45"] {
            let outlook = try #require(twoWeeks(90, "89.5", noise: noise).outlook(endingOn: day("2026-12-20")))
            #expect(outlook.kilograms.upperBound < "89.5" && outlook.kilograms.lowerBound < outlook.kilograms.upperBound - 1)
        }
    }

    @Test func noOutlookWithoutAClearChange() {
        func outlook(_ before: Rational, _ after: Rational, noise: Rational) -> WeightOutlook? {
            twoWeeks(before, after, noise: noise).outlook(endingOn: day("2026-12-20"))
        }
        #expect(outlook(80, "79.75", noise: 0) == nil, "A glass of water")
        #expect(outlook(80, "79.74", noise: 0) != nil)
        #expect(outlook(80, "79.4", noise: 1) == nil, "The days themselves swing more than the weeks differ")
        #expect(outlook(80, 80, noise: "0.3") == nil)
        // More than one percent in a week is called water, salt or another scale. That is no pace to go on with.
        #expect(outlook(80, "79.1", noise: "0.1") == nil)
        #expect(outlook(80, "79.2", noise: "0.1") != nil)
    }

    @Test func noOutlookWithoutTwoFullWeeks() {
        let sparse = trend([81, 81, 81, nil, nil, nil, nil, "80.5", "80.5", "80.5", "80.5"], from: "2026-12-07")
        #expect(sparse.outlook(endingOn: day("2026-12-20")) == nil)
        #expect(twoWeeks("83.6", 83, noise: 0).outlook(endingOn: day("2026-12-25")) == nil, "Nobody stepped on the scale lately")
        #expect(WeightTrend(entries: [], calendar: kyiv).outlook(endingOn: day("2026-12-20")) == nil)
    }

    @Test func aNightWeighingBelongsToItsReportingDay() {
        let late = entry(80, "2026-12-20", "00:30")
        #expect(WeightTrend(entries: [late], calendar: kyiv).days.map(\.date) == [day("2026-12-20")])
        let london = ReportingCalendar(zoneID: "Europe/London")
        #expect(WeightTrend(entries: [late], calendar: london).days.map(\.date) == [day("2026-12-19")])
        #expect(WeightTrend(entries: [entry(0, "2026-12-20"), entry(-3, "2026-12-20")], calendar: kyiv).days.isEmpty)
        #expect(WeightTrend(entries: [], calendar: kyiv).window(endingOn: day("2026-12-20")).mean == nil)
    }
}
