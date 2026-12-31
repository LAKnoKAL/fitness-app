import Foundation
import Testing
@testable import TrackerDomain

@Suite struct MomentParserTests {
    /// Monday evening in Kyiv.
    private let monday = at("2026-12-21", "20:00")

    private func read(_ text: String, now: Date? = nil, _ calendar: ReportingCalendar = kyiv) -> MomentReading {
        MomentParser.parse(text, now: now ?? monday, calendar: calendar)
    }

    @Test(arguments: [
        ("сьогодні", "2026-12-21"), ("вчора випив протеїн", "2026-12-20"), ("учора", "2026-12-20"),
        ("позавчора", "2026-12-19"), ("завтра", "2026-12-22"), ("післязавтра", "2026-12-23"),
        ("I drank it yesterday", "2026-12-20"), ("the day before yesterday", "2026-12-19"), ("tomorrow", "2026-12-22"),
        ("day after tomorrow", "2026-12-23"), ("wczoraj", "2026-12-20"), ("przedwczoraj", "2026-12-19"),
        ("dziś", "2026-12-21"), ("jutro", "2026-12-22"), ("pojutrze", "2026-12-23"), ("3 дні тому", "2026-12-18"),
        ("two days ago", "2026-12-19"), ("tydzień temu", "2026-12-14"),
        ("25.12", "2026-12-25"), ("25.12.2025", "2025-12-25"), ("25.12.26", "2026-12-25"), ("25/12", "2026-12-25"),
        ("2026-12-25", "2026-12-25"), ("25 грудня", "2026-12-25"), ("25-го грудня", "2026-12-25"),
        ("25 December", "2026-12-25"), ("Dec 25th", "2026-12-25"), ("December 25, 2025", "2025-12-25"),
        ("25 grudnia", "2026-12-25"), ("3 stycznia", "2027-01-03"), ("30 червня", "2026-06-30"),
    ])
    func daysAndDates(_ text: String, _ expected: String) {
        let reading = read(text)
        #expect(reading.day == day(expected), "\(text)")
        #expect(reading.precision == .dayOnly && reading.ambiguities.isEmpty)
        #expect(reading.isFuture == (day(expected) > day("2026-12-21")))
    }

    @Test func nothingSaidIsNotToday() {
        for text in ["200 г риби", "на обід", "о 14:30", "ввечері", "", "вчорашній борщ", "сьогоднішній суп"] {
            #expect(read(text).day == nil, "\(text)")
        }
        let nothing = read("Порахуй 200 г риби")
        #expect(nothing.isEmpty && nothing.precision == nil && nothing.isFuture == nil && nothing.time == nil)
    }

    @Test(arguments: [
        ("о 14:30", "14:30"), ("14:30", "14:30"), ("о 14.30", "14:30"), ("об 11:15", "11:15"), ("о 8 ранку", "08:00"),
        ("8 вечора", "20:00"), ("о 8 годині вечора", "20:00"), ("о 2 години дня", "14:00"), ("о 12 ночі", "00:00"),
        ("o 14:30", "14:30"), ("o 8 rano", "08:00"), ("o 8 wieczorem", "20:00"), ("o 2 w nocy", "02:00"),
        ("at 9pm", "21:00"), ("at 9:30 p.m.", "21:30"), ("at 12 am", "00:00"), ("9 in the evening", "21:00"),
        ("at noon", "12:00"), ("опівдні", "12:00"), ("о 19", "19:00"), ("о 12", "12:00"), ("о восьмій вечора", "20:00"),
        ("сніданок о 8", "08:00"), ("повечеряв о 8", "20:00"), ("обід о 2", "14:00"), ("ввечері о 8", "20:00"),
        ("вночі об 11", "23:00"), ("пів на восьму ранку", "07:30"), ("half past seven in the evening", "19:30"),
        ("kolacja o ósmej", "20:00"),
    ])
    func times(_ text: String, _ expected: String) {
        let reading = read(text)
        #expect(reading.time == LocalTime(text: expected), "\(text)")
        #expect(reading.precision == .exact && reading.ambiguities.isEmpty)
    }

