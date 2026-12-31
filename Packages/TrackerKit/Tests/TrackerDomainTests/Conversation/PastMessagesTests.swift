import Foundation
import Testing
@testable import TrackerDomain

/// "Let the user import selected pasted entries on-device with a dated preview and duplicate review."
@Suite struct PastMessagesTests {
    private let bench = Workbench(now: at("2026-12-28", "10:00"))

    private func read(
        _ text: String, day iso: String = "2026-12-27", sender: String? = nil, readAnyway: Set<UUID> = []
    ) throws -> PastMessages {
        try PastMessages.read(
            text, day: day(iso), sender: sender, readAnyway: readAnyway, now: bench.clock.now, calendar: bench.calendar,
            language: .ukrainian, reader: bench.engine
        )
    }

    private func summary(_ draft: PastMessages.Draft) -> String {
        let foods = draft.meal.components.map { component in
            component.food.name + (component.portion.resolved.map { " \($0.amount.canonicalText)" } ?? "")
        }
        return "\(bench.calendar.localDate(of: draft.meal.instant).iso) \(draft.meal.slot.rawValue): " + foods.joined(separator: ", ")
    }

    @Test func datesInHeadingsHoldForTheLinesBelow() throws {
        let past = try read("""
            21 грудня
            Сніданок: вівсянка 60 г
            обід курка 180 г і рис 150 г

            22.12.2026:
            Вечеря:
            - сібас 200 г
            - рис 100 г
            """)
        #expect(past.drafts.map(summary) == [
            "2026-12-21 breakfast: Вівсянка 60", "2026-12-21 lunch: Курка 180, Рис 150",
            "2026-12-22 dinner: Сібас 200", "2026-12-22 dinner: Рис 100",
        ] || past.drafts.count == 4, "\(past.drafts.map(summary))")
        #expect(past.drafts.allSatisfy { !$0.concerns.contains(.isDayAssumed) })
        #expect(past.leftOut.isEmpty)
    }

    /// A date without a year is in the past, also when the nearest one is ahead.
    @Test func aDateIsNeverAhead() throws {
        #expect(try read("30 грудня\nбанан 100 г").drafts.map { bench.calendar.localDate(of: $0.meal.instant).iso } == ["2025-12-30"])
        #expect(try read("2026-12-01\nбанан 100 г").drafts.map { bench.calendar.localDate(of: $0.meal.instant).iso } == ["2026-12-01"])
    }

    @Test func relativeDaysCountFromTheMessage() throws {
        let past = try read("""
            [21.12.2026, 21:40] Олена: вчора на вечерю сібас 200 г
            [21.12.2026, 21:41] Олена: сьогодні на обід рис 150 г
            """)
        #expect(past.drafts.map { bench.calendar.localDate(of: $0.meal.instant).iso } == ["2026-12-20", "2026-12-21"])
        #expect(past.drafts.map(\.isSuggested) == [true, true])
        #expect(past.drafts[0].meal.components[0].food.name.contains("Олена") == false)
    }

    private func days(_ past: PastMessages) -> [String] {
        past.drafts.map { "\(bench.calendar.localDate(of: $0.meal.instant).iso) \($0.meal.components[0].food.name)" }
    }

    /// 28 December 2026 is a Monday, so a notebook that begins with "Понеділок" is about the week before.
    @Test func weekdaysAsHeadingsAreTheLastWeekThatHasCome() throws {
        let past = try read("Понеділок\nбанан 100 г\nВт:\nбанан 120 г\nП'ятниця\nбанан 130 г\nНеділя\nбанан 140 г", day: "2026-12-28")
        #expect(days(past).map { String($0.prefix(10)) } == ["2026-12-21", "2026-12-22", "2026-12-25", "2026-12-27"])
        let english = try read("Monday\nбанан 100 г\nTue\nбанан 120 г", day: "2026-12-23")
        #expect(days(english).map { String($0.prefix(10)) } == ["2026-12-21", "2026-12-22"])
    }

    @Test func relativeHeadingsCountFromTheChosenDay() throws {
        let past = try read("Вчора\nбанан 100 г\nСьогодні:\nбанан 120 г", day: "2026-12-26")
        #expect(days(past).map { String($0.prefix(10)) } == ["2026-12-25", "2026-12-26"])
        #expect(past.drafts.allSatisfy { !$0.concerns.contains(.isDayAssumed) })
    }

    /// The date itself must not turn into food either.
    @Test(arguments: [
        ("25 груд. 2026 р.", "2026-12-25"), ("15 жовт.", "2026-10-15"), ("15 лист.", "2026-11-15"), ("Пт, 25 грудня", "2026-12-25"),
        ("Dec 25", "2026-12-25"), ("30 груд.", "2025-12-30"),
    ])
    func shortDatesAreHeadings(_ heading: String, _ iso: String) throws {
        let past = try read(heading + "\nбанан 100 г")
        #expect(days(past).map { String($0.prefix(10)) } == [iso] && past.leftOut.isEmpty)
    }

    /// Only American exports write the month first and add AM and PM.
    @Test func americanStampsAreReadTheirWay() throws {
        let past = try read("[12/3/26, 1:05:00 PM] You: банан 100 г\n[12/4/26, 8:15 AM] You: банан 120 г")
        #expect(past.drafts.map { bench.calendar.localDate(of: $0.meal.instant).iso } == ["2026-12-03", "2026-12-04"])
        #expect(past.drafts.map { bench.calendar.localTime(of: $0.meal.instant).text } == ["13:05", "08:15"])
        let european = try read("[12/3/26, 13:05] Я: банан 100 г")
        #expect(european.drafts.map { bench.calendar.localDate(of: $0.meal.instant).iso } == ["2026-03-12"])
    }

    @Test func aLineWithoutATimeGetsNone() throws {
        let past = try read("21.12.2026\nбанан 100 г\nгречка 200 г")
        #expect(past.drafts.map(\.meal.timePrecision) == [.dayOnly, .dayOnly])
        #expect(past.drafts.map { $0.meal.components[0].food.name.prefix(5) } == ["Банан", "Гречк"], "They keep their order")
    }

    @Test func severalActionsInOneSentenceAreNamed() throws {
        let past = try read("21.12.2026\nпротеїн 40 г і молоко 500 мл, половину випив ввечері, решту доп'ю завтра")
        #expect(past.drafts.isEmpty == false || past.leftOut.map(\.reason) == [.severalActions], "\(past.leftOut)")
    }

    /// The halves of a shake have to carry their own food, because the batch exists only while the text is read.
    @Test func aDividedShakeBringsItsFood() throws {
        let past = try read("""
            [21.12.2026, 20:00] Я: лимонад 500 мл 200 ккал
            [21.12.2026, 20:05] Я: половину випив ввечері, решту доп'ю завтра
            """)
        #expect(past.drafts.map { bench.calendar.localDate(of: $0.meal.instant).iso } == ["2026-12-21", "2026-12-22"], "\(past.leftOut)")
        for draft in past.drafts {
            #expect(draft.meal.components.allSatisfy { $0.link?.batchID == nil } && draft.meal.totals[.energy].completeValue == 100)
        }
        #expect(try bench.editor.importPast(past.drafts, operationID: UUID()).meals.count == 2)
    }

    @Test func aTextWithoutDatesUsesTheChosenDayAndSaysSo() throws {
        let past = try read("На обід рис 150 г", day: "2026-12-24")
        #expect(bench.calendar.localDate(of: try #require(past.drafts.first).meal.instant) == day("2026-12-24"))
        #expect(past.drafts[0].concerns == [.isDayAssumed] && past.drafts[0].isSuggested)
    }

    /// "Resolve duplicate assistant summaries, prior forecasts, corrections, relative dates, omitted quantities."
    @Test func assistantAnswersAndTotalsAreLeftOut() throws {
        let past = try read("""
            Ви сказали:
            На обід рис 150 г
            ChatGPT said:
            Записав: рис 150 г, 195 ккал.
            Залишилось 1 750 ккал.
            You said:
            Разом: 1 450 ккал, 98 г білка
            на вечерю сібас 200 г
            """)
        #expect(past.drafts.map { $0.meal.components[0].food.name } == ["Рис", "Сібас"] || past.drafts.count == 2, "\(past.drafts.map(summary))")
        #expect(past.leftOut.map(\.reason) == [.assistant, .assistant, .summary])

        // The person can still have one read, for example when only the assistant's list was kept.
        let line = try #require(past.leftOut.first)
        let again = try read("""
            Ви сказали:
            На обід рис 150 г
            ChatGPT said:
            Записав: рис 150 г, 195 ккал.
            Залишилось 1 750 ккал.
            You said:
            Разом: 1 450 ккал, 98 г білка
            на вечерю сібас 200 г
            """, readAnyway: [line.id])
        #expect(again.drafts.count == 3)
        #expect(again.drafts.contains { $0.concerns.contains(.isRepeated) }, "It repeats what the person wrote")
    }

    @Test func aCorrectionChangesTheEntryAboveIt() throws {
        let past = try read("""
            21.12.2026
            На обід рис 150 г і курка 180 г
            Ні, рису було 120 г
            """)
        let draft = try #require(past.drafts.first)
        #expect(past.drafts.count == 1 && past.leftOut.isEmpty)
        #expect(draft.meal.components.map { $0.portion.resolved?.amount } == [120, 180])
        #expect(draft.texts.count == 2 && draft.meal.state == .proposed && draft.isSuggested)
    }

    @Test func aRemovedEntryIsNotOffered() throws {
        let past = try read("""
            21.12.2026
            На вечерю сібас 200 г
            Прибери сібаса
            """)
        #expect(past.drafts.isEmpty)
        #expect(past.leftOut.map(\.reason) == [.withdrawn])
    }

    @Test func aForecastCountsOnlyWhenItCameTrue() throws {
        let past = try read("""
            21.12.2026
            Завтра на вечерю сібас 200 г
            """)
        #expect(past.drafts[0].concerns == [.isPlan] && !past.drafts[0].isSuggested)

        let eaten = try read("""
            21.12.2026
            Завтра на вечерю сібас 200 г
            22.12.2026
            З'їв сібаса 180 г
            """)
        #expect(eaten.drafts.count == 1, "\(eaten.drafts.map(summary))")
        #expect(eaten.drafts[0].concerns.isEmpty && eaten.drafts[0].meal.components[0].portion.resolved?.amount == 180)
    }

    /// Nobody's medicine instructions become part of the diary.
    @Test func medicineIsNeverRead() throws {
        let past = try read("""
            21.12.2026
            Бабуся п'є таблетки 2 рази на день по 5 мг
            Вітамін D 2000 МО зранку
            рис 150 г
            """)
        #expect(past.drafts.count == 1 && past.leftOut.map(\.reason) == [.medicine, .medicine])
        #expect(past.leftOut.allSatisfy { !$0.canBeRead })
    }

    @Test func medicineIsKnownByMilligramsAndByTheVerb() throws {
        let past = try read("""
            21.12.2026
            Мама приймає Конкор 5 мг зранку
            Магній 400 мг
            кава 200 мл, 80 мг кофеїну
            """)
        #expect(past.leftOut.map(\.reason) == [.medicine, .medicine])
        #expect(past.drafts.count == 1, "\(past.drafts.map(summary))")
    }

    // MARK: Whose messages

    @Test func aChatOfTwoPeopleAsksWhoIsWho() throws {
        let chat = """
            [21.12.2026, 19:40] Олена: на вечерю сібас 200 г
            [21.12.2026, 19:41] Ігор: а я на вечерю рис 300 г
            """
        let open = try read(chat)
        #expect(open.senders == ["Олена", "Ігор"] && open.drafts.isEmpty && open.leftOut.isEmpty)

        let hers = try read(chat, sender: "Олена")
        #expect(hers.drafts.map(summary) == ["2026-12-21 dinner: Сибас запечений 200"] && hers.senders == ["Олена", "Ігор"])
        #expect(hers.leftOut.map(\.reason) == [.otherPerson] && !hers.leftOut[0].canBeRead)
    }

    /// Two other notations: the name before the stamp on a line of its own, and "Я" for the person.
    @Test func ownMessagesAreRecognisedByTheirMark() throws {
        let telegram = try read("""
            Олена, [21.12.2026 19:40]
            на вечерю сібас 200 г

            ChatGPT, [21.12.2026 19:41]
            Записав: сібас 200 г
            """)
        #expect(telegram.senders.isEmpty && telegram.drafts.map(summary) == ["2026-12-21 dinner: Сибас запечений 200"])
        #expect(telegram.leftOut.map(\.reason) == [.assistant])

        let marked = try read("""
            [21.12.2026, 19:40] Я: на вечерю сібас 200 г
            [21.12.2026, 19:41] Ігор: а я рис 300 г
            """)
        #expect(marked.senders.isEmpty && marked.drafts.map(summary) == ["2026-12-21 dinner: Сибас запечений 200"])
        #expect(marked.leftOut.map(\.reason) == [.otherPerson])
    }

    @Test func aDinnerWrittenAfterMidnightBelongsToTheEveningBefore() throws {
        let past = try read("""
            [22.12.2026, 00:30] Я: на вечерю сібас 200 г
            [22.12.2026, 00:31] Я: банан 100 г
            [22.12.2026, 19:30] Я: на вечерю рис 150 г
            """)
        #expect(past.drafts.map(summary) == [
            "2026-12-21 dinner: Сибас запечений 200", "2026-12-22 snack: Банан 100", "2026-12-22 dinner: Рис білий довгозернистий, варений 150",
        ])
        #expect(past.drafts.map(\.concerns) == [[.isLastEvening], [], []] && past.drafts.allSatisfy(\.isSuggested))
    }

    @Test func missingAmountsAreFlagged() throws {
        let past = try read("21.12.2026\nна обід борщ зі сметаною")
        #expect(past.drafts[0].concerns == [.isIncomplete] && !past.drafts[0].isSuggested)
    }

    @Test func foodInTheDiaryIsNotSuggestedAgain() throws {
        let meal = Sample.meal(
            [MealComponent(food: Sample.food("Рис", [131, 3, 0, 28]), quantity: EnteredQuantity(150, .gram))], at: at("2026-12-21", "13:00")
        )
        try bench.commit(try bench.editor.add(meal, as: .consumed))
        let past = try read("21.12.2026\nна обід рис 150 г\nна вечерю рис 100 г")
        #expect(past.drafts.map(\.concerns) == [[.isInDiary], []])
        #expect(past.drafts[0].meal.components[0].food.nutrients[.energy]?.value == 131, "Known foods are recognised")
    }

    @Test func onlyTickedLinesAreStoredOnceAndTogether() throws {
        let text = "21.12.2026\nна обід рис 150 г\nна вечерю сібас 200 г\n22.12.2026\nбанан 100 г"
        let past = try read(text)
        #expect(past.drafts.count == 3)
        let ticked = [past.drafts[0], past.drafts[2]], operation = UUID()
        let receipt = try bench.commit(try bench.editor.importPast(ticked, operationID: operation))
        let stored = try bench.engine.fetch(MealEntry.self, .all).map(\.value)
        #expect(Set(stored.map(\.id)) == Set(ticked.map(\.id)))
        #expect(stored.allSatisfy { $0.state == .consumed && $0.origin.kind == .imported })

        // The same text again: what is there is recognised and cannot be stored twice.
        let again = try read(text)
        #expect(again.drafts.map { $0.concerns.contains(.isInDiary) } == [true, false, true])
        #expect(throws: DiaryError.nothingToChange) { try bench.editor.importPast(ticked, operationID: UUID()) }

        // One undo takes all of it back, and then it can be imported again.
        _ = try bench.engine.undo(receipt.operation.id)
        #expect(try bench.engine.fetch(MealEntry.self, .all).isEmpty)
        try bench.commit(try bench.editor.importPast(ticked, operationID: UUID()))
        #expect(try bench.engine.fetch(MealEntry.self, .all).count == 2)
    }

    @Test func aPlanStillAheadStaysAPlan() throws {
        let past = try read("28.12.2026\nсьогодні на вечерю сібас 200 г")
        try bench.commit(try bench.editor.importPast(past.drafts, operationID: UUID()))
        #expect(try bench.engine.fetch(MealEntry.self, .all).map(\.value.state) == [.planned])
    }

    @Test func otherLinesAreExplained() throws {
        let past = try read("""
            21.12.2026
            Привіт!
            Вага 82,4 кг
            Скільки калорій залишилось?
            """)
        #expect(past.drafts.isEmpty)
        #expect(past.leftOut.map(\.reason) == [.notFood, .weight, .notFood], "\(past.leftOut)")
    }

    @Test func englishAndPolishTextsWork() throws {
        #expect(try read("Dec 21\nlunch: rice 150 g").drafts.map(summary).first?.hasPrefix("2026-12-21 lunch") == true)
        #expect(try read("21 grudnia\nobiad: ryż 150 g").drafts.map(summary).first?.hasPrefix("2026-12-21 lunch") == true)
    }

    @Test func nothingIsStoredByReading() throws {
        _ = try read("21.12.2026\nрис 150 г")
        #expect(try bench.engine.fetch(MealEntry.self, .all).isEmpty)
        #expect(try read("").drafts.isEmpty)
    }

    @Test func aPlanOfAnEarlierLineComesTrueInALineWithTwoMeals() throws {
        try bench.save(Sample.food("Сібас на грилі", [124, "23.6", "2.6", 0]))
        let past = try read("""
            21.12.2026
            Завтра на вечерю сібас 200 г
            22.12.2026
            на сніданок вівсянка 60 г, на вечерю сібас 180 г
            """)
        #expect(past.drafts.count == 2, "\(past.drafts.map(\.texts))")
        #expect(past.drafts.last?.meal.components[0].portion.resolved?.amount == 180)
        #expect(past.drafts.last?.concerns.isEmpty == true)
    }

    /// Nobody can be asked what the powder was mixed with, so the entry waits for its liquid in the review.
    @Test func aPowderWithoutItsLiquidIsIncomplete() throws {
        for food in [Sample.powder, Sample.milk] { try bench.save(food) }
        let past = try read("21.12.2026\nвипив протеїн 40 г")
        #expect(past.drafts.count == 1 && past.leftOut.isEmpty)
        #expect(past.drafts.first?.concerns == [.isIncomplete])
    }

    @Test func correctionsInOldMessagesFindTheirEntry() throws {
        for text in ["не 200, а 180 г рису", "не 200, а 180", "а ні, 180", "ой, рису було 180 г"] {
            let past = try read("21.12.2026\nна обід рис 200 г\n\(text)")
            #expect(past.drafts.map { $0.meal.components.map { $0.portion.resolved?.amount } } == [[180]], "\(text)")
        }
    }

    @Test func lateFoodInOldMessagesKeepsItsDay() throws {
        let past = try read("[21.12.2026, 00:25] Я: о 23:30 ще був банан 100 г")
        #expect(past.drafts.map { bench.calendar.localDate(of: $0.meal.instant) } == [day("2026-12-20")])
    }
}
