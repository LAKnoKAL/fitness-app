import Foundation

/// One thing wrong with an answer.
public struct FoodDraftIssue: Sendable, Hashable, Codable {
    public enum Code: String, Sendable, Hashable, Codable, CaseIterable {
        case requestMismatch, modeMismatch, outOfScope, nothingFound
        case tooManyItems, textTooLong, missingName, invalidCandidateID, duplicateCandidateID, unknownInput
        case negativeNumber, numberOutOfBounds, rangeOutOfOrder, fractionOutOfRange
        /// A fraction of an amount that already is the eaten part would be applied twice.
        case fractionOfEatenAmount
        case incoherentUnit, incoherentBasis
        /// The stated portion and the stated package contradict each other.
        case packageMismatch

        /// A log or correction was answered as a plain label scan.
        case narrowedToLabel
        /// A price was given as a weight. The amount was removed.
        case priceAsWeight
        /// Something was attributed to the person who never said it. The claim was removed.
        case notStated
        /// The amount attributed to the person does not appear in the note.
        case amountNotInNote
        /// The fraction is the assistant's own reading of the note, kept as the decimal it gave.
        case fractionNotInNote
        case zeroAmount, estimateWithoutRange, noEvidence, possibleDuplicate
        /// More than anybody eats at once. The amount was removed.
        case implausibleAmount
        /// More energy or nutrients than that much food can hold. The label column was removed.
        case impossibleFacts
        /// A label column whose basis or units were not readable.
        case unusableFacts
        /// Per 100 g and per serving do not describe the same food. The first usable column is taken.
        case columnsDisagree
        /// A cooked weight next to a label, which usually describes the product as sold.
        case cookedWeightWithLabel

        /// Fatal means the whole answer is discarded and manual review opens.
        public var isFatal: Bool {
            switch self {
            case .requestMismatch, .modeMismatch, .outOfScope, .nothingFound, .tooManyItems, .textTooLong, .missingName,
                 .invalidCandidateID, .duplicateCandidateID, .unknownInput, .negativeNumber, .numberOutOfBounds,
                 .rangeOutOfOrder, .fractionOutOfRange, .fractionOfEatenAmount, .incoherentUnit, .incoherentBasis,
                 .packageMismatch: true
            case .narrowedToLabel, .priceAsWeight, .notStated, .amountNotInNote, .fractionNotInNote, .zeroAmount,
                 .estimateWithoutRange, .noEvidence, .possibleDuplicate, .implausibleAmount, .impossibleFacts,
                 .unusableFacts, .columnsDisagree, .cookedWeightWithLabel: false
            }
        }
    }

    public let code: Code
    /// `nil` when the issue is about the answer as a whole.
    public let candidateID: String?

    init(_ code: Code, _ candidateID: String? = nil) {
        self.code = code
        self.candidateID = candidateID
    }
}

/// What an answer may refer to, taken from the request that waits for it.
public struct FoodDraftExpectation: Sendable, Hashable {
    public let requestID: String
    public let mode: AssistantMode
    public let inputIDs: Set<String>
    public let note: String?

    init(requestID: String, mode: AssistantMode, inputIDs: Set<String>, note: String?) {
        self.requestID = requestID
        self.mode = mode
        self.inputIDs = inputIDs
        self.note = note
    }

    public init(_ request: FoodAnalysisRequest) {
        self.init(
            requestID: request.wireID, mode: request.mode, inputIDs: Set(request.inputs.map(\.id)), note: request.note
        )
    }
}

/// An answer that passed every check, without the claims nobody backed up.
///
/// Only the validator makes one and `DraftMapper` takes nothing else, so an unchecked answer cannot become food.
public struct ValidatedFoodDraft: Sendable, Hashable {
    public let draft: FoodDraft
    public let expectation: FoodDraftExpectation
    public let warnings: [FoodDraftIssue]

    fileprivate init(draft: FoodDraft, expectation: FoodDraftExpectation, warnings: [FoodDraftIssue]) {
        self.draft = draft
        self.expectation = expectation
        self.warnings = warnings
    }
}

