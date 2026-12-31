import Foundation
import Testing
@testable import TrackerDomain

/// Follow-ups to a review that nobody has confirmed yet.
@Suite struct PendingReviewTests {
    private let fish = FoodSnapshot(
        name: "Риба в томатному соусі", nutrients: NutrientVector(energy: 130, protein: "5.2", fat: "8.1", carbohydrate: "8.3"),
        packaging: Packaging(netWeight: 500), source: FoodSource(kind: .label)
    )

    private func review(_ bench: Workbench, _ components: [MealComponent], isPlan: Bool = false) -> PendingReview {
        PendingReview(meal: Sample.meal(components, at: bench.clock.now, state: .proposed), isPlan: isPlan)
    }

    private func reply(_ bench: Workbench, _ text: String, about review: PendingReview) throws -> ConversationReply {
        ConversationEngine(try ConversationContext.load(
            from: bench.engine, now: bench.clock.now, calendar: bench.calendar, language: .ukrainian,
            selectedDay: bench.calendar.localDate(of: bench.clock.now)
        ).reviewing(review)).reply(to: ConversationMessage(text: text))
    }

    private func revised(_ bench: Workbench, _ text: String, _ review: PendingReview) throws -> PendingReview.Revision? {
        review.revised(by: try reply(bench, text, about: review).change().command)
    }

    /// S03: the pack says 500 g, the person says 200 g. One item, 260 kcal, and the diary is untouched.
    @Test(arguments: ["200 г", "з'їв 200 г", "200 грам", "200g"])
    func anAmountAfterALabelPhotoFillsInTheReview(_ text: String) throws {
        let bench = Workbench()
        let open = review(bench, [MealComponent(food: fish, portion: .unknown(for: fish))])
        guard case .changed(let result) = try revised(bench, text, open) else {
            Issue.record("Expected a changed review")
            return
        }
        #expect(result.meal.components.count == 1)
        #expect(result.meal.totals[.energy].completeValue == 260)
        #expect(result.meal.totals[.protein].completeValue == "10.4")
        #expect(try bench.engine.fetch(MealEntry.self).isEmpty)
    }

    /// A part of the pack uses the printed net weight.
    @Test func halfThePackUsesTheNetWeight() throws {
        let bench = Workbench()
        let open = review(bench, [MealComponent(food: fish, portion: .unknown(for: fish))])
        guard case .changed(let result) = try revised(bench, "половину", open) else {
            Issue.record("Expected a changed review")
            return
        }
        #expect(result.meal.totals[.energy].completeValue == 325)
    }

    @Test func onePartCanBeTakenOutOrAdded() throws {
        let bench = Workbench()
        let sauce = FoodSnapshot(name: "Соус часниковий", nutrients: NutrientVector(energy: 300, protein: nil, fat: nil, carbohydrate: nil))
        let open = review(bench, [
            MealComponent(food: fish, quantity: EnteredQuantity(200, .gram)), MealComponent(food: sauce, quantity: EnteredQuantity(30, .gram)),
        ])
        guard case .changed(let without) = try revised(bench, "без соусу", open) else {
            Issue.record("Expected a changed review")
            return
        }
        #expect(without.meal.components.map(\.food.name) == [fish.name])
        guard case .changed(let more) = try revised(bench, "додай 150 г гречки", without) else {
            Issue.record("Expected a changed review")
            return
        }
        #expect(more.meal.components.count == 2)
    }

    @Test func theDayCanBeCorrected() throws {
        let bench = Workbench()
        let open = review(bench, [MealComponent(food: fish, quantity: EnteredQuantity(200, .gram))])
        guard case .changed(let result) = try revised(bench, "це було вчора", open) else {
            Issue.record("Expected a changed review")
            return
        }
        let today = bench.calendar.localDate(of: bench.clock.now)
        #expect(bench.calendar.localDate(of: result.meal.instant) == today.adding(days: -1))
        #expect(!result.isPlan)
    }

    /// A saved entry with the same food is left alone while its copy is being reviewed.
    @Test func theReviewComesBeforeSavedEntries() throws {
        let bench = Workbench()
        try bench.log([MealComponent(food: fish, quantity: EnteredQuantity(300, .gram))], at: bench.clock.now.addingTimeInterval(-3600))
        let open = review(bench, [MealComponent(food: fish, quantity: EnteredQuantity(200, .gram))])
        guard case .changed(let result) = try revised(bench, "ні, риби було 150 г", open) else {
            Issue.record("Expected a changed review")
            return
        }
        #expect(result.meal.totals[.energy].completeValue == 195)
    }