    @Test func anHourAloneIsAQuestion() {
        let eight = LocalTime(text: "08:00")!, twenty = LocalTime(text: "20:00")!
        for text in ["о 8", "o 8", "at 8", "о восьмій", "at eight"] {
            #expect(read(text).time == nil, "\(text)")
            #expect(read(text).ambiguities == [.time([eight, twenty])], "\(text)")
        }
        // The same words are clear once the day and the verb leave one option.
        #expect(read("сьогодні о 8 з'їв банан", now: at("2026-12-21", "15:00")).time == eight)
        #expect(read("сьогодні о 8 доп'ю", now: at("2026-12-21", "15:00")).time == twenty)
    }

    @Test func amountsAndDurationsAreNotMoments() {
        for text in ["200 г", "25.12 г", "0,2%", "245 ₴", "2.10 €", "2 години", "2 дні", "1/2 пачки", "5.5", "31.02", "о 200 г"] {
            #expect(read(text).isEmpty, "\(text)")
        }
    }

    @Test(arguments: [
        ("на обід", MealSlot.lunch), ("Порахуй як обід", .lunch), ("за сніданком", .breakfast), ("вечеря", .dinner),
        ("Сібас забрав на вечерю", .dinner), ("перекус", .snack), ("for lunch", .lunch), ("na kolację", .dinner),
        ("na śniadanie", .breakfast), ("drugie śniadanie", .snack), ("поснідав", .breakfast), ("supper", .dinner),
    ])
    func meals(_ text: String, _ slot: MealSlot) {
        let reading = read(text)
        #expect(reading.slot == slot && reading.precision == .mealSlot && reading.day == nil, "\(text)")
        #expect(reading.isFuture == nil, "\(text)")
    }

    @Test(arguments: [
        ("ввечері", DayPart.evening), ("зранку", .morning), ("на ніч", .night), ("rano", .morning), ("wieczorem", .evening),
        ("після обіду", .afternoon), ("in the morning", .morning), ("w nocy", .night),
    ])
    func partsOfTheDay(_ text: String, _ part: DayPart) {
        let reading = read(text)
        #expect(reading.dayPart == part && reading.slot == nil && reading.precision == .mealSlot, "\(text)")
    }

    @Test func tonightAndLastNight() {
        let tonight = read("tonight", now: at("2026-12-21", "14:00"))
        #expect(tonight.day == day("2026-12-21") && tonight.dayPart == .evening && tonight.isFuture == true)
        #expect(read("tonight", now: at("2026-12-21", "18:00")).isFuture == false)
        #expect(read("last night").day == day("2026-12-20"))
    }

    // MARK: Weekdays

    @Test func weekdayAloneIsAQuestion() {
        #expect(read("в понеділок").ambiguities == [.day([day("2026-12-14"), day("2026-12-21"), day("2026-12-28")])])
        #expect(read("у суботу").ambiguities == [.day([day("2026-12-19"), day("2026-12-26")])])
        #expect(read("у суботу").day == nil && read("у суботу").precision == nil)
        // The verb answers it.
        #expect(read("у суботу з'їв піцу").day == day("2026-12-19"))
        #expect(read("w sobotę zjem pizzę").day == day("2026-12-26"))
        #expect(read("on Saturday I had pizza").isFuture == false)
    }

    @Test func lastAndNextWeekday() {
        #expect(read("минулої суботи").day == day("2026-12-19"))
        #expect(read("w zeszłą sobotę").day == day("2026-12-19"))
        #expect(read("last Saturday").day == day("2026-12-19"))
        #expect(read("наступного понеділка").day == day("2026-12-28"))
        #expect(read("цієї п'ятниці").day == day("2026-12-25"))
        // On Friday "last Tuesday" can be three or ten days ago.
        let friday = at("2026-12-25", "12:00")
        #expect(read("минулого вівторка", now: friday).ambiguities == [.day([day("2026-12-15"), day("2026-12-22")])])
        #expect(read("next Sunday", now: friday).ambiguities == [.day([day("2026-12-27"), day("2027-01-03")])])
    }