public struct FoodDraftReview: Sendable, Hashable {
    /// `nil` as soon as anything fatal was found.
    public let accepted: ValidatedFoodDraft?
    public let fatal: [FoodDraftIssue]
    public let warnings: [FoodDraftIssue]
}

/// Checks that an answer makes sense and only claims what the request can support. A schema cannot do that.
public enum FoodDraftValidator {
    /// Never tighter than the checks on the server, except for names. An answer it let through has been paid for.
    public enum Limits {
        /// Several menu pages fit. More than that is noise.
        public static let candidates = 60
        /// Longest list inside a candidate.
        public static let listItems = 60
        public static let idLength = 64
        public static let nameLength = 200
        public static let textLength = 600
        /// Prices in some currencies have seven digits. No weight or label value comes near this.
        public static let number: Rational = 10_000_000
        /// Grams or millilitres of one food. A whole cake for a party fits, five tonnes do not.
        public static let portion: Rational = 10_000
    }

    public static func review(_ draft: FoodDraft, for expectation: FoodDraftExpectation) -> FoodDraftReview {
        var inspection = Inspection(expectation: expectation)
        let cleaned = inspection.clean(draft)
        let fatal = inspection.issues.filter(\.code.isFatal)
        let warnings = inspection.issues.filter { !$0.code.isFatal }
        return FoodDraftReview(
            accepted: fatal.isEmpty
                ? ValidatedFoodDraft(draft: cleaned, expectation: expectation, warnings: warnings) : nil,
            fatal: fatal, warnings: warnings
        )
    }
}

private struct Inspection {
    typealias Limits = FoodDraftValidator.Limits

    let expectation: FoodDraftExpectation
    let note: TextAmounts?
    private(set) var issues: [FoodDraftIssue] = []

    init(expectation: FoodDraftExpectation) {
        self.expectation = expectation
        note = expectation.note.map(TextAmounts.init)
    }

    private mutating func report(_ code: FoodDraftIssue.Code, _ candidate: FoodDraft.Candidate? = nil) {
        // An identifier can be as broken as the rest of the answer, so it is quoted only up to the limit.
        let issue = FoodDraftIssue(code, candidate.map { String($0.candidateID.prefix(Limits.idLength)) })
        if !issues.contains(issue) { issues.append(issue) }
    }

    // MARK: Whole answer

    mutating func clean(_ draft: FoodDraft) -> FoodDraft {
        if draft.requestID != expectation.requestID { report(.requestMismatch) }
        guard checkMode(draft) else { return draft }
        guard draft.candidates.count <= Limits.candidates, draft.warnings.count <= Limits.listItems else {
            report(.tooManyItems)
            return draft
        }
        if draft.candidates.isEmpty { report(.nothingFound) }
        if (draft.warnings + [draft.question ?? ""]).contains(where: { $0.count > Limits.textLength }) {
            report(.textTooLong)
        }

        var cleaned = draft
        // At most one question, whatever was packed into the text.
        if let question = draft.question?.trimmingCharacters(in: .whitespacesAndNewlines) {
            let end = question.firstIndex(of: "?") ?? question.endIndex
            cleaned.question = question.isEmpty ? nil : String(question[..<end]) + (end < question.endIndex ? "?" : "")
        }
        var seen: Set<String> = []
        for candidate in draft.candidates where !seen.insert(candidate.candidateID).inserted {
            report(.duplicateCandidateID, candidate)
        }
        cleaned.candidates = mergingRepeats(draft.candidates.map { check($0) })
        return cleaned
    }

    private mutating func checkMode(_ draft: FoodDraft) -> Bool {
        switch draft.mode {
        case .outOfScope:
            // A refusal to treat this as food cannot also bring food along.
            report(draft.candidates.isEmpty ? .outOfScope : .modeMismatch)
            return false
        case .label where expectation.mode == .log || expectation.mode == .correction:
            report(.narrowedToLabel)
        default:
            guard draft.mode.rawValue == expectation.mode.rawValue else {
                report(.modeMismatch)
                return false
            }
        }
        return true
    }

