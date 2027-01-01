import Foundation
import Testing
@testable import TrackerDomain

@Suite struct IngredientPanelTests {
    private func known(_ panel: IngredientPanel, _ nutrient: NutrientID) -> NutrientAmount? {
        if case .known(let amount) = panel.amountsPerServing[nutrient] { return amount }
        return nil
    }

    /// S14: vitamin D printed twice, vitamin A in IU without a form, and magnesium glycinate by compound weight.
    @Test func oneLabelIsReadWithoutGuessing() throws {
        let facts = [
            LabelFact(.vitaminD, 25, .ug), LabelFact(.vitaminD, 1000, .iu),
            LabelFact(.vitaminA, 2500, .iu),
            LabelFact(.magnesium, 1000, .mg, form: .compound, visibleText: "Magnesium glycinate 1000 mg"),
        ]
        let panel = IngredientPanel(servingUnits: 2, facts: facts)
        #expect(panel.lines.count == 3)
        #expect(panel.lines[0].amount == StatedAmount(25, .ug) && panel.lines[0].restated == StatedAmount(1000, .iu))
        #expect(known(panel, .vitaminD) == NutrientAmount(25))
        #expect(panel.amountsPerServing[.vitaminA] == .unknown(.formRequired))
        #expect(panel.amountsPerServing[.magnesium] == .unknown(.compoundWeight))
        #expect(panel.issues == [.notConvertible(.vitaminA, .formRequired), .notConvertible(.magnesium, .compoundWeight)])

        let one = try #require(panel.contribution(units: 1))
        #expect(one[.vitaminD] == .known(NutrientAmount("12.5")))
        #expect(one[.vitaminA] == .unknown(.formRequired) && one[.magnesium] == .unknown(.compoundWeight))
        #expect(one[.zinc] == nil)
    }

    @Test func twoLinesForOneNutrientAreNeverAddedUp() {
        func panel(_ lines: IngredientLine...) -> IngredientPanel { IngredientPanel(servingUnits: 1, lines: lines) }
        let same = panel(
            IngredientLine(.vitaminD, StatedAmount(25, .ug)), IngredientLine(.vitaminD, StatedAmount(1000, .iu))
        )
        #expect(known(same, .vitaminD) == NutrientAmount(25) && same.issues == [])
        // The elemental line settles the compound one.
        let magnesium = panel(
            IngredientLine(.magnesium, StatedAmount(1000, .mg), form: .compound),
            IngredientLine(.magnesium, StatedAmount(140, .mg), form: .elemental)
        )
        #expect(known(magnesium, .magnesium) == NutrientAmount(140) && magnesium.issues == [])
        // Total and part, or two parts? At least the larger one is true.
        let unclear = panel(
            IngredientLine(.vitaminK, StatedAmount(50, .ug)), IngredientLine(.vitaminK, StatedAmount(100, .ug))
        )
        #expect(known(unclear, .vitaminK) == NutrientAmount(100, isPartial: true))
        #expect(unclear.issues == [.repeatedNutrient(.vitaminK)])
        // Citrate and oxide with the same number, or one row printed in two languages: a question either way.
        let equal = panel(
            IngredientLine(.magnesium, StatedAmount(100, .mg)), IngredientLine(.magnesium, StatedAmount(100, .mg))
        )
        #expect(known(equal, .magnesium) == NutrientAmount(100, isPartial: true))
        #expect(equal.issues == [.repeatedNutrient(.magnesium), .mineralFormMissing(.magnesium)])
        let open = panel(
            IngredientLine(.vitaminA, StatedAmount(800, .ug)), IngredientLine(.vitaminA, StatedAmount(5000, .iu))
        )
        #expect(known(open, .vitaminA) == NutrientAmount(800, isPartial: true))
    }

    /// Two forms of vitamin A are two sources. Two units of one form are one.
    @Test func factsBecomeOneLineOnlyWhenTheyDescribeOneAmount() {
        let sources = IngredientPanel(servingUnits: 1, facts: [
            LabelFact(.vitaminA, 400, .ug, form: .retinol), LabelFact(.vitaminA, 1000, .iu, form: .supplementalBetaCarotene),
        ])
        #expect(sources.lines.count == 2 && sources.lines.allSatisfy { $0.restated == nil })
        #expect(sources.issues == [.repeatedNutrient(.vitaminA)])
        let restated = IngredientPanel(servingUnits: 1, facts: [
            LabelFact(.vitaminA, 750, .ug), LabelFact(.vitaminA, 2500, .iu, form: .retinol), LabelFact(.zinc, nil, .mg),
        ])
        #expect(restated.lines.map(\.form) == [.retinol] && restated.issues == [])
        #expect(known(restated, .vitaminA) == NutrientAmount(750))
    }

