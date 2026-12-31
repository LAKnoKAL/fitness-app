import Foundation
import Testing
@testable import TrackerDomain

@Suite struct AnalysisReplyTests {
    private let meal = Sample.meal([], at: at("2026-12-21", "13:00"), state: .proposed)
    private let provenance = AnalysisProvenance(requestID: UUID(), provider: .openAIResponses, model: "vision-test")

    private func context(_ foods: [FoodSnapshot] = []) throws -> ConversationContext {
        let bench = Workbench()
        if !foods.isEmpty { try bench.engine.apply(try #require(try bench.editor.keep(foods, operationID: UUID()))) }
        return try .load(
            from: bench.engine, now: bench.clock.now, calendar: bench.calendar, language: .ukrainian, selectedDay: day("2026-12-21")
        )
    }

    private func plate(_ name: String, grams: Rational) -> FoodDraft.Candidate {
        AssistantFixture.candidate(name: name) {
            $0.facts = []
            $0.portion = .init(low: grams - 40, value: grams, high: grams + 60, unit: .g, source: .visualEstimate)
        }
    }

    /// The model names the food and its size. What is in it comes from the table on this phone.
    @Test func aPlateGetsItsCompositionOnThePhone() throws {
        let proposals = try AssistantFixture.proposals([plate("Рис", grams: 150)])
        guard let proposal = try context().reply(to: proposals, mode: .log, meal: meal, provenance: provenance).entry else {
            Issue.record("No entry")
            return
        }
        let rice = try #require(proposal.meal.components.first)
        #expect(rice.food.source.identifier != nil)
        #expect(rice.portion.entered.low == 110)
        #expect(rice.portion.entered.high == 210)
        #expect(proposal.meal.totals[.energy].completeValue != nil)
        #expect(proposal.items[0].origin == .reference && proposal.items[0].assumptions == [.genericFood])
        #expect(proposal.meal.origin.kind == .cloudAnalysis && proposal.meal.origin.model == "vision-test")
        #expect(proposal.meal.state == .proposed)
    }

    @Test func ownFoodsComeBeforeTheTable() throws {
        let own = Sample.food("Рис", [111, 2, 1, 23])
        let proposals = try AssistantFixture.proposals([plate("Рис", grams: 100)])
        guard let proposal = try context([own]).reply(to: proposals, mode: .log, meal: meal).entry else {
            Issue.record("No entry")
            return
        }
        #expect(proposal.meal.totals[.energy].completeValue == 111)
        #expect(proposal.meal.components[0].link != nil)
        #expect(proposal.meal.origin.kind == meal.origin.kind, "Without a cloud provider nothing claims one")
    }

    @Test func foodNobodyKnowsStaysUnknown() throws {
        let proposals = try AssistantFixture.proposals([plate("Кхмерська страва", grams: 300)])
        guard let proposal = try context().reply(to: proposals, mode: .log, meal: meal).entry else {
            Issue.record("No entry")
            return
        }
        #expect(proposal.meal.totals[.energy].completeValue == nil)
        #expect(proposal.items[0].origin == nil)
    }

    /// Values that are printed on the pack stay as printed.
    @Test func aReadLabelIsKept() throws {
        let proposals = try AssistantFixture.proposals([AssistantFixture.candidate()])
        guard let proposal = try context([Sample.food("Риба в томатному соусі", [99, 1, 1, 1])])
            .reply(to: proposals, mode: .log, meal: meal).entry else {
            Issue.record("No entry")
            return
        }
        #expect(proposal.meal.totals[.energy].completeValue == 260)
    }

    @Test func aMenuBecomesDishesForTheRanking() throws {
        let proposals = try AssistantFixture.proposals([
            AssistantFixture.candidate("c1", name: "Скляна курка") {
                $0.role = .menuOption
                $0.availability = .available
                $0.portionMeaning = .served
                $0.portion = .init(value: 350, unit: .g, source: .menu)
                $0.facts = []
                $0.price = 239
                $0.currency = "₴"
            },
            AssistantFixture.candidate("c2", name: "Борщ зі сметаною") {
                $0.role = .menuOption
                $0.availability = .soldOut
                $0.portionMeaning = .served
                $0.portion = .init(value: 350, unit: .g, source: .menu)
                $0.facts = []
                $0.price = 145
                $0.currency = "UAH"
            },
        ], .menu)
        guard case .dishes(let dishes, _) = try context().reply(to: proposals, mode: .menu, meal: meal) else {
            Issue.record("No dishes")
            return
        }
        #expect(dishes.map(\.name) == ["Скляна курка", "Борщ зі сметаною"])
        #expect(dishes[0].price == MenuPrice(239, .uah) && dishes[0].portion == MenuPortion([350], .gram))
        #expect(dishes.map(\.availability) == [.available, .soldOut])
        #expect(dishes[1].dairy.status == .explicit)
    }

    @Test func anEmptyAnswerIsNothing() throws {
        #expect(try context().reply(to: DraftProposals(), mode: .log, meal: meal) == .nothing)
    }
}

/// An answer from outside goes through the same rules as words: eaten and planned food stay apart, a plan comes true once, and
/// food of the same day is asked about.
@Suite struct AnalysedFoodTests {
    private let bench = Workbench(now: at("2026-12-21", "19:40"))
    private let bass = Sample.food("Сібас на грилі", [124, "23.6", "2.6", 0])
    private let bread = Sample.food("Хліб житній", [250, 8, 3, 48], packaging: Packaging(pieceWeight: 30))

    private func plate(
        _ id: String, _ name: String, grams: Rational, low: Rational? = nil, high: Rational? = nil, isPlanned: Bool = false
    ) -> FoodDraft.Candidate {
        AssistantFixture.candidate(id, name: name) {
            $0.facts = []
            $0.portion = .init(low: low ?? grams - 20, value: grams, high: high ?? grams + 20, unit: .g, source: .visualEstimate)
            $0.portionMeaning = isPlanned ? .planned : .consumed
        }
    }

    private func answer(
        _ candidates: [FoodDraft.Candidate], mode: AssistantMode = .log, saying words: String = "", question: String? = nil
    ) throws -> AnalysisReply {
        try ConversationContext.load(
            from: bench.engine, now: bench.clock.now, calendar: bench.calendar, language: .ukrainian,
            selectedDay: bench.calendar.localDate(of: bench.clock.now)
        ).reply(
            to: try AssistantFixture.proposals(candidates, mode, note: words.isEmpty ? nil : words, question: question), mode: mode,
            meal: Sample.meal([], at: bench.clock.now, slot: .dinner, state: .proposed),
            message: ConversationMessage(text: words, mode: mode)
        )
    }

    private func entries(_ reply: AnalysisReply) throws -> [EntryProposal] {
        guard case .food(.entries(let entries), _) = reply else { throw ConversationReply.Unexpected(description: "Expected entries, got \(reply)") }
        return entries
    }

    /// Saves an entry the way the review does.
    private func save(_ entry: EntryProposal) throws {
        guard let plan = entry.plan else {
            try bench.commit(try bench.editor.add(entry.meal, as: entry.isPlan ? .planned : .consumed))
            return
        }
        var meal = entry.meal
        try meal.transition(to: .consumed, at: bench.clock.now)
        try bench.commit(try bench.editor.replace(meal, expecting: plan.revision, action: .confirmPlan))
    }

    @Test func eatenAndPlannedFoodBecomeTwoEntries() throws {
        bench.clock.now = at("2026-12-21", "14:00")
        let found = try entries(try answer(
            [plate("c1", "Рис", grams: 150), plate("c2", "Курка", grams: 200, isPlanned: true)], saying: "рис з'їв, курку залишив на вечерю"
        ))
        #expect(found.map(\.isPlan) == [false, true])
        #expect(found.map { $0.meal.components.count } == [1, 1])
        #expect(found[1].meal.slot == .dinner && kyiv.localDate(of: found[1].meal.instant) == day("2026-12-21"))
        #expect(Set(found.map(\.id)).count == 2)
        for entry in found { try save(entry) }
        #expect(try bench.energy(.day, "2026-12-21") == found[0].meal.totals[.energy].known, "What is planned is not counted")
    }

    /// "A later plate photo updates that plan. Ask if the two slices of bread are the same as lunch before counting twice."
    @Test func aPlateWithThePlannedFishConfirmsThePlan() throws {
        try bench.save(bread)
        try bench.log([MealComponent(food: bread, quantity: EnteredQuantity(2, .slice))], at: at("2026-12-21", "13:00"))
        let plan = try bench.log([MealComponent(food: bass, quantity: EnteredQuantity(180, .gram))], at: at("2026-12-21", "19:00"), slot: .dinner, state: .planned)
        let entry = try #require(try entries(try answer([
            plate("c1", "Сібас", grams: 200, low: 150, high: 260), plate("c2", "Хліб", grams: 55, low: 40, high: 70),
        ])).first)
        #expect(entry.plan?.id == plan.id && !entry.isPlan)
        // The weighed amount is within what the picture suggests, so it stays.
        #expect(entry.meal.components.map { $0.portion.resolved?.amount } == [180, 55])
        #expect(entry.possibleRepeats.map(\.componentID) == [entry.meal.components[1].id])
        try save(entry)
        #expect(try bench.engine.fetch(MealEntry.self).filter { $0.value.state == .planned }.isEmpty)
        #expect(try bench.engine.fetch(MealEntry.self).count == 2)
    }

    @Test func aPictureThatContradictsThePlanWins() throws {
        try bench.log([MealComponent(food: bass, quantity: EnteredQuantity(180, .gram))], at: at("2026-12-21", "19:00"), slot: .dinner, state: .planned)
        let entry = try #require(try entries(try answer([plate("c1", "Сібас", grams: 90, low: 70, high: 110)])).first)
        #expect(entry.meal.components.map { $0.portion.resolved?.amount } == [90])
        #expect(entry.meal.components[0].food.name == bass.name)
    }

    @Test func plannedFoodThatIsNotOnThePlateIsLeftOut() throws {
        let rice = Sample.food("Рис", [130, "2.7", "0.3", 28])
        try bench.log(
            [MealComponent(food: bass, quantity: EnteredQuantity(180, .gram)), MealComponent(food: rice, quantity: EnteredQuantity(150, .gram))],
            at: at("2026-12-21", "19:00"), slot: .dinner, state: .planned
        )
        let entry = try #require(try entries(try answer([plate("c1", "Сібас", grams: 180)])).first)
        #expect(entry.meal.components.map(\.food.name) == [bass.name] && entry.leftOut.map(\.food.name) == ["Рис"])
    }

    @Test func foodThatIsPlannedAlreadyIsNotPlannedAgain() throws {
        bench.clock.now = at("2026-12-21", "14:00")
        try bench.log([MealComponent(food: bass, quantity: EnteredQuantity(180, .gram))], at: at("2026-12-21", "19:00"), slot: .dinner, state: .planned)
        let found = try entries(try answer([plate("c1", "Рис", grams: 150), plate("c2", "Сібас", grams: 180, isPlanned: true)]))
        #expect(found.map(\.isPlan) == [false])
    }

    @Test func theWordsWithThePictureSayWhen() throws {
        let entry = try #require(try entries(try answer([plate("c1", "Рис", grams: 150)], saying: "вчора на обід")).first)
        #expect(kyiv.localDate(of: entry.meal.instant) == day("2026-12-20") && entry.meal.slot == .lunch)
        let later = try #require(try entries(try answer([plate("c1", "Рис", grams: 150, isPlanned: true)], saying: "це на завтра")).first)
        #expect(later.isPlan && kyiv.localDate(of: later.meal.instant) == day("2026-12-22"))
    }

    // MARK: Corrections

    private var carton: FoodDraft.Candidate {
        AssistantFixture.candidate(name: "Молоко 0,2%") {
            $0.role = .packagedProduct
            $0.facts = [.init(basisValue: 100, basisUnit: .ml, values: [AssistantFixture.fact("energy", 36, .kcal)])]
            $0.portion = .init(value: 500, unit: .ml, source: .user)
        }
    }

    /// The day holds one milk before and after.
    @Test func aCorrectionWithAPictureChangesTheEntry() throws {
        let milk = Sample.food("Молоко", [60, 3, "3.2", "4.7"], basis: .per100ml)
        let meal = try bench.log([MealComponent(food: milk, quantity: EnteredQuantity(500, .milliliter))], at: at("2026-12-21", "08:30"), slot: .breakfast)
        guard case .food(let reply, let notes) = try answer([carton], mode: .correction, saying: "молоко було 0,2%, 500 мл") else {
            Issue.record("No answer")
            return
        }
        #expect(notes.concerns.isEmpty)
        try bench.confirm(reply)
        #expect(try bench.energy(.day, "2026-12-21") == 180)
        #expect(try bench.engine.fetch(MealEntry.self).map(\.id) == [meal.id])
    }

    @Test func aCorrectionOfNothingBecomesANewEntryAndSaysSo() throws {
        guard case .food(.entries(let entries), let notes) = try answer([carton], mode: .correction, saying: "молоко було 0,2%, 500 мл") else {
            Issue.record("No entry")
            return
        }
        #expect(entries.count == 1 && notes.concerns.map(\.kind) == [.nothingToCorrect])
    }

    // MARK: What the answer says about itself

    @Test func theQuestionAndTheRemarksArePassedOn() throws {
        guard case .food(_, let notes) = try answer([plate("c1", "Рис", grams: 150)], question: "Ця грінка вже входила в обід?") else {
            Issue.record("No entry")
            return
        }
        #expect(notes.question == "Ця грінка вже входила в обід?")
        #expect(notes.concerns.isEmpty)
    }

    /// 130 kcal next to 1900 kJ, and an amount the person never said.
    @Test func whatDoesNotAddUpIsPassedOn() throws {
        let bar = AssistantFixture.candidate(name: "Батончик") {
            $0.facts = [.init(basisValue: 100, basisUnit: .g, values: [AssistantFixture.fact("energy", 130, .kcal), AssistantFixture.fact("energy", 1900, .kJ)])]
            $0.portion = .init(value: 60, unit: .g, source: .user)
        }
        guard case .food(_, let notes) = try answer([bar], saying: "з'їв батончик 40 г") else {
            Issue.record("No entry")
            return
        }
        #expect(notes.concerns.contains { if case .label(.energyUnitsDisagree) = $0.kind { true } else { false } }, "\(notes.concerns)")
        #expect(notes.concerns.contains { $0.kind == .answer(.amountNotInNote) })
        #expect(notes.concerns.allSatisfy { $0.food == nil }, "One food needs no name")
    }

    /// Codes that only say how an answer was cleaned are no news for the person: the app asks for the amount anyway.
    @Test func howTheAnswerWasCleanedIsNotShown() {
        let codes = FoodDraftIssue.Code.allCases.filter { !$0.isFatal }
        let shown = codes.filter { code in
            !AnalysisNotes(DraftProposals(issues: [FoodDraftIssue(code)]), nil).concerns.isEmpty
        }
        #expect(Set(codes).subtracting(shown) == [.narrowedToLabel, .priceAsWeight, .notStated, .zeroAmount])
    }

    @Test func aPriceWithoutACurrencyIsShownAsUnclear() throws {
        let dish = AssistantFixture.candidate(name: "Скляна курка") {
            $0.role = .menuOption
            $0.availability = .available
            $0.portionMeaning = .served
            $0.portion = .init(value: 350, unit: .g, source: .menu)
            $0.facts = []
            $0.price = 239
        }
        guard case .dishes(let dishes, _) = try answer([dish], mode: .menu) else {
            Issue.record("No dishes")
            return
        }
        #expect(dishes[0].price == nil && dishes[0].unclearNumbers == [239])
    }
}

extension AnalysisReply {
    /// The entry of an answer that has only one.
    var entry: EntryProposal? {
        guard case .food(.entries(let entries), _) = self, entries.count == 1 else { return nil }
        return entries[0]
    }
}