    @Test func dividingNeedsASavedEntryFirst() throws {
        let bench = Workbench()
        let shake = FoodSnapshot(
            name: "Молоко", basis: .per100ml, nutrients: NutrientVector(energy: 36, protein: "3.4", fat: "0.2", carbohydrate: 5)
        )
        let open = review(bench, [MealComponent(food: shake, quantity: EnteredQuantity(500, .milliliter))])
        #expect(try revised(bench, "половину випив, решту доп’ю завтра", open) == .needsSaving)
    }

    @Test func removingTheLastPartDropsTheReview() throws {
        let bench = Workbench()
        let open = review(bench, [MealComponent(food: fish, quantity: EnteredQuantity(200, .gram))])
        #expect(try revised(bench, "прибери рибу", open) == .dropped)
    }

    // MARK: What the words do

    private func answer(_ bench: Workbench, _ text: String, about reviews: [PendingReview]) throws -> ReviewReply {
        try ConversationContext.load(
            from: bench.engine, now: bench.clock.now, calendar: bench.calendar, language: .ukrainian,
            selectedDay: bench.calendar.localDate(of: bench.clock.now)
        ).reply(to: ConversationMessage(text: text), about: reviews)
    }

    /// "Ці дві грінки вже входили в обід?" "Так" is the answer to that, and must not save the entry.
    @Test(arguments: [
        ("так", ReviewReply.unchanged), ("ні", .unchanged), ("yes", .unchanged), ("так, записуй", .confirm), ("запиши", .confirm), ("ні, не треба", .dismiss),
        ("скасуй", .dismiss),
    ])
    func theQuestionOfTheAssistantIsAnsweredFirst(_ text: String, _ expected: ReviewReply) throws {
        let bench = Workbench()
        var open = review(bench, [MealComponent(food: fish, quantity: EnteredQuantity(200, .gram))])
        open.isAsked = true
        #expect(try answer(bench, text, about: [open]) == expected)
    }

    @Test func agreementWaitsForTheAmount() throws {
        let bench = Workbench()
        let open = review(bench, [MealComponent(food: fish, portion: .unknown(for: fish))])
        #expect(try answer(bench, "так", about: [open]) == .unchanged)
        #expect(try answer(bench, "записуй", about: [open]) == .unchanged)
    }

    @Test func wordsWithoutAPlaceAreNamed() throws {
        let bench = Workbench()
        let open = review(bench, [MealComponent(food: fish, portion: .unknown(for: fish))])
        guard case .changed(let changed, let unused) = try answer(bench, "200 г, решту завтра", about: [open]) else {
            Issue.record("Expected a changed review")
            return
        }
        #expect(changed.meal.components[0].portion.resolved?.amount == 200 && unused == ["решту завтра"])
    }

    /// "На сніданок вівсянка, на вечерю риба" are two reviews, and each finds its own words.
    @Test func withTwoReviewsEachFindsItsOwnWords() throws {
        let bench = Workbench(), rice = Sample.food("Рис", [130, 3, 0, 28])
        let first = review(bench, [MealComponent(food: fish, quantity: EnteredQuantity(200, .gram))])
        let second = review(bench, [MealComponent(food: rice, quantity: EnteredQuantity(200, .gram))])
        guard case .changed(let changed, _) = try answer(bench, "рису було 150 г", about: [first, second]) else {
            Issue.record("Expected a changed review")
            return
        }
        #expect(changed.meal.id == second.meal.id && changed.meal.components[0].portion.resolved?.amount == 150)
    }

    @Test func anotherMealStandsOnItsOwn() throws {
        let bench = Workbench()
        let open = review(bench, [MealComponent(food: fish, quantity: EnteredQuantity(200, .gram))])
        guard case .other(.entries(let entries)) = try answer(bench, "вчора на сніданок була гречка 200 г", about: [open]) else {
            Issue.record("Expected another entry")
            return
        }
        #expect(entries[0].meal.slot == .breakfast)
    }

    @Test(arguments: ["так", "Так, записуй", "ок", "все вірно", "yes, save it", "Tak, zapisz"])
    func plainAgreementConfirms(_ text: String) { #expect(ReviewAnswer(text) == .confirm) }

    @Test(arguments: ["ні", "ні, не треба", "скасуй", "cancel please"])
    func plainRefusalDismisses(_ text: String) { #expect(ReviewAnswer(text) == .dismiss) }

    /// Anything with an amount, a food or a condition is read as a message.
    @Test(arguments: ["так, але 150 г", "ні, 150 г", "запиши каву", "ок, а ще хліб", "", "не так", "добре просмажена курка"])
    func anythingElseIsNotAnAnswer(_ text: String) { #expect(ReviewAnswer(text) == nil) }
}