    /// FDA, August 2019: 1 µg RAE = 2 µg supplemental or 12 µg dietary beta-carotene, and 10 000 IU of it are 3000 µg RAE.
    @Test func aWeightOfBetaCaroteneIsNotAWeightOfVitaminA() {
        func amount(_ value: Rational, _ unit: NutrientUnit, _ form: NutrientForm?, _ meaning: CaroteneWeight? = nil) -> LabelAmount? {
            IngredientPanel(servingUnits: 1, lines: [
                IngredientLine(.vitaminA, StatedAmount(value, unit, carotene: meaning), form: form),
            ]).amountsPerServing[.vitaminA]
        }
        #expect(amount(6, .mg, .supplementalBetaCarotene, .substance) == .known(NutrientAmount(3000)))
        #expect(amount(6, .mg, .dietaryBetaCarotene, .substance) == .known(NutrientAmount(500)))
        #expect(amount(900, .ug, .supplementalBetaCarotene, .vitaminA) == .known(NutrientAmount(900)))
        // Nobody said which of the two it is.
        #expect(amount(6, .mg, .supplementalBetaCarotene) == .unknown(.caroteneWeightRequired))
        #expect(amount(6, .mg, .dietaryBetaCarotene) == .unknown(.caroteneWeightRequired))
        #expect(amount(900, .ug, .retinol) == .known(NutrientAmount(900)) && amount(900, .ug, nil) == .known(NutrientAmount(900)))
        #expect(amount(10_000, .iu, .supplementalBetaCarotene) == .known(NutrientAmount(3000)))

        // International units next to the weight settle it, and show when the wrong one was chosen.
        func both(_ meaning: CaroteneWeight?) -> IngredientPanel {
            IngredientPanel(servingUnits: 1, lines: [IngredientLine(
                .vitaminA, StatedAmount(6, .mg, carotene: meaning), restated: StatedAmount(10_000, .iu), form: .supplementalBetaCarotene
            )])
        }
        #expect(known(both(nil), .vitaminA) == NutrientAmount(3000) && both(nil).issues == [])
        #expect(both(.substance).issues == [] && both(.vitaminA).issues == [.statementsDisagree(.vitaminA)])
    }

    /// Panels saved before the question existed do not have an answer to it.
    @Test func anOlderPanelIsReadWithoutTheCaroteneAnswer() throws {
        let stored = #"{"amount":{"unit":"mg","value":"6"},"form":"supplementalBetaCarotene","nutrient":"vitamin_a","qualifier":"equals"}"#
        let line = try JSONDecoder().decode(IngredientLine.self, from: Data(stored.utf8))
        #expect(line.amount == StatedAmount(6, .mg))
        let answered = IngredientLine(.vitaminA, StatedAmount(6, .mg, carotene: .substance), form: .supplementalBetaCarotene)
        #expect(try JSONDecoder().decode(IngredientLine.self, from: try JSONEncoder().encode(answered)) == answered)
    }

