import Foundation
import Testing
@testable import TrackerDomain

@Suite struct FoodDraftValidatorTests {
    private typealias Fix = AssistantFixture
    private typealias Code = FoodDraftIssue.Code

    /// One rule broken in an otherwise good answer.
    struct Broken: Sendable, CustomTestStringConvertible {
        let rule: String
        let code: FoodDraftIssue.Code
        var mode: AssistantMode = .log
        var note: String?
        let change: @Sendable (inout FoodDraft) -> Void
        var testDescription: String { rule }

        init(
            _ rule: String, _ code: FoodDraftIssue.Code, mode: AssistantMode = .log, note: String? = nil,
            _ change: @escaping @Sendable (inout FoodDraft) -> Void
        ) {
            self.rule = rule
            self.code = code
            self.mode = mode
            self.note = note
            self.change = change
        }

        var review: FoodDraftReview {
            var draft = AssistantFixture.draft(mode: FoodDraft.Mode(rawValue: mode.rawValue)!)
            change(&draft)
            return FoodDraftValidator.review(draft, for: AssistantFixture.expectation(mode, note: note))
        }
    }

    static let fatal: [Broken] = [
        Broken("another request", .requestMismatch) { $0.requestID = "r2" },
        Broken("menu answered as a log", .modeMismatch, mode: .menu) { $0.mode = .log },
        Broken("label scan answered as a log", .modeMismatch, mode: .label) { $0.mode = .log },
        Broken("log answered as a correction", .modeMismatch) { $0.mode = .correction },
        Broken("log answered as a menu", .modeMismatch) { $0.mode = .menu },
        Broken("out of scope with food attached", .modeMismatch) { $0.mode = .outOfScope },
        Broken("out of scope", .outOfScope) {
            $0.mode = .outOfScope
            $0.candidates = []
        },
        Broken("nothing found", .nothingFound) { $0.candidates = [] },
        Broken("sixty-one dishes", .tooManyItems, mode: .menu) { draft in
            draft.candidates = (0...60).map { AssistantFixture.candidate("c\($0)", name: "Страва \($0)") }
        },
        Broken("endless evidence list", .tooManyItems) {
            $0.candidates[0].observations = Array(repeating: .init(inputID: "img-1", evidence: "x"), count: 61)
        },
        Broken("endless label", .tooManyItems) {
            $0.candidates[0].facts[0].values = Array(repeating: AssistantFixture.fact("iron", 1, .mg), count: 61)
        },
        Broken("endless remarks", .tooManyItems) { $0.warnings = Array(repeating: "x", count: 61) },
        Broken("essay as an assumption", .textTooLong) { $0.candidates[0].assumptions = [String(repeating: "а", count: 601)] },
        Broken("essay as a question", .textTooLong) { $0.question = String(repeating: "а", count: 601) },
        Broken("essay as a name", .textTooLong) { $0.candidates[0].name = String(repeating: "а", count: 201) },
        Broken("no name", .missingName) { $0.candidates[0].name = " \u{200B}\n" },
        Broken("no candidate ID", .invalidCandidateID) { $0.candidates[0].candidateID = "" },
        Broken("endless candidate ID", .invalidCandidateID) { $0.candidates[0].candidateID = String(repeating: "x", count: 65) },
        Broken("repeated candidate ID", .duplicateCandidateID) {
            $0.candidates.append(AssistantFixture.candidate("c1", name: "Хліб"))
        },
        Broken("evidence from a picture that was not sent", .unknownInput) { $0.candidates[0].observations[0].inputID = "img-9" },
        Broken("evidence from a note that does not exist", .unknownInput) { $0.candidates[0].observations[0].inputID = "note" },
        Broken("negative portion", .negativeNumber) { $0.candidates[0].portion.low = -1 },
        Broken("negative label value", .negativeNumber) { $0.candidates[0].facts[0].values[1].value = "-0.1" },
        Broken("negative price", .negativeNumber) { $0.candidates[0].price = -239 },
        Broken("ten tons of fish", .numberOutOfBounds) { $0.candidates[0].portion.high = 10_000_001 },
        Broken("low above value", .rangeOutOfOrder) { $0.candidates[0].portion.low = 201 },
        Broken("value above high", .rangeOutOfOrder) { $0.candidates[0].portion.high = 199 },
        Broken("low above high without a value", .rangeOutOfOrder) { $0.candidates[0].portion = .init(low: 3, high: 2, unit: .g) },
        Broken("more than the whole", .fractionOutOfRange, note: "половину") {
            $0.candidates[0].portionMeaning = .served
            $0.candidates[0].consumedFraction = "1.01"
        },
        Broken("less than nothing", .fractionOutOfRange, note: "половину") {
            $0.candidates[0].portionMeaning = .served
            $0.candidates[0].consumedFraction = "-0.5"
        },
        Broken("half of what was already eaten", .fractionOfEatenAmount, note: "половину") {
            $0.candidates[0].consumedFraction = "0.5"
        },
        Broken("two batches as a fraction of one", .incoherentUnit) {
            $0.candidates[0].portion = .init(value: 2, unit: .fractionOfBatch)
        },
        Broken("protein in kilocalories", .incoherentUnit) { $0.candidates[0].facts[0].values[1].unit = .kcal },
        Broken("energy in grams", .incoherentUnit) { $0.candidates[0].facts[0].values[0].unit = .g },
        Broken("per zero grams", .incoherentBasis) { $0.candidates[0].facts[0].basisValue = 0 },
        Broken("per 100 servings", .incoherentBasis) { $0.candidates[0].facts[0].basisUnit = .serving },
        Broken("serving of zero grams", .incoherentBasis) { $0.candidates[0].facts[0].servingGrams = 0 },
        Broken("400 g pack that holds 500 g", .packageMismatch) {
            $0.candidates[0].portion = .init(value: 400, unit: .g, source: .label)
            $0.candidates[0].portionMeaning = .packageNet
            $0.candidates[0].packageNetGrams = 500
        },
        Broken("four of three pieces", .packageMismatch) {
            $0.candidates[0].portion = .init(value: 4, unit: .piece, source: .label)
            $0.candidates[0].portionMeaning = .packageNet
            $0.candidates[0].piecesPerPackage = 3
        },
        Broken("empty pack", .packageMismatch) { $0.candidates[0].packageNetGrams = 0 },
    ]

