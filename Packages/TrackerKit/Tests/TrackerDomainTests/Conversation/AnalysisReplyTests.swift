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

    /// The borscht in the diary has values of its own, and the photo is only about its amount.
    @Test func anEstimateReplacesNoKnownFood() throws {
        let own = Sample.food("Борщ домашній", [48, "2.1", "2.2", "4.9"])
        try bench.log([MealComponent(food: own, quantity: EnteredQuantity(300, .gram))], at: at("2026-12-21", "13:00"))
        let soup = AssistantFixture.candidate(name: "Борщ") {
            $0.facts = []
            $0.portion = .init(value: 250, unit: .g, source: .user)
        }
        guard case .food(let reply, _) = try answer([soup], mode: .correction, saying: "борщу було 250 г") else {
            Issue.record("No answer")
            return
        }
        try bench.confirm(reply)
        #expect(try bench.energy(.day, "2026-12-21") == 120)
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

/// A plate photo shows how much was served. How much of it was eaten is for the person to say, and the picture helps to say it.
@Suite struct SeenAmountTests {
    private let bench = Workbench(now: at("2026-12-21", "13:00"))
    private var meal: MealEntry { Sample.meal([], at: bench.clock.now, state: .proposed) }

    private func context() throws -> ConversationContext {
        try .load(
            from: bench.engine, now: bench.clock.now, calendar: bench.calendar, language: .ukrainian,
            selectedDay: bench.calendar.localDate(of: bench.clock.now)
        )
    }

    private func served(_ id: String, _ name: String, low: Rational, _ grams: Rational, high: Rational) -> FoodDraft.Candidate {
        AssistantFixture.candidate(id, name: name) {
            $0.facts = []
            $0.portion = .init(low: low, value: grams, high: high, unit: .g, source: .visualEstimate)
            $0.portionMeaning = .served
        }
    }

    private func review(_ candidates: FoodDraft.Candidate...) throws -> EntryProposal {
        try #require(try context().reply(to: try AssistantFixture.proposals(candidates), mode: .log, meal: meal).entry)
    }

    private func answered(_ entry: EntryProposal, _ text: String) throws -> MealEntry? {
        let review = PendingReview(meal: entry.meal, isPlan: entry.isPlan)
        guard case .changed(let changed, _) = try context().reply(to: ConversationMessage(text: text), about: [review]) else { return nil }
        return changed.meal
    }

    @Test func whatThePictureShowsIsOfferedAndNotCounted() throws {
        let rice = try review(served("c1", "Рис", low: 110, 150, high: 210)).meal.components[0]
        #expect(rice.portion.problem == .missing(.amount) && rice.contribution == nil)
        #expect(rice.portion.offer == EnteredQuantity(150, .gram, low: 110, high: 210))
        #expect(rice.portion.evidence.source == .visualEstimate)
    }

    @Test(arguments: [
        ("усе", Rational(150)), ("з'їв усе", 150), ("половину", 75), ("третину", 50), ("all of it", 150), ("I ate half", 75), ("120 г", 120),
    ])
    func aShortAnswerIsEnough(_ text: String, _ grams: Rational) throws {
        let entry = try review(served("c1", "Рис", low: 110, 150, high: 210))
        let rice = try #require(try answered(entry, text)).components[0]
        #expect(rice.portion.resolved?.amount == grams)
        // A part of an estimate is still an estimate, and a weight from the person is none.
        #expect(rice.portion.resolved?.low == (text == "120 г" ? nil : 110 * grams / 150))
        #expect(rice.portion.evidence.source == (text == "120 г" ? .user : .visualEstimate))
    }

    @Test func oneAnswerHoldsForTheWholePlate() throws {
        let entry = try review(
            served("c1", "Рис", low: 110, 150, high: 210), served("c2", "Сібас", low: 150, 180, high: 220), served("c3", "Помідор", low: 60, 80, high: 100)
        )
        #expect(try answered(entry, "усе")?.components.map { $0.portion.resolved?.amount } == [150, 180, 80])
        #expect(try answered(entry, "половину")?.components.map { $0.portion.resolved?.amount } == [75, 90, 40])
        #expect(try answered(entry, "рису 100 г")?.components.map { $0.portion.resolved?.amount } == [100, nil, nil])
    }

    /// Saved without an answer, the entry still knows what the picture showed.
    @Test func theAnswerCanComeAfterSaving() throws {
        let entry = try review(served("c1", "Рис", low: 110, 150, high: 210))
        try bench.commit(try bench.editor.add(entry.meal, as: .consumed))
        #expect(try bench.energy(.day, "2026-12-21") == nil)
        let stored = try #require(try bench.engine.find(MealEntry.self, entry.meal.id)?.value)
        let read = try JSONDecoder().decode(MealEntry.self, from: try JSONEncoder().encode(stored))
        #expect(read == stored && read.components[0].portion.offer?.value == 150)
        let context = try ConversationContext.load(
            from: bench.engine, now: bench.clock.now, calendar: bench.calendar, language: .ukrainian,
            selectedDay: day("2026-12-21"), focusedMealID: stored.id
        )
        try bench.confirm(ConversationEngine(context).reply(to: ConversationMessage(text: "половину")))
        #expect(try bench.engine.find(MealEntry.self, stored.id)?.value.components[0].portion.resolved?.amount == 75)
    }

    /// The size of a pack is a fact about the pack. The question about it has answers of its own.
    @Test func aPackOffersNothing() throws {
        let entry = try review(AssistantFixture.candidate {
            $0.role = .packagedProduct
            $0.portion = .init(value: 500, unit: .g, source: .label)
            $0.portionMeaning = .packageNet
        })
        #expect(entry.meal.components[0].portion.problem == .missing(.amount) && entry.meal.components[0].portion.offer == nil)
        #expect(entry.meal.components[0].food.packaging.netWeight == 500)
    }

    @Test(arguments: [(Rational(150), Rational(200), Rational(260), true), (70, 90, 110, false)])
    func aPlanStaysUnlessThePictureContradictsIt(low: Rational, grams: Rational, high: Rational, fits: Bool) throws {
        let bass = Sample.food("Сібас на грилі", [124, "23.6", "2.6", 0])
        try bench.log([MealComponent(food: bass, quantity: EnteredQuantity(180, .gram))], at: bench.clock.now, state: .planned)
        let fish = try review(served("c1", "Сібас", low: low, grams, high: high)).meal.components[0]
        #expect(fish.food.name == bass.name)
        #expect(fish.portion.resolved?.amount == (fits ? 180 : nil) && fish.portion.offer?.value == (fits ? nil : 90))
    }

    /// The model names the whole plate, and the plan is called the same.
    @Test func aPlateNamedLikeThePlanKeepsItsParts() throws {
        let salmon = Sample.food("Лосось запечений", [206, 22, 12, 0]), potato = Sample.food("Картопля варена", [86, 2, 0, 20])
        var plan = Sample.meal([
            MealComponent(food: salmon, quantity: EnteredQuantity(170, .gram)), MealComponent(food: potato, quantity: EnteredQuantity(250, .gram)),
        ], at: bench.clock.now, state: .planned)
        plan.title = "Лосось із картоплею"
        try bench.commit(try bench.editor.add(plan, as: .planned))
        let entry = try review(served("c1", "Лосось з картоплею", low: 350, 420, high: 500))
        #expect(entry.plan?.id == plan.id && entry.leftOut.isEmpty)
        #expect(entry.meal.components.map { $0.portion.resolved?.amount } == [170, 250])
    }

    // MARK: Dishes

    /// Nobody saved a borscht. Its usual ingredients give calories with a range, and the question stays how much was eaten.
    @Test func aCookedDishIsEstimated() throws {
        let entry = try review(served("c1", "Борщ", low: 250, 300, high: 350)), soup = entry.meal.components[0]
        #expect(soup.food.source.kind == .estimate && entry.items[0].origin == nil && !soup.assumptions.isEmpty)
        #expect(soup.portion.problem == .missing(.amount) && soup.portion.offer?.value == 300 && soup.contribution == nil)
        let whole = try #require(try answered(entry, "усе")).components[0], half = try #require(try answered(entry, "половину")).components[0]
        let energy = try #require(whole.contribution?[.energy]?.value)
        #expect(energy >= 60 && energy <= 300)
        #expect(half.contribution?[.energy]?.value == energy / 2)
        let range = try #require(whole.contributionRange)
        #expect(range.low[.energy]!.value < energy && range.high[.energy]!.value > energy)
    }

    /// The label of a packaged soup is asked for, and not guessed.
    @Test func aPackIsNotEstimated() throws {
        let entry = try review(AssistantFixture.candidate(name: "Борщ") {
            $0.role = .packagedProduct
            $0.facts = []
            $0.portion = .init(value: 500, unit: .g, source: .label)
            $0.portionMeaning = .packageNet
        })
        #expect(entry.meal.components[0].food.nutrients.isEmpty)
    }

    /// "Кхмерська страва" is in no book of recipes.
    @Test func anUnknownDishStaysUnknown() throws {
        let entry = try review(served("c1", "Кхмерська страва", low: 250, 300, high: 350))
        #expect(entry.meal.components[0].food.nutrients.isEmpty && entry.meal.components[0].portion.offer?.value == 300)
    }

    // MARK: One question at a time

    @Test func theLargestUnknownIsAskedFirst() throws {
        let rice = Sample.food("Рис", [130, 3, 0, 28]), oil = Sample.food("Олія", [899, 0, 100, 0]), tea = Sample.food("Чай", [0, 0, 0, 0])
        func open(_ food: FoodSnapshot) -> MealComponent { MealComponent(food: food, portion: .unknown(for: food)) }
        let known = MealComponent(food: oil, quantity: EnteredQuantity(10, .gram))
        #expect(Sample.meal([open(tea), open(rice), open(oil)], at: bench.clock.now).askedFirst.map { [$0] }?.count == 1)
        let meal = Sample.meal([open(tea), known, open(rice)], at: bench.clock.now)
        #expect(meal.askedFirst == meal.components[2].id)
        let equal = Sample.meal([open(rice), open(rice)], at: bench.clock.now)
        #expect(equal.askedFirst == equal.components[0].id)
        #expect(Sample.meal([known], at: bench.clock.now).askedFirst == nil)
    }

    /// 300 g of rice outweigh a slice of cheese, although cheese has more calories in 100 g.
    @Test func whatIsOnThePlateDecidesHowMuchIsAtStake() throws {
        let cheese = Sample.food("Сир твердий", [380, 25, 30, 1]), rice = Sample.food("Рис", [130, 3, 0, 28])
        try bench.save(cheese)
        try bench.save(rice)
        let entry = try review(served("c1", "Сир твердий", low: 15, 20, high: 30), served("c2", "Рис", low: 250, 300, high: 350))
        #expect(entry.meal.askedFirst == entry.meal.components[1].id)
    }

    // MARK: Evidence

    @Test func quotesStayWithTheFood() throws {
        let proposals = try AssistantFixture.proposals([served("c1", "Рис", low: 110, 150, high: 210)])
        let entry = try #require(try context().reply(to: proposals, mode: .log, meal: meal).entry)
        #expect(entry.items[0].evidence == [.init(inputID: "img-1", text: "Ryba po grecku")])
    }

    private func dish(_ name: String, quotes: [String]) throws -> MenuDish {
        let candidate = AssistantFixture.candidate(name: name) {
            $0.role = .menuOption
            $0.availability = .available
            $0.portionMeaning = .served
            $0.portion = .init(value: 350, unit: .g, source: .menu)
            $0.facts = []
            $0.observations = quotes.map { .init(inputID: "img-1", evidence: $0) }
        }
        let proposals = try AssistantFixture.proposals([candidate], .menu)
        guard case .dishes(let dishes, _) = try context().reply(to: proposals, mode: .menu, meal: meal) else { throw CocoaError(.coderInvalidValue) }
        return dishes[0]
    }

    /// "Страва від шефа" says nothing about nuts, and the line under it does.
    @Test func theIngredientsOnTheMenuCount() throws {
        let chef = try dish("Страва від шефа", quotes: ["Страва від шефа", "350 г", "курка, рис, арахіс"])
        #expect(chef.details == "курка, рис, арахіс")
        #expect(try DishEstimator().estimate(chef).get().components.isEmpty == false)
        var request = OrderRequest(targets: [.energy: GoalTarget(.atMost, 2000)], eaten: NutrientTotals())
        request.preferences.exclusions = ["горіхи"]
        #expect(MenuRanker().advise([chef], for: request).setAside.map(\.reason) == [.excluded("горіхи")])
    }

    /// A weight inside the list hides none of the ingredients.
    @Test func anIngredientWithAWeightCountsToo() throws {
        let salad = try dish("Салат", quotes: ["Салат 250 г 189 ₴", "томати, арахіс 5 г, 2 соуси"])
        #expect(salad.details == "томати, арахіс 5 г, 2 соуси")
        var request = OrderRequest(targets: [.energy: GoalTarget(.atMost, 2000)], eaten: NutrientTotals())
        request.preferences.exclusions = ["горіхи"]
        #expect(MenuRanker().advise([salad], for: request).setAside.map(\.reason) == [.excluded("горіхи")])
    }

    /// Two remarks are no list of ingredients without dairy.
    @Test func otherQuotesAreNoIngredients() throws {
        #expect(try dish("Курка", quotes: ["КУРКА", "Курка 350 г, 239 ₴"]).details == nil)
        #expect(try dish("Курка", quotes: ["Новинка, хіт продажу"]).dairy.status == .unknown)
    }
}