    /// The table goes round the bottle, so it takes two photos. The second never undoes what was checked after the first.
    @Test func aSecondPictureFillsInOnlyWhatIsMissing() {
        let first = IngredientPanel(servingUnits: 0, lines: [
            IngredientLine(.vitaminC, StatedAmount(80, .mg)), .unstated(.zinc, visibleText: "Цинк l0 мг"), .unstated(.iodine),
        ])
        let second = IngredientPanel(servingUnits: 2, lines: [
            IngredientLine(.vitaminC, StatedAmount(60, .mg)), IngredientLine(.zinc, StatedAmount(10, .mg)), .unstated(.iodine),
            IngredientLine(.selenium, StatedAmount(55, .ug)),
        ])
        #expect(first.completed(by: second) == IngredientPanel(servingUnits: 2, lines: [
            IngredientLine(.vitaminC, StatedAmount(80, .mg)), .unstated(.iodine), IngredientLine(.zinc, StatedAmount(10, .mg)),
            IngredientLine(.selenium, StatedAmount(55, .ug)),
        ]))
        #expect(second.completed(by: first) == second)
    }

    /// panel-4 and words-8. Zinc for two capsules in a list for one would count twice, and would match the label.
    @Test func amountsForAnotherServingAreNotMixedIn() {
        let one = IngredientPanel(servingUnits: 1, lines: [IngredientLine(.vitaminC, StatedAmount(40, .mg))])
        let two = IngredientPanel(servingUnits: 2, lines: [IngredientLine(.zinc, StatedAmount(10, .mg), form: .elemental)])
        #expect(one.completed(by: two) == nil && two.completed(by: one) == nil)
        #expect(IngredientPanel(servingUnits: 2, lines: one.lines).completed(by: two)?.contribution(units: 2)?[.zinc] == .known(NutrientAmount(10)))
    }

    /// panel-13. "Магнію цитрат 1 г (магнію 160 мг)": the label states the element, so it counts.
    @Test func aCompoundIsNotItsElementInAnotherUnit() {
        let panel = IngredientPanel(servingUnits: 1, facts: [LabelFact(.magnesium, 1, .g, form: .compound), LabelFact(.magnesium, 160, .mg)])
        #expect(panel.lines.count == 2 && panel.amountsPerServing[.magnesium] == .known(NutrientAmount(160)))
    }

    /// "Magnesium glycinate 1000 mg" entered as magnesium, with nobody asked what the weight is.
    @Test func aMineralWithoutAFormIsAQuestion() {
        func issues(_ nutrient: NutrientID, _ amount: StatedAmount, _ form: NutrientForm? = nil) -> [PanelIssue] {
            IngredientPanel(servingUnits: 1, lines: [IngredientLine(nutrient, amount, form: form)]).issues
        }
        #expect(issues(.magnesium, StatedAmount(1000, .mg)) == [.mineralFormMissing(.magnesium)])
        #expect(issues(.magnesium, StatedAmount(160, .mg), .elemental) == [])
        // A percentage is always about the element.
        #expect(issues(.magnesium, StatedAmount(40, .percentDV, reference: .europeanUnion)) == [])
        #expect(issues(.vitaminC, StatedAmount(80, .mg)) == [])
        let product = MedicationProduct(label: ProductLabel(category: .supplement, name: "Магній", unit: .tablet, panel: IngredientPanel(
            servingUnits: 1, lines: [IngredientLine(.magnesium, StatedAmount(1000, .mg))]
        )))
        #expect(product.problems == [], "An imported product can be saved again")
    }

    @Test func percentagesNeedAJurisdiction() {
        func amount(_ nutrient: NutrientID, _ percent: Rational, _ reference: LabelJurisdiction?, form: NutrientForm? = nil)
            -> LabelAmount? {
            IngredientPanel(servingUnits: 1, lines: [
                IngredientLine(nutrient, StatedAmount(percent, .percentDV, reference: reference), form: form),
            ]).amountsPerServing[nutrient]
        }
        #expect(amount(.vitaminC, 100, nil) == .unknown(.referenceRequired))
        #expect(amount(.vitaminC, 100, .europeanUnion) == .known(NutrientAmount(80, qualifier: .approximate)))
        #expect(amount(.vitaminC, 100, .unitedStates) == .known(NutrientAmount(90, qualifier: .approximate)))
        #expect(amount(.vitaminD, 500, .europeanUnion) == .known(NutrientAmount(25, qualifier: .approximate)))
        // The percentage counts the element even next to a compound weight.
        #expect(amount(.magnesium, 40, .europeanUnion, form: .compound) == .known(NutrientAmount(150, qualifier: .approximate)))
        // Folic acid and folate in DFE are different rows.
        #expect(amount(.folate, 100, .europeanUnion) == .unknown(.referenceRequired))
        #expect(amount(.folicAcid, 100, .europeanUnion) == .known(NutrientAmount(200, qualifier: .approximate)))
        #expect(amount(.omega3, 100, .unitedStates) == .unknown(.referenceRequired))

        // A printed weight beats the rounded percentage next to it, whichever comes first.
        let zinc = IngredientPanel(servingUnits: 1, lines: [
            IngredientLine(.zinc, StatedAmount(105, .percentDV, reference: .europeanUnion), restated: StatedAmount("10.5", .mg)),
        ])
        #expect(known(zinc, .zinc) == NutrientAmount("10.5"))
    }

    @Test func issuesNameWhatToCheck() {
        let panel = IngredientPanel(servingUnits: 0, lines: [
            IngredientLine(.vitaminD, StatedAmount(25, .ug), restated: StatedAmount(2000, .iu)),
            IngredientLine(.iron, StatedAmount(-5, .mg)),
            IngredientLine(.energy, StatedAmount(10, .mg)),
        ])
        #expect(panel.issues == [
            .servingSizeMissing, .statementsDisagree(.vitaminD), .negativeAmount(.iron),
            .notConvertible(.iron, .wrongDimension), .notConvertible(.energy, .wrongDimension),
        ])
        #expect(panel.contribution(units: 1) == nil)
        var product = MedicationProduct(label: ProductLabel(category: .supplement, name: " ", unit: .capsule, panel: panel))
        product.label.strength = ProductStrength(0, "mg")
        product.stock = StockTracking(refillThreshold: -1)
        #expect(product.problems == [
            .nameMissing, .strengthNotPositive, .thresholdNegative, .panel(.servingSizeMissing), .panel(.negativeAmount(.iron)),
        ])
    }

    @Test func saltAndEnergyFollowTheFoodRules() {
        let panel = IngredientPanel(servingUnits: 1, lines: [
            IngredientLine(.sodiumOnLabel, StatedAmount(200, .mg)),
            IngredientLine(.salt, StatedAmount("0.5", .g)),
            IngredientLine(.energy, StatedAmount(42, .kJ), restated: StatedAmount(10, .kcal)),
            IngredientLine(.biotin, StatedAmount(5, .ug), qualifier: .lessThan),
        ])
        #expect(known(panel, .salt) == NutrientAmount("0.5"))
        #expect(known(panel, .energy) == NutrientAmount(10))
        #expect(known(panel, .biotin) == NutrientAmount(5, qualifier: .lessThan))
        #expect(panel.issues == [])
    }
}