    @Test func weekdayAndDateMustAgree() {
        #expect(read("у п'ятницю 25.12").day == day("2026-12-25"))
        #expect(read("вчора, в неділю").day == day("2026-12-20"))
        let wrong = read("у четвер 25.12")
        #expect(wrong.day == nil)
        #expect(wrong.ambiguities.contains { if case .day(let days) = $0 { days.contains(day("2026-12-25")) } else { false } })
    }

    @Test func aDateHalfAYearAwayIsAQuestion() {
        // 1 July 2027 is 182 days after 31 December 2026 and 1 July 2026 is 183 days before it.
        #expect(read("1 липня", now: at("2026-12-31", "12:00")).day == day("2027-07-01"))
        #expect(read("2 липня", now: at("2027-01-01", "12:00")).day == day("2027-07-02"))
        #expect(read("29 лютого", now: at("2027-06-01", "12:00")).day == day("2028-02-29"))
        #expect(read("30 лютого").isEmpty == false && read("30 лютого").day == nil)
    }

    // MARK: Clock and zone

    /// S06, the date part: "вчора" follows the reporting zone, not UTC and not the phone.
    @Test func yesterdayFollowsTheReportingZone() {
        let instant = Date(timeIntervalSince1970: 1_797_892_200)  // 2026-12-21 22:30 UTC
        #expect(kyiv.localDate(of: instant) == day("2026-12-22"))
        #expect(read("Вчора випив протеїн", now: instant).day == day("2026-12-21"))
        let london = ReportingCalendar(zoneID: "Europe/London")
        #expect(read("Вчора випив протеїн", now: instant, london).day == day("2026-12-20"))
        #expect(read("Вчора випив протеїн", now: instant).precision == .dayOnly)
    }

    @Test func justAfterMidnight() {
        let night = at("2026-12-22", "00:30")
        #expect(read("вчора", now: night).day == day("2026-12-21"))
        #expect(read("сьогодні", now: night).day == day("2026-12-22"))
        #expect(read("вчора ввечері", now: night).day == day("2026-12-21"))
        // Dinner "today" at half past midnight is almost never eighteen hours ahead. Ask.
        let dinner = read("сьогодні на вечерю сібас", now: night)
        #expect(dinner.day == nil && dinner.slot == .dinner)
        #expect(dinner.ambiguities == [.day([day("2026-12-21"), day("2026-12-22")])])
        #expect(read("сьогодні на вечерю з'їм сібас", now: night).day == day("2026-12-22"))
        #expect(read("сьогодні о 00:10 випив воду", now: night).day == day("2026-12-22"))
    }

    /// Nobody has eaten anything in the coming evening.
    @Test(arguments: [
        "сьогодні о 22:00 з'їв яблуко", "сьогодні з'їв яблуко о 10 вечора", "today I ate an apple at 10pm", "dziś o 22:00 zjadłem jabłko",
        "сьогодні повечеряв рисом", "сьогодні ввечері з'їв яблуко",
    ])
    func eatenTodayButLaterThanNowIsAQuestion(_ text: String) {
        let reading = read(text, now: at("2026-12-22", "09:00"))
        #expect(reading.day == nil && reading.ambiguities == [.day([day("2026-12-21"), day("2026-12-22")])], "\(text)")
    }

    @Test func roundedHoursAndEarlyMealsStayToday() {
        for (text, clock) in [("сьогодні о 14:00 пообідав", "13:50"), ("сьогодні пообідав рисом", "10:30"), ("сьогодні о 9 поснідав", "09:00")] {
            let reading = read(text, now: at("2026-12-22", clock))
            #expect(reading.day == day("2026-12-22") && reading.isFuture == false && reading.ambiguities.isEmpty, "\(text)")
        }
        #expect(read("сьогодні о 22:00 з'їм яблуко", now: at("2026-12-22", "09:00")).isFuture == true)
        #expect(read("сьогодні на вечерю сібас", now: at("2026-12-22", "09:00")).day == day("2026-12-22"))
    }