    /// Overlapping menu screenshots show one dish twice, so equal options become one. Elsewhere two equal names
    /// may well be two helpings, and only the person can tell.
    private mutating func mergingRepeats(_ candidates: [FoodDraft.Candidate]) -> [FoodDraft.Candidate] {
        var result: [FoodDraft.Candidate] = []
        var positions: [[String]: [Int]] = [:]
        for candidate in candidates {
            let words = TextNormalizer.words(candidate.name)
            let name = words.isEmpty ? [candidate.name] : words
            let earlier = positions[name] ?? []
            if expectation.mode == .menu,
               let (index, merged) = earlier.lazy.compactMap({ index in
                   result[index].merged(with: candidate).map { (index, $0) }
               }).first {
                result[index] = merged
                continue
            }
            if expectation.mode != .menu, !earlier.isEmpty { report(.possibleDuplicate, candidate) }
            positions[name, default: []].append(result.count)
            result.append(candidate)
        }
        return result
    }

    // MARK: One candidate

    private mutating func check(_ candidate: FoodDraft.Candidate) -> FoodDraft.Candidate {
        checkTexts(candidate)
        checkNumbers(candidate)
        checkUnits(candidate)
        checkPackage(candidate)
        checkEvidence(candidate)
        return withoutUnsupportedClaims(candidate)
    }

    private mutating func checkTexts(_ candidate: FoodDraft.Candidate) {
        if candidate.candidateID.isEmpty || candidate.candidateID.count > Limits.idLength {
            report(.invalidCandidateID, candidate)
        }
        if candidate.printableName.isEmpty { report(.missingName, candidate) }
        let facts = candidate.facts.flatMap(\.values)
        let texts = candidate.observations.map(\.evidence) + candidate.assumptions + facts.map(\.visibleText)
        let labels = [candidate.name, candidate.currency ?? ""] + facts.map(\.nutrient)
        if texts.contains(where: { $0.count > Limits.textLength })
            || labels.contains(where: { $0.count > Limits.nameLength }) { report(.textTooLong, candidate) }
        let lists = [candidate.facts.count, candidate.observations.count, candidate.assumptions.count]
            + candidate.facts.map(\.values.count)
        if lists.contains(where: { $0 > Limits.listItems }) { report(.tooManyItems, candidate) }
    }

    private mutating func checkNumbers(_ candidate: FoodDraft.Candidate) {
        let range = [candidate.portion.low, candidate.portion.value, candidate.portion.high].compactMap { $0 }
        let others = [candidate.price, candidate.packageNetGrams, candidate.piecesPerPackage]
            + candidate.facts.flatMap { [$0.basisValue, $0.servingGrams] + $0.values.map(\.value) }
        let numbers = range + others.compactMap { $0 }
        if numbers.contains(where: \.isNegative) { report(.negativeNumber, candidate) }
        if numbers.contains(where: { $0 > Limits.number }) { report(.numberOutOfBounds, candidate) }
        if zip(range, range.dropFirst()).contains(where: { $0 > $1 }) { report(.rangeOutOfOrder, candidate) }
        guard let fraction = candidate.consumedFraction else { return }
        if fraction.isNegative || fraction > 1 { report(.fractionOutOfRange, candidate) }
        // All of the eaten amount is still the eaten amount. Any other fraction would shrink it twice.
        if candidate.portionMeaning == .consumed, fraction != 1 { report(.fractionOfEatenAmount, candidate) }
    }

    private mutating func checkUnits(_ candidate: FoodDraft.Candidate) {
        let portion = candidate.portion
        if portion.unit == .fractionOfBatch, let most = portion.high ?? portion.value, most > 1 {
            report(.incoherentUnit, candidate)
        }
        for column in candidate.facts {
            // "Per 100 servings" is a per-100-g column with the wrong unit.
            let countsThings = [.serving, .piece, .package].contains(column.basisUnit)
            if let basis = column.basisValue, basis.isZero || (countsThings && basis >= 100) {
                report(.incoherentBasis, candidate)
            }
            if column.servingGrams?.isZero == true { report(.incoherentBasis, candidate) }
            for fact in column.values {
                let nutrient = NutrientID(draftName: fact.nutrient)
                let isEnergyUnit = fact.unit == .kcal || fact.unit == .kJ
                let isAmountUnit = [.g, .mg, .ug, .iu].contains(fact.unit)
                // "Calories from fat" is a real line, so only nutrients the app knows are held to their unit.
                if nutrient == .energy ? isAmountUnit : isEnergyUnit && nutrient.customName == nil {
                    report(.incoherentUnit, candidate)
                }
            }
        }
        if candidate.facts.contains(where: \.isUnreadable) { report(.unusableFacts, candidate) }
        if columnsDisagree(candidate) { report(.columnsDisagree, candidate) }
        if !candidate.facts.isEmpty, portion.unit == .g, portion.state == .cooked || portion.state == .asPrepared {
            report(.cookedWeightWithLabel, candidate)
        }
    }