@Suite struct NutrientIntakeTests {
    private func food(_ nutrients: [NutrientID: Rational], at time: String = "13:00") -> MealEntry {
        var vector = NutrientVector()
        for (id, value) in nutrients { vector[id] = NutrientAmount(value) }
        let food = FoodSnapshot(name: "Їжа", basis: Measure(1, .serving), nutrients: vector)
        return Sample.meal([MealComponent(food: food, quantity: EnteredQuantity(1, .serving))], at: at("2026-12-21", time))
    }

    private func take(
        _ bench: PillBench, _ units: Rational, serving: Rational = 1, category: ProductLabel.Category = .supplement,
        _ lines: [IngredientLine]?
    ) throws {
        let product = try bench.product(category: category, panel: lines.map { IngredientPanel(servingUnits: serving, lines: $0) })
        try bench.apply(try bench.recorder.recordAsNeeded(product.id, units: units, operationID: UUID()))
        // Keeps doses in the order they were taken.
        bench.clock.now += 60
    }

    @Test func fishOilPartsStaySeparateAndItsCaloriesCountOnce() throws {
        let bench = PillBench("2026-12-21", "20:00")
        try take(bench, 3, serving: 2, [
            IngredientLine(.fishOil, StatedAmount(2, .g)), IngredientLine(.omega3, StatedAmount(700, .mg)),
            IngredientLine(.epa, StatedAmount(360, .mg)), IngredientLine(.dha, StatedAmount(240, .mg)),
            IngredientLine(.fat, StatedAmount(2, .g)),
            IngredientLine(.energy, StatedAmount(20, .kcal), restated: StatedAmount(84, .kJ)),
        ])
        let intake = try bench.intake("2026-12-21", food: [food([.energy: 500, .fat: 10])])
        let amounts = [NutrientID.fishOil, .omega3, .epa, .dha].map { intake[$0].supplements.knownValue }
        #expect(amounts == [3000, 1050, 540, 360])
        // 1.5 servings of 20 kcal. The 3 g of fat are part of them, not another 27 kcal.
        #expect(intake[.energy].supplements.known == 30)
        #expect(intake[.energy].combined.completeValue == 530)
        #expect(intake[.fat].combined.completeValue == 13)
    }