    /// The day stays unsaid, so the caller can take the one before.
    @Test func anHourThatIsStillAheadWasLastNight() {
        let morning = at("2026-12-22", "09:00"), ten = LocalTime(text: "22:00")!
        for text in ["о 10 з'їв яблуко", "at 10 I ate an apple", "o 10 zjadłem jabłko"] {
            let reading = read(text, now: morning)
            #expect(reading.time == ten && reading.day == nil && reading.isFuture == false && reading.ambiguities.isEmpty, "\(text)")
        }
        // Eight o'clock has been this morning as well.
        #expect(read("о 8 з'їв яблуко", now: morning).ambiguities.count == 1)
        #expect(read("о 10 з'їм яблуко", now: morning).ambiguities.count == 1)
    }

    @Test(arguments: [
        "щойно з'їв банан", "тільки що випив каву", "зараз їм борщ", "I just had a banana", "eating soup now", "właśnie zjadłem banana",
        "przed chwilą zjadłem banana",
    ])
    func justNowIsAMoment(_ text: String) {
        let reading = read(text)
        #expect(reading.day == day("2026-12-21") && reading.time == LocalTime(text: "20:00") && reading.isFuture == false, "\(text)")
    }

    @Test func nowGivesWayToWhatElseWasSaid() {
        #expect(read("зараз запишу: вчора їв борщ").day == day("2026-12-20"))
        #expect(read("щойно згадав, о 14:30 їв борщ").time == LocalTime(text: "14:30"))
        #expect(read("just one banana").isEmpty && read("just a coffee").isEmpty)
    }

    @Test func smallHoursOfYesterdayAreAQuestion() {
        #expect(read("вчора о 2 ночі").ambiguities == [.day([day("2026-12-20"), day("2026-12-21")])])
        #expect(read("вчора о 02:00").day == day("2026-12-20"))
        #expect(read("сьогодні о 2 ночі з'їв банан").day == day("2026-12-21"))
    }

    @Test func clockChanges() {
        // Kyiv skips 03:00-04:00 on 28 March 2027 and repeats it on 25 October 2026.
        let spring = at("2027-03-28", "12:00")
        #expect(read("вчора", now: spring).day == day("2027-03-27"))
        let gap = read("сьогодні о 3:30", now: spring)
        #expect(gap.time == LocalTime(text: "03:30") && gap.isFuture == false)
        #expect(kyiv.localTime(of: gap.instant(ifUnstated: day("2027-03-28"), in: kyiv)) == LocalTime(text: "04:00"))
        for hour in ["00:30", "02:30", "23:30"] {
            #expect(read("вчора", now: at("2026-10-26", hour)).day == day("2026-10-25"), "\(hour)")
            #expect(read("вчора", now: at("2026-10-25", hour)).day == day("2026-10-24"), "\(hour)")
            #expect(read("завтра", now: at("2026-10-24", hour)).day == day("2026-10-25"), "\(hour)")
        }
    }

    @Test func elapsedTime() {
        let reading = read("2 години тому з'їв банан", now: at("2026-12-22", "01:15"))
        #expect(reading.day == day("2026-12-21") && reading.time == LocalTime(text: "23:15"))
        #expect(reading.isFuture == false && reading.precision == .exact)
        #expect(read("півгодини тому").time == LocalTime(text: "19:30"))
        #expect(read("an hour ago").time == LocalTime(text: "19:00"))
    }

    // MARK: Several moments

