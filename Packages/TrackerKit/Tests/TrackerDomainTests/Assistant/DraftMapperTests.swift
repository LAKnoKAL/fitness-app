import Foundation
import Testing
@testable import TrackerDomain

@Suite struct DraftMapperTests {
    private typealias Fix = AssistantFixture

    /// A pack with a label and nothing said about eating.
    private func pack(_ change: (inout FoodDraft.Candidate) -> Void = { _ in }) -> FoodDraft.Candidate {
        Fix.candidate {
            $0.role = .packagedProduct
            $0.portion = .init(value: 500, unit: .g, source: .label, state: .asSold)
            $0.portionMeaning = .packageNet
            $0.packageNetGrams = 500
            change(&$0)
        }
    }

    private func energy(_ proposals: DraftProposals) -> Rational? {
        var totals = NutrientTotals()
        for component in proposals.eaten { totals.add(component.contribution) }
        return totals[.energy].completeValue
    }

    // MARK: The supplied example, S03

    @Test func examplePackIsNotEatenAndAsksOneQuestion() throws {
        let draft = try FoodDraft(json: Fixture.data("example-draft.json"))
        let review = FoodDraftValidator.review(
            draft, for: Fix.expectation(.label, inputs: ["front", "back"], id: "test-pair")
        )
        #expect(review.warnings.isEmpty)
        let proposals = DraftMapper.proposals(from: try #require(review.accepted))
        #expect(proposals.items.count == 1, "Front and back are one product")
        let item = proposals.items[0]
        #expect(item.food.packaging.netWeight == 500)
        #expect(item.food.source.kind == .label)
        #expect(item.component?.portion.resolved == nil && item.component?.contribution == nil)
        #expect(item.missing == .amount)
        #expect(proposals.question == .missing(proposalID: item.id, .amount))
        #expect(proposals.assistantQuestion == nil, "The app already asks for the amount")
        #expect(item.offer?.quantity == EnteredQuantity(500, .gram, state: .asSold) && item.offer?.meaning == .packageNet)

        // The person answers 200 g. Expected values are acceptance case N01.
        let expected = try #require(try Acceptance.load().nutrition.first { $0.id == "N01" }).expected
        var component = try #require(item.component)
        component.setPortion(EnteredQuantity(200, .gram))
        #expect([NutrientID.energy, .protein, .fat, .carbohydrate].map { component.contribution?[$0]?.value } == expected)
        var answered = proposals
        answered.items[0].component = component
        #expect(answered.question == nil)
    }

    /// The note can come with the pictures instead of after them.
    @Test func quantityFromTheNoteIsCountedOnce() throws {
        let proposals = try Fix.proposals([pack {
            $0.portion = .init(value: 200, unit: .g, source: .user)
            $0.portionMeaning = .consumed
        }], .label, note: "з'їв 200 г")
        #expect(energy(proposals) == 260)
        #expect(proposals.eaten.count == 1 && proposals.eaten[0].portion.evidence.source == .user)
        #expect(proposals.question == nil)
    }

    // MARK: A pack is never eaten by itself

    @Test(arguments: AssistantMode.allCases) func packWeightAloneIsNeverIntake(_ mode: AssistantMode) throws {
        for note in [nil, "рибка", "купив рибу"] {
            let proposals = try Fix.proposals([pack()], mode, note: note)
            #expect(proposals.eaten.allSatisfy { $0.contribution == nil })
            #expect(energy(proposals) == nil)
        }
    }

    /// Models like to write 1, or to call the printed weight consumed. Neither is evidence.
    @Test func wholePackNeedsTheWordsOfThePerson() throws {
        func whole(_ note: String?) throws -> DraftProposals { try Fix.proposals([pack { $0.consumedFraction = 1 }], note: note) }
        func claimed(_ note: String?, _ mode: AssistantMode = .log) throws -> DraftProposals {
            try Fix.proposals([pack { $0.portionMeaning = .consumed }], mode, note: note)
        }
        for silent in [
            nil, "риба", "з'їв трохи риби, це все", "з'їв не всю рибу", "майже все", "not all of it", "almost all", "prawie całą rybę",
        ] {
            #expect(try energy(whole(silent)) == nil)
            #expect(try whole(silent).items[0].missing == .amount)
            #expect(try whole(silent).issues.contains(FoodDraftIssue(.notStated, "c1")))
            #expect(try energy(claimed(silent)) == nil)
        }
        for stated in ["з'їв усю рибу", "ate the whole pack", "zjadłem całą rybę", "з'їв 500 г", "з'їв 0,5 кг риби"] {
            #expect(try energy(whole(stated)) == 650, "\(stated)")
            #expect(try energy(claimed(stated)) == 650, "\(stated)")
        }
        // Scanning a label is not logging, whatever source the answer names.
        let guess = Fix.candidate { $0.portion = .init(low: 100, value: 200, high: 300, unit: .g, source: .visualEstimate) }
        #expect(try energy(Fix.proposals([guess], .label)) == nil)
        #expect(try energy(Fix.proposals([guess], .log)) == 260)
    }

    // MARK: Fractions

    @Test(arguments: [
        ("з'їв дві третини", "0.6667", Rational(2, 3)), ("2 третини пачки", "0.67", Rational(2, 3)),
        ("2/3 упаковки", "0.6666", Rational(2, 3)), ("⅔ пачки", "0.66667", Rational(2, 3)),
        ("з'їв 2 з 3", "0.6667", Rational(2, 3)), ("два з трьох млинців", "0.67", Rational(2, 3)),
        ("2 млинці, по 3 в упаковці", "0.6667", Rational(2, 3)), ("two thirds of it", "0.667", Rational(2, 3)),
        ("dwie trzecie", "0.67", Rational(2, 3)), ("третину", "0.33", Rational(1, 3)), ("одну шосту, 1/6", "0.17", Rational(1, 6)),
        ("200 г з 300 г", "0.6667", Rational(2, 3)), ("половину", "0.5", Rational(1, 2)), ("чверть", "0.25", Rational(1, 4)),
        ("60% порції", "0.6", Rational(3, 5)),
    ] as [(String, Rational, Rational)])
    func statedFractionIsExact(_ note: String, _ decimal: Rational, _ exact: Rational) throws {
        let proposals = try Fix.proposals([pack { $0.consumedFraction = decimal }], note: note)
        #expect(proposals.eaten.first?.portion.entered.fraction == exact)
        #expect(energy(proposals) == 650 * exact)
        #expect(proposals.issues.isEmpty)
    }

    /// 0.6666 does not become two thirds unless somebody said so.
    @Test(arguments: [
        ("більше половини", "0.6666"), ("половину", "0.6667"), ("з'їв майже все", "0.9"), ("дві третини", "0.7"),
        ("купив 0,5 кг риби", "0.5"), ("0,25 л соусу", "0.25"),
    ] as [(String, Rational)])
    func unstatedDecimalStaysADecimal(_ note: String, _ decimal: Rational) throws {
        let proposals = try Fix.proposals([pack { $0.consumedFraction = decimal }], note: note)
        #expect(proposals.eaten.first?.portion.entered.fraction == decimal)
        #expect(proposals.issues.map(\.code) == [.fractionNotInNote])
    }

    /// A part of a pack needs somebody who said something about how much.
    @Test(arguments: [nil, "риба", "рибка на обід", "fish for lunch", "obiad"])
    func fractionNobodyTalkedAboutIsNotUsed(_ note: String?) throws {
        for decimal: Rational in ["0.5", "0.99"] {
            let proposals = try Fix.proposals([pack { $0.consumedFraction = decimal }], note: note)
            #expect(proposals.eaten.first?.contribution == nil)
            #expect(proposals.issues.map(\.code) == [.notStated])
            #expect(proposals.items[0].missing == .amount)
        }
        // Vague words are enough to take the assistant's reading, with a warning.
        for vague in ["з'їв трохи", "решту залишив", "ate some of it", "zjadłem kawałek", "з'їв не все"] {
            let proposals = try Fix.proposals([pack { $0.consumedFraction = "0.3" }], note: vague)
            #expect(energy(proposals) == 195 && proposals.issues.map(\.code) == [.fractionNotInNote], "\(vague)")
        }
    }

    /// "Половину випив ввечері, решту доп'ю завтра": the rest is a plan, whatever the fraction says.
    @Test func plannedPartIsNotEaten() throws {
        func shake(_ id: String, _ meaning: FoodDraft.PortionMeaning) -> FoodDraft.Candidate {
            Fix.candidate(id, name: "Молоко \(id)") {
                $0.portion = .init(value: 500, unit: .ml, source: .user)
                $0.portionMeaning = meaning
                $0.consumedFraction = "0.5"
                $0.facts = [.init(basisValue: 100, basisUnit: .ml, values: [Fix.fact("energy", 36, .kcal)])]
            }
        }
        let proposals = try Fix.proposals(
            [shake("a", .served), shake("b", .planned)], note: "Половину з 500 мл випив ввечері, решту доп'ю завтра"
        )
        #expect(proposals.items.map(\.intent) == [.eaten, .planned])
        #expect(energy(proposals) == 90)
        #expect(proposals.planned.map { $0.contribution?[.energy]?.value } == [90])
    }

    @Test func leftFoodIsNotEaten() throws {
        let proposals = try Fix.proposals([Fix.candidate {
            $0.portionMeaning = .served
            $0.consumedFraction = 0
        }], note: "хліб не їв")
        #expect(proposals.items.map(\.intent) == [.notEaten])
        #expect(proposals.eaten.isEmpty && proposals.question == nil)
    }

    // MARK: Units, S04

    /// Three pancakes per pack and no weight: ask for the pack, never assume 100 g each.
    @Test func piecesWithoutAWeightAskForThePack() throws {
        func pancakes(_ net: Rational?) throws -> DraftProposals {
            try Fix.proposals([Fix.candidate(name: "Млинці з маком") {
                $0.portion = .init(value: 2, unit: .piece, source: .user)
                $0.piecesPerPackage = 3
                $0.packageNetGrams = net
                $0.facts[0].values = [Fix.fact("energy", 394, .kcal)]
            }], note: "2 млинці з маком, по 3 в упаковці")
        }
        let unknown = try pancakes(nil)
        #expect(unknown.items[0].missing == .packageNetContent && energy(unknown) == nil)
        #expect(unknown.question == .missing(proposalID: unknown.items[0].id, .packageNetContent))
        #expect(try energy(pancakes(300)) == 788)
    }

    @Test func spoonsAskForTheirWeight() throws {
        let proposals = try Fix.proposals([Fix.candidate(name: "Какао") {
            $0.portion = .init(value: 6, unit: .tsp, source: .user)
        }], note: "6 чайних ложок какао")
        #expect(proposals.items[0].missing == .spoonCalibration(.teaspoon, .level))
    }

    @Test func servingColumnUsesItsWeight() throws {
        let proposals = try Fix.proposals([Fix.candidate(name: "Гранола") {
            $0.portion = .init(value: 45, unit: .g, source: .user)
            $0.facts = [.init(basisUnit: .serving, servingGrams: 30, values: [Fix.fact("energy", 120, .kcal)])]
        }], note: "45 г гранoли")
        #expect(proposals.items[0].food.basis == Measure(1, .serving))
        #expect(energy(proposals) == 180)
    }

    @Test func weighedColumnIsPreferred() throws {
        let proposals = try Fix.proposals([Fix.candidate {
            $0.facts = [
                .init(basisValue: 1, basisUnit: .serving, servingGrams: 30, values: [Fix.fact("energy", 39, .kcal)]),
                Fix.fishColumn,
            ]
        }])
        #expect(proposals.items[0].food.basis == .per100g)
        #expect(proposals.items[0].food.packaging.servingSize == Measure(30, .gram))
    }

    @Test func unreadableUnitMeansUnknownAmount() throws {
        let proposals = try Fix.proposals([Fix.candidate { $0.portion = .init(value: 200, unit: .unknown, source: .user) }], note: "200")
        #expect(proposals.items[0].missing == .amount)
    }

    // MARK: Composition

    @Test func labelGoesThroughTheNormalizer() throws {
        let proposals = try Fix.proposals([Fix.candidate {
            $0.facts = [.init(basisValue: 100, basisUnit: .g, values: [
                Fix.fact("Wartość energetyczna", "544", .kJ), Fix.fact("Węglowodany", "8.3", .g),
                Fix.fact("of which sugars", 9, .g), Fix.fact("Sodium", 400, .mg), Fix.fact("Вітамін В12", 2, .ug),
                Fix.fact("vitamin_b12", 2, .ug), Fix.fact("Fibre", nil, .g), Fix.fact("Fat", 3, .unknown),
                Fix.fact("Iron", 14, .percentDV), Fix.fact("Taurine", 1, .g),
            ])]
        }])
        let item = proposals.items[0]
        #expect(item.food.nutrients[.energy]?.value == 544 / Rational("4.184"))
        #expect(item.food.energyOrigin == .convertedFromKilojoules)
        #expect(item.food.nutrients[.salt]?.value == 1)
        #expect(item.food.nutrients[.vitaminB12]?.value == 2)
        #expect(item.food.nutrients[.custom("taurine")]?.value == 1000)
        // Unknown stays unknown: no value, no readable unit, or a percentage without a reference table.
        for missing in [NutrientID.fiber, .fat, .iron, .protein] { #expect(item.food.nutrients[missing] == nil) }
        #expect(item.labelWarnings.contains(.partExceedsWhole(part: .sugars, whole: .carbohydrate)))
        #expect(item.labelWarnings.contains(.unitNotConverted(.iron, .percentDV, .referenceRequired)))
        #expect(item.food.originalFacts.count == 8, "What was printed is kept as printed")
    }

    /// Our server asks the model for the app's own names. The rest covers text copied from a label.
    @Test func nutrientNamesAreUnderstood() {
        for id in NutrientID.allKnown { #expect(NutrientID(draftName: id.rawValue) == id) }
        let printed: [(String, NutrientID)] = [
            ("sodium", .sodiumOnLabel), ("Натрій", .sodiumOnLabel), ("Сіль", .salt), ("ENERGY VALUE", .energy), ("Жири", .fat),
            ("of which saturates", .saturatedFat), ("Białko", .protein), ("Cukry", .sugars), ("Харчові волокна", .fiber),
            ("Вітамін В12", .vitaminB12), ("Вітамін С", .vitaminC), ("Vitamin B12", .vitaminB12), ("Witamina D", .vitaminD),
        ]
        for (name, id) in printed { #expect(NutrientID(draftName: name) == id, "\(name)") }
        #expect(NutrientID(draftName: " Taurine ") == .custom("taurine"))
    }

    @Test func plateWithoutALabelHasNoInventedCalories() throws {
        let proposals = try Fix.proposals([Fix.candidate { $0.facts = [] }])
        #expect(proposals.items[0].food.nutrients.isEmpty)
        #expect(proposals.items[0].food.source.kind == .estimate)
        #expect(proposals.eaten[0].portion.resolved?.amount == 200, "The weight is known even if the energy is not")
        #expect(energy(proposals) == nil)
    }

    @Test func estimateKeepsItsRangeAndAssumptions() throws {
        let proposals = try Fix.proposals([Fix.candidate {
            $0.assumptions = ["Смажено на олії"]
            $0.dairy = .possible
        }])
        let component = proposals.eaten[0]
        #expect(component.portion.resolved?.low == 150 && component.portion.resolved?.high == 260)
        #expect(component.portion.resolved?.isEstimate == true)
        #expect(component.contributionRange?.low[.energy]?.value == 195 && component.contributionRange?.high[.energy]?.value == 338)
        #expect(component.portion.evidence.source == .visualEstimate)
        #expect(component.assumptions == ["Смажено на олії"] && component.food.dairy == .possible)
        #expect(proposals.items[0].evidence == [.init(inputID: "img-1", text: "Ryba po grecku")])
    }

    // MARK: Menus, S01 and S02

    private func dish(_ id: String, _ name: String, _ change: (inout FoodDraft.Candidate) -> Void = { _ in }) -> FoodDraft.Candidate {
        Fix.candidate(id, name: name) {
            $0.role = .menuOption
            $0.availability = .available
            $0.price = 239
            $0.currency = "UAH"
            $0.portion = .init(value: 320, unit: .g, source: .menu)
            $0.portionMeaning = .served
            $0.facts = []
            change(&$0)
        }
    }

    @Test func menuGivesOptionsAndNothingEaten() throws {
        let proposals = try Fix.proposals([
            dish("a", "Скляна курка"), dish("b", "Борщ") { $0.availability = .soldOut },
            // Even a claim that it was eaten stays an option while choosing.
            dish("c", "Плов") {
                $0.role = .mealComponent
                $0.portionMeaning = .consumed
                $0.portion.source = .user
            },
        ], .menu, note: "Підбери обід, 320 г")
        #expect(proposals.items.map(\.intent) == [.option, .soldOut, .option])
        #expect(proposals.items.allSatisfy { $0.component == nil })
        #expect(proposals.eaten.isEmpty && proposals.planned.isEmpty && proposals.question == nil)
        #expect(proposals.items[0].price == .init(amount: 239, currency: "UAH"))
        #expect(proposals.items[0].offer?.quantity.value == 320)
    }

    /// "Порахуй як обід тільки скляну курку, всю порцію."
    @Test func onlyTheChosenDishIsCounted() throws {
        let proposals = try Fix.proposals([
            dish("a", "Скляна курка") { $0.consumedFraction = 1 }, dish("b", "Рис"),
            dish("c", "Подвійна курка") {
                $0.availability = .soldOut
                $0.consumedFraction = 1
            },
        ], note: "Порахуй як обід тільки скляну курку, всю порцію")
        #expect(proposals.items.map(\.intent) == [.eaten, .option, .soldOut])
        #expect(proposals.eaten.map(\.food.name) == ["Скляна курка"])
        #expect(proposals.eaten[0].portion.resolved?.amount == 320)
    }

    @Test func choosingAnOptionKeepsItsIdentity() throws {
        let items = try Fix.proposals([
            dish("a", "Скляна курка"), dish("b", "Борщ") { $0.availability = .soldOut }, dish("c", "Чай") { $0.portion = .init() },
        ], .menu).items
        let half = try #require(items[0].chosen(Rational(1, 2)))
        #expect(half.id == items[0].id && half.intent == .eaten)
        #expect(half.component?.portion.resolved?.amount == 160 && half.component?.portion.evidence.source == .menu)
        #expect(items[0].chosen(as: .planned)?.intent == .planned)
        #expect(items[1].chosen() == nil, "Sold out cannot be ordered")
        #expect(items[2].chosen()?.missing == .amount)
        #expect(items[0].chosen(0) == nil && items[0].chosen(as: .option) == nil)
    }

    // MARK: One question

    @Test func theBiggestUnknownIsAskedFirst() throws {
        func item(_ id: String, _ kcal: Rational) -> FoodDraft.Candidate {
            pack {
                $0.candidateID = id
                $0.name = id
                $0.facts[0].values = [Fix.fact("energy", kcal, .kcal)]
            }
        }
        var proposals = try Fix.proposals([item("огірки", 15), item("горіхи", 600), item("сир", 300)], question: "Чи була олія?")
        #expect(proposals.question == .missing(proposalID: proposals.items[1].id, .amount))
        proposals.items[1].component?.setPortion(EnteredQuantity(30, .gram))
        #expect(proposals.question == .missing(proposalID: proposals.items[2].id, .amount))
        #expect(proposals.assistantQuestion == nil)
        // With nothing missing the assistant may ask its own.
        #expect(try Fix.proposals([Fix.candidate()], question: "Чи була олія?").question == .asked("Чи була олія?"))
    }

    // MARK: Identity

    @Test func sameAnswerGivesSameIdentities() throws {
        let first = try Fix.proposals([Fix.candidate(), pack { $0.candidateID = "c2"; $0.name = "Інша" }])
        let second = try Fix.proposals([Fix.candidate(), pack { $0.candidateID = "c2"; $0.name = "Інша" }])
        #expect(first == second)
        #expect(Set(first.items.map(\.id)).count == 2)
        // The next request reuses "c1" for something else.
        let review = FoodDraftValidator.review(Fix.draft(id: "r2"), for: Fix.expectation(id: "r2"))
        let next = DraftMapper.proposals(from: try #require(review.accepted))
        #expect(next.items[0].id != first.items[0].id && next.items[0].food.id != first.items[0].food.id)
        // An answer that names a saved record cannot reach it: identities are derived, never taken over.
        let saved = UUID()
        let hostile = try Fix.proposals([Fix.candidate(saved.uuidString)])
        #expect(hostile.items[0].id != saved && hostile.items[0].food.id != saved && hostile.items[0].component?.link == nil)
    }

    // MARK: Invariants over random answers

    @Test func randomAnswersNeverInventIntake() throws {
        var random = Fix.Generator(42)
        let notes = [nil, "з'їв 2/3", "всю порцію", "200 г риби", "Підбери обід", "нічого"]
        var eaten = 0
        for round in 0..<2000 {
            let meaning = FoodDraft.PortionMeaning.allCases.randomElement(using: &random)!
            let value = round % 6 == 0 ? nil : Rational(Int.random(in: 0...600, using: &random))
            let candidate = Fix.candidate {
                $0.role = FoodDraft.Role.allCases.randomElement(using: &random)!
                $0.availability = FoodDraft.Availability.allCases.randomElement(using: &random)!
                $0.portionMeaning = meaning
                // Grams most of the time, because only they resolve against this label.
                $0.portion = .init(value: value, unit: round % 4 > 0 ? .g : FoodDraft.PortionUnit.allCases.randomElement(using: &random)!,
                                   source: FoodDraft.PortionSource.allCases.randomElement(using: &random)!)
                $0.consumedFraction = [nil, 0, "0.6667", 1].randomElement(using: &random)!
                $0.price = [nil, 200].randomElement(using: &random)!
            }
            let mode = AssistantMode.allCases.randomElement(using: &random)!
            let note = notes.randomElement(using: &random)!
            let review = FoodDraftValidator.review(
                Fix.draft([candidate], mode: FoodDraft.Mode(rawValue: mode.rawValue)!), for: Fix.expectation(mode, note: note)
            )
            guard let accepted = review.accepted else { continue }
            let proposals = DraftMapper.proposals(from: accepted)
            let item = proposals.items[0]
            #expect((item.component != nil) == [.eaten, .planned].contains(item.intent))
            if mode == .menu || candidate.availability == .soldOut { #expect(item.component == nil) }
            guard item.intent == .eaten, let amount = item.component?.portion.resolved?.amount else { continue }
            eaten += 1
            // Whatever is counted is exactly the stated amount times the stated fraction, and never a silent pack.
            let stated = try #require(value)
            let fraction = candidate.consumedFraction ?? 1
            #expect(item.component?.contribution?[.energy]?.value == amount * "1.3")
            #expect((amount - stated * fraction).magnitude <= stated / 100)
            if meaning != .consumed { #expect(candidate.consumedFraction != nil && note != nil) }
            #expect(meaning != .planned)
        }
        #expect(eaten > 80, "Too few answers got as far as a counted amount")
    }
}