    @Test func unknownFoodNeverLooksComplete() throws {
        let bench = PillBench("2026-12-21", "20:00")
        try take(bench, 1, [IngredientLine(.vitaminD, StatedAmount(1000, .iu))])
        let nothingLogged = try bench.intake("2026-12-21")[.vitaminD]
        #expect(nothingLogged.combined.known == 25 && nothingLogged.combined.coverage == .partial)
        #expect(nothingLogged.food.knownValue == nil)
        // Only the person can say that a day without entries was a day without food.
        let fasting = try bench.intake("2026-12-21", complete: true)[.vitaminD]
        #expect(fasting.combined.completeValue == 25 && fasting.food.knownValue == 0)
        let silent = try bench.intake("2026-12-21", food: [food([.energy: 500])])[.vitaminD]
        #expect(silent.combined.coverage == .partial)
        // A supplement without vitamin C on its label is not expected to contain any.
        let meal = try bench.intake("2026-12-21", food: [food([.vitaminC: 60])])
        #expect(meal[.vitaminC].combined.completeValue == 60)
        #expect(meal[.vitaminC].supplements == .empty)
    }

    @Test func whatALabelDoesNotSayStaysOpen() throws {
        let bench = PillBench("2026-12-21", "20:00")
        let meal = food([.magnesium: 200, .zinc: 5])
        try take(bench, 1, [IngredientLine(.magnesium, StatedAmount(1000, .mg), form: .compound)])
        let compound = try bench.intake("2026-12-21", food: [meal])
        #expect(compound[.magnesium].combined.known == 200 && compound[.magnesium].combined.coverage == .partial)
        #expect(compound[.zinc].combined.completeValue == 5)
        #expect(compound.nutrients == [.magnesium, .zinc])

        // A painkiller without a panel says nothing about zinc. A multivitamin without one leaves it open, but it
        // does not make anyone doubt the calories.
        try take(bench, 1, category: .medication, nil)
        #expect(try bench.intake("2026-12-21", food: [meal])[.zinc].combined.completeValue == 5)
        try take(bench, 1, nil)
        let open = try bench.intake("2026-12-21", food: [meal, food([.energy: 300, .magnesium: 0, .zinc: 0])])
        #expect(open[.zinc].combined.known == 5 && open[.zinc].combined.coverage == .partial)
        #expect(open[.energy].supplements == .empty)
        #expect(open.supplements.contributions(of: .zinc).map(\.amount) == [nil])
        #expect(open.supplements.contributions(of: .magnesium).map(\.amount) == [.unknown(.compoundWeight), nil])
        #expect(open.supplements.contributions(of: .energy).isEmpty)
    }

    /// Saving asks for the serving size. A file from elsewhere may still lack it.
    @Test func aPanelWithoutAServingSizeLeavesItsOwnLinesOpen() throws {
        let bench = PillBench("2026-12-21", "20:00")
        let label = ProductLabel(category: .medication, name: "Залізо", unit: .tablet, panel: IngredientPanel(
            servingUnits: 0, lines: [IngredientLine(.iron, StatedAmount(14, .mg))]
        ))
        let dose = DoseEvent(
            id: UUID(), productID: UUID(), planned: nil, status: .taken, instant: bench.clock.now, zoneID: "Europe/Kyiv",
            units: 1, source: .imported, label: label, recordedAt: bench.clock.now
        )
        let supplements = SupplementIntake(
            range: DayRange(day: day("2026-12-21")), calendar: kyiv,
            ledger: DoseLedger(occurrences: [], doses: [dose], schedules: []), products: [], now: bench.clock.now
        )
        #expect(supplements[.iron].coverage == .none && supplements[.iron].unknownCount == 1)
        #expect(supplements[.zinc] == .empty)
        #expect(supplements.contributions(of: .iron).map(\.amount) == [nil])
    }