    @Test(arguments: fatal)
    func brokenAnswerIsDiscarded(_ broken: Broken) {
        let review = broken.review
        #expect(review.accepted == nil)
        #expect(review.fatal.map(\.code) == [broken.code])
    }

    @Test func everyFatalRuleIsCovered() {
        #expect(Set(Self.fatal.map(\.code)) == Set(Code.allCases.filter(\.isFatal)))
    }

    @Test func goodAnswerPassesUnchanged() throws {
        let draft = Fix.draft()
        let review = FoodDraftValidator.review(draft, for: Fix.expectation())
        #expect(review.accepted?.draft == draft)
        #expect(review.fatal.isEmpty && review.warnings.isEmpty)
    }

    @Test func allProblemsAreReportedAtOnce() {
        var draft = Fix.draft()
        draft.requestID = "x"
        draft.candidates[0].portion.low = 999
        draft.candidates[0].price = -1
        let review = FoodDraftValidator.review(draft, for: Fix.expectation())
        #expect(Set(review.fatal) == [
            FoodDraftIssue(.requestMismatch), FoodDraftIssue(.rangeOutOfOrder, "c1"), FoodDraftIssue(.negativeNumber, "c1"),
        ])
    }

    @Test func largeAnswerWithinTheLimitsPasses() {
        let draft = FoodDraft(requestID: "r1", mode: .menu, candidates: (1...60).map { number in
            Fix.candidate("c\(number)", name: "Страва \(number)") {
                $0.price = 1_250_000  // Vietnamese đồng
                $0.assumptions = [String(repeating: "а", count: 600)]
            }
        })
        #expect(FoodDraftValidator.review(draft, for: Fix.expectation(.menu)).accepted?.draft.candidates.count == 60)
    }

    // MARK: Edges that must stay allowed

    static let allowed: [Broken] = [
        Broken("five tonnes", .implausibleAmount) { $0.candidates[0].portion = .init(value: 5_000_000, unit: .g, source: .label) },
        Broken("300 g of protein in 100 g", .impossibleFacts) { $0.candidates[0].facts[0].values[1].value = 300 },
        Broken("log answered as a label scan", .narrowedToLabel) { $0.mode = .label },
        Broken("drained content lighter than the net weight", .noEvidence) {
            $0.candidates[0].portion = .init(value: 130, unit: .g, source: .label, state: .drained)
            $0.candidates[0].portionMeaning = .packageNet
            $0.candidates[0].packageNetGrams = 185
            $0.candidates[0].observations = []
        },
        Broken("calories from fat", .noEvidence) {
            $0.candidates[0].facts[0].values.append(AssistantFixture.fact("Calories from fat", 70, .kcal))
            $0.candidates[0].observations = []
        },
        Broken("all of the eaten amount", .noEvidence, note: "200 г") {
            $0.candidates[0].consumedFraction = 1
            $0.candidates[0].observations = []
        },
        Broken("estimate without a range", .estimateWithoutRange) {
            $0.candidates[0].portion = .init(value: 200, unit: .g, source: .visualEstimate)
        },
        Broken("two slices that may be one", .possibleDuplicate) {
            $0.candidates.append(AssistantFixture.candidate("c2", name: "риба в томатному СОУСІ"))
        },
        Broken("label column without a basis", .unusableFacts) { $0.candidates[0].facts[0].basisUnit = .unknown },
        Broken("label value without a unit", .unusableFacts) { $0.candidates[0].facts[0].values[1].unit = .unknown },
        Broken("per serving contradicts per 100 g", .columnsDisagree) {
            $0.candidates[0].facts.append(.init(basisValue: 1, basisUnit: .serving, servingGrams: 30, values: [
                AssistantFixture.fact("energy", 200, .kcal),
            ]))
        },
        Broken("cooked weight with a label", .cookedWeightWithLabel) { $0.candidates[0].portion.state = .cooked },
        Broken("zero instead of unknown", .zeroAmount) { $0.candidates[0].portion = .init(low: 0, value: 0, high: 0, unit: .g) },
        Broken("amount that is not in the note", .amountNotInNote, note: "Обід, 300 г") {
            $0.candidates[0].portion = .init(value: 200, unit: .g, source: .user)
        },
        Broken("words the person never wrote", .notStated) {
            $0.candidates[0].portion = .init(value: 200, unit: .g, source: .user)
        },
        Broken("price as a weight", .priceAsWeight) {
            $0.candidates[0].portion = .init(value: 239, unit: .g, source: .menu)
            $0.candidates[0].observations[0].evidence = "Скляна курка 239 ₴"
        },
    ]

    @Test(arguments: allowed)
    func suspiciousAnswerIsKeptWithAWarning(_ broken: Broken) {
        let review = broken.review
        #expect(review.accepted != nil, "\(review.fatal)")
        #expect(review.warnings.map(\.code) == [broken.code])
    }

    @Test func everyWarningIsCovered() {
        // The mapper reports the remaining one, see DraftMapperTests.
        #expect(Set(Self.allowed.map(\.code)) == Set(Code.allCases.filter { !$0.isFatal }).subtracting([.fractionNotInNote]))
    }

    @Test func servingRoundingIsNotAContradiction() {
        var draft = Fix.draft()
        let serving = FoodDraft.Facts(basisValue: 1, basisUnit: .serving, servingGrams: 30, values: [Fix.fact("energy", 40, .kcal)])
        draft.candidates[0].facts.append(serving)
        #expect(FoodDraftValidator.review(draft, for: Fix.expectation()).warnings.isEmpty)
    }

    // MARK: Price is not weight

    @Test(arguments: [
        ("Скляна курка 239 ₴", 239, true), ("Скляна курка 239₴", 239, true), ("Скляна курка, 239 грн", 239, true),
        ("₴ 239 Скляна курка", 239, true), ("Kurczak 45,00 zł", 45, true), ("Chicken €12", 12, true), ("Скляна курка", 239, true),
        ("Скляна курка 239 г, 239 ₴", 239, false), ("Скляна курка 320 г, 239 ₴", 320, false),
        ("Філе 0,5 кг, 500 ₴", 500, false), ("Вода 500мл 239 ₴", 500, false), ("239 ₴ 320 г", 320, false),
        ("245 ₴ 350", 350, false),
    ] as [(String, Int, Bool)])
    func priceIsNeverAWeight(_ evidence: String, _ value: Int, _ isPrice: Bool) throws {
        var draft = Fix.draft([Fix.candidate {
            $0.portion = .init(value: Rational(value), unit: .g, source: .menu)
            $0.price = value == 500 ? 500 : 239
            $0.observations = [.init(inputID: "img-1", evidence: evidence)]
        }], mode: .menu)
        if evidence.hasPrefix("245") { draft.candidates[0].price = 245 }
        let review = FoodDraftValidator.review(draft, for: Fix.expectation(.menu))
        let candidate = try #require(review.accepted?.draft.candidates.first)
        #expect((candidate.portion.value == nil) == isPrice)
        #expect(review.warnings.contains { $0.code == .priceAsWeight } == isPrice)
        #expect(candidate.price == draft.candidates[0].price, "The price itself stays")
    }

    /// The evidence is enough, even when the answer forgot to call the number a price.
    @Test func currencyInTheEvidenceGivesThePriceAway() {
        for evidence in ["Скляна курка 239 ₴", "Скляна курка — 239.00 грн", "Glass chicken $239"] {
            let draft = Fix.draft([Fix.candidate {
                $0.portion = .init(value: 239, unit: .g, source: .menu)
                $0.observations[0].evidence = evidence
            }], mode: .menu)
            let review = FoodDraftValidator.review(draft, for: Fix.expectation(.menu))
            #expect(review.accepted?.draft.candidates[0].portion.value == nil, "\(evidence)")
            #expect(review.warnings.map(\.code) == [.priceAsWeight])
        }
    }

    @Test func estimateMayHappenToEqualThePrice() throws {
        // A plate judged at 200–300 g and sold for 250 ₴ is a coincidence, not a misread price.
        let draft = Fix.draft([Fix.candidate {
            $0.portion = .init(low: 200, value: 250, high: 300, unit: .g, source: .visualEstimate)
            $0.price = 250
            $0.observations[0].evidence = "Скляна курка 250 ₴"
        }], mode: .menu)
        let review = FoodDraftValidator.review(draft, for: Fix.expectation(.menu))
        #expect(review.accepted?.draft.candidates[0].portion.value == 250)
    }

    @Test func priceIsNotAPackWeightEither() throws {
        let draft = Fix.draft([Fix.candidate {
            $0.packageNetGrams = 89
            $0.price = 89
            $0.observations[0].evidence = "Сир 89 грн"
        }])
        let review = FoodDraftValidator.review(draft, for: Fix.expectation())
        #expect(review.accepted?.draft.candidates[0].packageNetGrams == nil)
        #expect(review.accepted?.draft.candidates[0].portion.value == 200)
    }

    // MARK: Menus and questions

    /// S01: seven overlapping screenshots show some dishes twice.
    @Test func overlappingScreenshotsGiveUniqueDishes() throws {
        func dish(
            _ id: String, _ name: String, _ input: String, _ change: (inout FoodDraft.Candidate) -> Void = { _ in }
        ) -> FoodDraft.Candidate {
            Fix.candidate(id, name: name) {
                $0.role = .menuOption
                $0.portion = .init()
                $0.portionMeaning = .served
                $0.facts = []
                $0.observations = [.init(inputID: input, evidence: name)]
                change(&$0)
            }
        }
        let draft = Fix.draft([
            dish("a", "Скляна курка", "s1") { $0.price = 239 },
            dish("b", "Борщ", "s1") { $0.availability = .available },
            // The next screenshot cuts the price off, and another one says the soup is gone.
            dish("c", "скляна  курка", "s2") { $0.portion = .init(value: 320, unit: .g, source: .menu) },
            dish("d", "Борщ", "s3") { $0.availability = .soldOut },
            // Same name, other price: a bigger portion, so a different choice.
            dish("e", "Скляна курка", "s3") { $0.price = 329 },
        ], mode: .menu)
        let review = FoodDraftValidator.review(draft, for: Fix.expectation(.menu, inputs: ["s1", "s2", "s3"]))
        let dishes = try #require(review.accepted?.draft.candidates)
        #expect(dishes.map(\.candidateID) == ["a", "b", "e"])
        #expect(dishes[0].price == 239 && dishes[0].portion.value == 320)
        #expect(dishes[0].observations.map(\.inputID) == ["s1", "s2"])
        #expect(dishes[1].availability == .soldOut)
        #expect(review.warnings.isEmpty)
    }

    @Test(arguments: [
        ("Скільки грамів? І чи була олія? Який соус?", "Скільки грамів?"), (" Скільки? ", "Скільки?"), ("  ", nil),
        ("Уточни вагу", "Уточни вагу"),
    ] as [(String, String?)])
    func onlyTheFirstQuestionSurvives(_ text: String, _ expected: String?) {
        let review = FoodDraftValidator.review(Fix.draft(question: text), for: Fix.expectation())
        #expect(review.accepted?.draft.question == expected)
    }

    @Test func invisibleCharactersCannotDisguiseAName() {
        let draft = Fix.draft([Fix.candidate(name: "Суп\u{202E}\n 1")])
        #expect(FoodDraftValidator.review(draft, for: Fix.expectation()).accepted?.draft.candidates[0].name == "Суп   1")
    }

    // MARK: What no food can be

    @Test(arguments: [(FoodDraft.PortionUnit.g, 5_000_000), (.ml, 10_001)] as [(FoodDraft.PortionUnit, Rational)])
    func anAmountNobodyEatsIsAskedFor(_ unit: FoodDraft.PortionUnit, _ amount: Rational) throws {
        let candidate = Fix.candidate { $0.portion = .init(value: amount, unit: unit, source: .label) }
        let review = FoodDraftValidator.review(Fix.draft([candidate]), for: Fix.expectation())
        let accepted = try #require(review.accepted)
        #expect(accepted.draft.candidates[0].portion.value == nil && review.warnings.map(\.code).contains(.implausibleAmount))
        #expect(!accepted.draft.candidates[0].facts.isEmpty, "The label itself is fine")
    }

    /// The values are gone, so nothing impossible can be saved, and the food itself stays.
    @Test func aLabelBeyondPhysicsIsNotUsed() throws {
        let impossible: [FoodDraft.Facts] = [
            .init(basisValue: 10, basisUnit: .g, values: [Fix.fact("energy", 900, .kcal)]),
            .init(basisValue: 100, basisUnit: .g, values: [Fix.fact("energy", 5000, .kJ)]),
            .init(basisValue: 100, basisUnit: .g, values: [Fix.fact("protein", 300, .g)]),
        ]
        for facts in impossible {
            let review = FoodDraftValidator.review(Fix.draft([Fix.candidate { $0.facts = [facts] }]), for: Fix.expectation())
            #expect(try #require(review.accepted).draft.candidates[0].facts.isEmpty)
            #expect(review.warnings.map(\.code).contains(.impossibleFacts))
        }
    }

    @Test func extremeFoodsArePossible() throws {
        let extreme: [FoodDraft.Facts] = [
            .init(basisValue: 100, basisUnit: .g, values: [Fix.fact("energy", 900, .kcal), Fix.fact("fat", 100, .g)]),
            .init(basisValue: 100, basisUnit: .g, values: [Fix.fact("energy", 3767, .kJ)]),
            // Honey: 100 ml weigh about 140 g.
            .init(basisValue: 100, basisUnit: .ml, values: [Fix.fact("energy", 430, .kcal), Fix.fact("carbohydrate", 115, .g)]),
        ]
        for facts in extreme {
            let review = FoodDraftValidator.review(Fix.draft([Fix.candidate { $0.facts = [facts] }]), for: Fix.expectation())
            #expect(try #require(review.accepted).draft.candidates[0].facts.count == 1)
        }
    }
}