    private func columnsDisagree(_ candidate: FoodDraft.Candidate) -> Bool {
        let serving = candidate.facts.compactMap(\.servingGrams).first
        let energies = candidate.facts.compactMap { column -> Rational? in
            guard let basis = column.basis, let energy = column.kilocalories else { return nil }
            let grams: Rational? = switch basis.unit {
            case .gram: basis.amount
            case .serving: serving.map { $0 * basis.amount }
            default: nil
            }
            return grams.flatMap { (energy * 100).divided(by: $0) }
        }
        guard let low = energies.min(), let high = energies.max() else { return false }
        return EnergyResolver.isMaterial(low, high, basis: .per100g)
    }

    private mutating func checkPackage(_ candidate: FoodDraft.Candidate) {
        let net = candidate.packageNetGrams, pieces = candidate.piecesPerPackage
        if net?.isZero == true || pieces?.isZero == true { report(.packageMismatch, candidate) }
        guard candidate.portionMeaning == .packageNet, let value = candidate.portion.value else { return }
        switch candidate.portion.unit {
        case .g:
            guard let net else { return }
            // Drained content is lighter than the printed net weight. Otherwise allow for rounding only.
            let agrees = candidate.portion.state == .drained ? value <= net : (value - net).magnitude <= net / 100
            if !agrees { report(.packageMismatch, candidate) }
        case .piece:
            if let pieces, pieces != value { report(.packageMismatch, candidate) }
        default:
            return
        }
    }

    private mutating func checkEvidence(_ candidate: FoodDraft.Candidate) {
        let isKnown = { [expectation] (id: String) in
            expectation.inputIDs.contains(id) || (id == FoodAnalysisRequest.noteInputID && expectation.note != nil)
        }
        if !candidate.observations.allSatisfy({ isKnown($0.inputID) }) { report(.unknownInput, candidate) }
        if candidate.observations.isEmpty { report(.noEvidence, candidate) }
    }

    // MARK: Claims

    /// Removes what the evidence contradicts or nobody said. What is left stays usable, and what is gone reads
    /// as unknown, so the app asks instead of guessing.
    private mutating func withoutUnsupportedClaims(_ original: FoodDraft.Candidate) -> FoodDraft.Candidate {
        var candidate = original
        candidate.name = original.printableName

        if [.g, .ml].contains(original.portion.unit), let most = original.portion.high ?? original.portion.value,
           most > Limits.portion {
            report(.implausibleAmount, original)
            candidate.portion.forgetAmount()
        }
        candidate.facts.removeAll { !$0.isPossible }
        if candidate.facts.count < original.facts.count { report(.impossibleFacts, original) }

        let evidence = original.observations.map { TextAmounts($0.evidence) } + [note].compactMap { $0 }
        if [.g, .ml].contains(original.portion.unit), !isEstimate(original),
           isPrice(original.portion.value, price: original.price, evidence: evidence) {
            report(.priceAsWeight, original)
            candidate.portion.forgetAmount()
        }
        if isPrice(original.packageNetGrams, price: original.price, evidence: evidence) {
            report(.priceAsWeight, original)
            candidate.packageNetGrams = nil
        }
        if candidate.portion.value?.isZero == true {
            report(.zeroAmount, original)
            candidate.portion.forgetAmount()
        }
        if let note {
            // "З'їв банан" means one banana, so a single piece needs no number in the note.
            if candidate.portion.source == .user, let value = candidate.portion.value, value != 1,
               !note.mentions(value) {
                report(.amountNotInNote, original)
                candidate.portion.source = .unknown
            }
        } else {
            if candidate.portion.source == .user {
                report(.notStated, original)
                candidate.portion.forgetAmount()
            }
            if candidate.consumedFraction != nil {
                report(.notStated, original)
                candidate.consumedFraction = nil
            }
        }
        if candidate.portionMeaning == .consumed { candidate.consumedFraction = nil }
        if candidate.portion.source == .visualEstimate, candidate.portion.value != nil, !isEstimate(candidate) {
            report(.estimateWithoutRange, original)
        }
        return candidate
    }