    @Test func anUnansweredDoseIsUnknownNotZero() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let panel = IngredientPanel(servingUnits: 1, lines: [IngredientLine(.zinc, StatedAmount(10, .mg))])
        let product = try bench.product("Цинк", category: .supplement, panel: panel)
        _ = try bench.schedule(bench.plan(["08:00", "20:00"]), for: product)
        bench.go("2026-12-21", "12:00")
        func intake() throws -> NutrientIntake {
            try bench.intake("2026-12-21", food: [food([.zinc: 5, .iron: 3])])
        }
        #expect(try intake()[.zinc].combined.known == 5 && intake()[.zinc].combined.coverage == .partial)
        #expect(try intake()[.iron].combined.coverage == .complete)
        try bench.apply(try bench.recorder.record(.skipped, for: try bench.dose("2026-12-21", "08:00").id))
        #expect(try intake()[.zinc].combined.completeValue == 5, "The evening dose is not due yet")
        #expect(try intake().supplements.doses.isEmpty && intake().supplements.days.isEmpty)
    }

    /// pills-36: nobody expects vitamins from a tablet of medicine, so its missing answer leaves none open.
    @Test func onlyDosesWithNutrientsAreCountedAsUnanswered() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let panel = IngredientPanel(servingUnits: 1, lines: [IngredientLine(.zinc, StatedAmount(10, .mg))])
        _ = try bench.schedule(bench.plan(["08:00"]), for: try bench.product("Ліки"))
        bench.go("2026-12-21", "12:00")
        #expect(try bench.supplements("2026-12-21").unanswered == 0)
        bench.go("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan(["08:00"]), for: try bench.product("Цинк", category: .supplement, panel: panel))
        _ = try bench.schedule(bench.plan(["08:00", "20:00"]), for: try bench.product("Без складу", category: .supplement))
        bench.go("2026-12-21", "12:00")
        #expect(try bench.supplements("2026-12-21").unanswered == 2)
    }

    @Test func aRangeAddsDaysByActualTime() throws {
        let bench = PillBench("2026-12-20", "23:50")
        let line = [IngredientLine(.zinc, StatedAmount(10, .mg))]
        try take(bench, 1, line)
        bench.go("2026-12-21", "00:10")
        try take(bench, 2, line)
        bench.go("2026-12-22", "12:00")
        try take(bench, 4, line)
        let intake = try bench.intake("2026-12-21", "2026-12-22", food: [food([.zinc: 5])])
        #expect(intake[.zinc].supplements.known == 60)
        #expect(intake[.zinc].combined.known == 65)
        #expect(intake[.zinc].combined.unknownCount == 1, "Nobody logged food on the 22nd")
        #expect(intake.supplements.contributions(of: .zinc).count == 2)
        #expect(intake.supplements.days.mapValues { $0[.zinc]?.known } == [day("2026-12-21"): 20, day("2026-12-22"): 40])
        // In London the first dose of the 21st still belongs to the 20th.
        let london = ReportingCalendar(zoneID: "Europe/London")
        #expect(try bench.supplements("2026-12-21", "2026-12-22", calendar: london)[.zinc].known == 40)
    }

    /// energy-6. A week adds up to a number nobody can compare with a daily reference.
    @Test func theMeanPerDayCountsOnlyDaysThatStateSomething() throws {
        let bench = PillBench("2026-12-20", "20:00")
        try take(bench, 1, [IngredientLine(.zinc, StatedAmount(10, .mg), form: .elemental)])
        bench.go("2026-12-22", "20:00")
        // The 20th has the tablet, the 21st food with zinc and food without a word about it, the 22nd nothing at all.
        let meals = [food([.zinc: 5, .iron: 3]), food([.iron: 1], at: "18:00")]
        let intake = try bench.intake("2026-12-20", "2026-12-22", food: meals)
        #expect(intake.perDay(.zinc)?.amount == Rational(15, 2) && intake.perDay(.zinc)?.days == 2)
        #expect(intake[.zinc].combined.coverage == .partial, "So the mean is a lower bound")
        #expect(intake.perDay(.iron)?.amount == 4 && intake.perDay(.iron)?.days == 1)
        #expect(intake.perDay(.vitaminC) == nil)
        // A day that is marked complete without any food is a known zero.
        let fasting = try bench.intake("2026-12-20", "2026-12-22", food: meals, complete: true)
        #expect(fasting.perDay(.zinc)?.amount == 5 && fasting.perDay(.zinc)?.days == 3)
    }

    /// The same vitamin over the same days: the overview of vitamins and the report must not show two means.
    @Test func theMeanPerDayIsTheOneOfTheReports() throws {
        let bench = PillBench("2026-12-20", "20:00")
        try take(bench, 1, [IngredientLine(.zinc, StatedAmount(10, .mg), form: .elemental)])
        bench.go("2026-12-27", "20:00")
        let meals = [food([.zinc: 5, .iron: 3]), food([.iron: 1], at: "18:00")]
        let intake = try bench.intake("2026-12-14", "2026-12-20", food: meals)
        let next = try bench.intake("2026-12-21", "2026-12-27", food: meals)
        for (iso, intake) in [("2026-12-14", intake), ("2026-12-21", next)] {
            let report = ReportEngine(calendar: bench.calendar, clock: bench.clock).report(
                .week, containing: day(iso), from: ReportInput(meals: meals, supplements: intake.supplements.days)
            )
            for nutrient in [NutrientID.zinc, .iron] {
                let figure = report[.nutrient(nutrient)]?.figure
                #expect(figure?.observedDayMean == intake.perDay(nutrient)?.amount, "\(nutrient) from \(iso)")
                #expect(figure.map(\.observedDays) ?? 0 == intake.perDay(nutrient)?.days ?? 0)
            }
        }
    }

    @Test func aPersonalUpperReferenceOnlyWarns() throws {
        let bench = PillBench("2026-12-21", "20:00")
        try take(bench, 1, [IngredientLine(.magnesium, StatedAmount(300, .mg))])
        let meal = food([.magnesium: 200])
        let complete = try bench.intake("2026-12-21", food: [meal])
        func compare(_ value: Rational, _ scope: PersonalUpperReference.Scope, _ intake: NutrientIntake)
            -> PersonalUpperReference.Comparison {
            PersonalUpperReference(nutrient: .magnesium, value: value, scope: scope).comparison(with: intake)
        }
        #expect(compare(350, .supplementsOnly, complete) == .notAbove)
        #expect(compare(350, .total, complete) == .above(by: 150))
        #expect(compare(500, .total, complete) == .notAbove)
        let open = try bench.intake("2026-12-21")
        #expect(compare(350, .total, open) == .unknown, "Food is unknown, so the total may be higher")
        #expect(compare(350, .supplementsOnly, open) == .notAbove)
        #expect(compare(250, .total, open) == .above(by: 50), "Unknown food can only add")
    }
}