    @Test func halfThisEveningAndTheRestTomorrow() {
        let text = "Половину випив ввечері, решту доп'ю завтра"
        let moments = MomentParser.moments(in: text, now: monday, calendar: kyiv)
        #expect(moments.count == 2)
        #expect(moments.first?.dayPart == .evening && moments.first?.day == nil && moments.first?.isFuture == false)
        #expect(moments.last?.day == day("2026-12-22") && moments.last?.dayPart == nil && moments.last?.isFuture == true)
        let whole = read(text)
        #expect(whole.ambiguities == [.severalMoments] && whole.day == nil && whole.dayPart == nil)
    }

    @Test func partsOfOneMomentJoinAcrossCommas() {
        for text in ["Вчора, на обід, з'їв рибу", "Вчора з'їв рибу, на обід", "Обід: 200 г риби, вчора"] {
            let reading = read(text)
            #expect(reading.day == day("2026-12-20") && reading.slot == .lunch && reading.ambiguities.isEmpty, "\(text)")
        }
    }

    @Test func aDayHoldsForTheNextMeal() {
        let moments = MomentParser.moments(in: "Вчора на обід рис, на вечерю сібас", now: monday, calendar: kyiv)
        #expect(moments.map(\.slot) == [.lunch, .dinner])
        #expect(moments.map(\.day) == [day("2026-12-20"), day("2026-12-20")])
        #expect(read("Вчора на обід рис, на вечерю сібас").day == day("2026-12-20"))
        // It does not hold against the tense of the verb.
        let later = MomentParser.moments(in: "Половину випив вчора, решту доп'ю ввечері", now: monday, calendar: kyiv)
        #expect(later.map(\.day) == [day("2026-12-20"), nil])
        // A diary with a heading.
        let list = MomentParser.moments(in: "Вчора:\nсніданок: омлет\nобід: борщ", now: monday, calendar: kyiv)
        #expect(list.map(\.slot) == [.breakfast, .lunch] && list.allSatisfy { $0.day == day("2026-12-20") })
    }

    @Test func rangesPointAtTheWords() {
        let text = "Вчора з'їв 200 г риби о 14:30"
        #expect(read(text).ranges.map { String(text[$0]) } == ["Вчора", "о 14:30"])
        let lunch = "З'їв на обід борщ"
        #expect(read(lunch).ranges.map { String(lunch[$0]) } == ["на обід"])
    }

    @Test func instantUsesOnlyWhatWasSaid() {
        let selected = day("2026-12-18")
        func instant(_ text: String) -> Date { read(text).instant(ifUnstated: selected, in: kyiv) }
        #expect(instant("о 14:30") == at("2026-12-18", "14:30"))
        #expect(instant("вчора") == at("2026-12-20", "12:00"))
        #expect(instant("вчора на вечерю") == at("2026-12-20", "19:00"))
        #expect(instant("завтра зранку") == at("2026-12-22", "09:00"))
        #expect(instant("200 г") == at("2026-12-18", "12:00"))
    }

    /// Whatever the day, "вчора", "сьогодні" and "завтра" are neighbours, at any minute and in any zone.
    @Test func relativeDaysAreNeighbours() {
        var generator = SeededGenerator(seed: 7)
        for zone in ["Europe/Kyiv", "Europe/London", "America/New_York", "Pacific/Auckland", "Asia/Kolkata"] {
            let calendar = ReportingCalendar(zoneID: zone)
            for _ in 0..<200 {
                let now = Date(timeIntervalSince1970: Double(Int.random(in: 1_700_000_000...1_900_000_000, using: &generator)))
                let today = calendar.localDate(of: now)
                #expect(read("вчора", now: now, calendar).day == today.adding(days: -1))
                #expect(read("dziś", now: now, calendar).day == today)
                #expect(read("tomorrow", now: now, calendar).day == today.adding(days: 1))
                let last = read("минулої середи", now: now, calendar)
                let options = last.day.map { [$0] } ?? last.ambiguities.flatMap { ambiguity -> [LocalDate] in
                    if case .day(let days) = ambiguity { days } else { [] }
                }
                #expect(!options.isEmpty && options.allSatisfy { $0 < today && $0.weekday == .wednesday })
            }
        }
    }
}