    /// An estimate that comes with a real range was not copied from a price tag.
    private func isEstimate(_ candidate: FoodDraft.Candidate) -> Bool {
        guard let low = candidate.portion.low, let high = candidate.portion.high else { return false }
        return candidate.portion.source == .visualEstimate && low < high
    }

    /// "239 ₴" is never 239 g. The number is a price when the evidence shows it next to a currency, or when it
    /// repeats the price, and nothing shows it as a weight.
    private func isPrice(_ value: Rational?, price: Rational?, evidence: [TextAmounts]) -> Bool {
        guard let value, !evidence.contains(where: { $0.weights.contains(value) }) else { return false }
        return value == price || evidence.contains { $0.prices.contains(value) }
    }
}

extension FoodDraft.Portion {
    fileprivate mutating func forgetAmount() {
        low = nil
        value = nil
        high = nil
        source = .unknown
    }
}

extension FoodDraft.Candidate {
    /// Without line breaks and invisible characters, which could make one name look like another.
    fileprivate var printableName: String {
        name.components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One option from two views of the same dish, or `nil` when they differ in price or size and are variants.
    fileprivate func merged(with other: FoodDraft.Candidate) -> FoodDraft.Candidate? {
        guard price == nil || other.price == nil || price == other.price,
              portion.value == nil || other.portion.value == nil
                || (portion.value == other.portion.value && portion.unit == other.portion.unit) else { return nil }
        var result = self
        if price == nil {
            result.price = other.price
            result.currency = other.currency
        }
        if portion.value == nil {
            result.portion = other.portion
            result.portionMeaning = other.portionMeaning
        }
        // One screenshot saying "sold out" is enough not to offer it.
        if other.availability == .soldOut || availability == .unknown { result.availability = other.availability }
        if facts.isEmpty { result.facts = other.facts }
        result.observations += other.observations
        result.assumptions += other.assumptions.filter { !assumptions.contains($0) }
        if dairy == .unknown || other.dairy == .explicit { result.dairy = other.dairy }
        return result
    }
}

extension FoodDraft.Facts {
    /// Quantity the column refers to, or `nil` when it was not readable. "Per serving" means one serving.
    var basis: Measure? {
        switch basisUnit {
        case .g: basisValue.map { Measure($0, .gram) }
        case .ml: basisValue.map { Measure($0, .milliliter) }
        case .serving: Measure(basisValue ?? 1, .serving)
        case .piece: Measure(basisValue ?? 1, .piece)
        case .package: Measure(basisValue ?? 1, .package)
        case .unknown: nil
        }
    }

    var hasValues: Bool { values.contains { $0.value != nil } }

    /// 100 g cannot hold 300 g of protein, or more energy than pure fat. A litre can weigh more than a kilogram.
    fileprivate var isPossible: Bool {
        guard let basis, basis.unit == .gram || basis.unit == .milliliter else { return true }
        let weight = basis.unit == .gram ? basis.amount : basis.amount * Rational(3, 2)
        return values.allSatisfy { fact in
            guard let value = fact.value else { return true }
            switch fact.unit {
            case .kcal: return value <= weight * Rational(95, 10)
            case .kJ: return value <= weight * Rational(95, 10) * UnitConverter.kilojoulesPerKilocalorie
            // Printed values are rounded, so a little more than everything is still possible.
            case .g: return value <= weight * Rational(101, 100)
            default: return true
            }
        }
    }

    fileprivate var kilocalories: Rational? {
        values.first { $0.unit == .kcal && $0.value != nil && NutrientID(draftName: $0.nutrient) == .energy }?.value
    }

    fileprivate var isUnreadable: Bool {
        hasValues && (basis == nil || values.contains { $0.value != nil && $0.unit == .unknown })
    }
}