@Suite struct NutrientReferenceTests {
    @Test func bothTablesAreCompleteAndLabelled() throws {
        for jurisdiction in LabelJurisdiction.allCases {
            let table = NutrientReference.table(jurisdiction)
            #expect(table.count == 26)
            #expect(Set(table.map(\.nutrient)).count == 26)
            #expect(Set(table.map(\.id)).count == 26)
            for row in table {
                #expect(row.kind == .labelReference && row.jurisdiction == jurisdiction && !row.version.isEmpty)
                #expect(row.value.isPositive && row.unit == row.nutrient.definition.unit)
                #expect(NutrientReference.value(for: row.nutrient, in: jurisdiction) == row)
            }
        }
        let tracked = Set(NutrientID.vitamins + NutrientID.minerals)
        #expect(tracked.subtracting(NutrientReference.table(.europeanUnion).map(\.nutrient)) == [.folate])
        #expect(tracked.subtracting(NutrientReference.table(.unitedStates).map(\.nutrient)) == [.folicAcid])
        #expect(NutrientReference.value(for: .omega3, in: .europeanUnion) == nil)
        #expect(NutrientReference.value(for: .energy, in: .unitedStates) == nil)
    }

    /// Spot checks in the units printed on labels, so a wrong unit in the table is noticed.
    @Test(arguments: [
        (NutrientID.vitaminD, LabelJurisdiction.europeanUnion, Rational(5), NutrientUnit.ug),
        (.vitaminD, .unitedStates, 20, .ug), (.vitaminA, .europeanUnion, 800, .ug), (.vitaminA, .unitedStates, 900, .ug),
        (.magnesium, .europeanUnion, 375, .mg), (.magnesium, .unitedStates, 420, .mg),
        (.copper, .europeanUnion, 1, .mg), (.copper, .unitedStates, "0.9", .mg),
        (.iodine, .europeanUnion, 150, .ug), (.selenium, .unitedStates, 55, .ug),
        (.vitaminB12, .europeanUnion, "2.5", .ug), (.thiamin, .europeanUnion, "1.1", .mg),
        (.potassium, .europeanUnion, 2000, .mg), (.potassium, .unitedStates, 4700, .mg),
    ])
    func valuesMatchTheLegalText(_ nutrient: NutrientID, _ jurisdiction: LabelJurisdiction, _ value: Rational,
                                 _ unit: NutrientUnit) throws {
        let row = try #require(NutrientReference.value(for: nutrient, in: jurisdiction))
        #expect(row.value == value && row.unit == unit)
        #expect(row.share(of: value * 2) == 2)
        #expect(NutrientReference.amount(percent: 50, of: nutrient, in: jurisdiction) == value / 2)
    }
}
