import Foundation

/// A stand-in for a real provider in tests and demos. It applies a few fixed rules to the note and the recognised
/// text on the phone, sends nothing, and cannot see pictures. It is not a model and says so in every answer.
public struct MockInterpreter: FoodInterpreting {
    public enum Script: Sendable, Hashable {
        case read
        /// Fails the way a real provider can.
        case fail(InterpreterError)
        /// Gives these bytes to any request, for broken or hostile answers.
        case answer(Data)
    }

    public let descriptor = ProviderDescriptor.mock
    private let script: Script

    public init(_ script: Script = .read) { self.script = script }

    public func interpret(_ request: FoodAnalysisRequest) async throws -> InterpretedAnswer {
        switch script {
        case .read: InterpretedAnswer(MockReading(request).draft.json)
        case .fail(let error): throw error
        case .answer(let data): InterpretedAnswer(data)
        }
    }
}

private struct MockReading {
    static let remark = "Mock reading with fixed rules. No model was used."

    let request: FoodAnalysisRequest
    /// Recognised lines with the input they came from.
    let lines: [FoodDraft.Observation]

    init(_ request: FoodAnalysisRequest) {
        self.request = request
        lines = request.inputs.flatMap { input -> [FoodDraft.Observation] in
            guard case .text(let text) = input.content else { return [] }
            return text.split(whereSeparator: \.isNewline).map { Self.observation(String($0), in: input.id) }
        }
    }

    var draft: FoodDraft {
        let found = request.mode == .menu ? options : foods
        let candidates = found.prefix(FoodDraftValidator.Limits.candidates).enumerated().map { index, candidate in
            var copy = candidate
            copy.candidateID = "c\(index + 1)"
            return copy
        }
        let isAmountMissing = request.mode != .menu
            && candidates.contains { $0.portionMeaning != .consumed && $0.consumedFraction == nil }
        return FoodDraft(
            requestID: request.wireID, mode: FoodDraft.Mode(rawValue: request.mode.rawValue) ?? .outOfScope,
            candidates: candidates, question: isAmountMissing ? question : nil, warnings: [Self.remark]
        )
    }

    private var question: String {
        switch request.language {
        case .ukrainian: "Скільки з цього було з'їдено?"
        case .english: "How much of this was eaten?"
        }
    }

    // MARK: Menu

    /// A line with a price is a dish. Its name is in front of the numbers.
    private var options: [FoodDraft.Candidate] {
        lines.compactMap { line in
            let amounts = TextAmounts(line.evidence)
            let name = Self.leadingWords(of: line.evidence)
            guard let price = amounts.prices.filter(Self.isUsable).min(), !name.isEmpty else { return nil }
            let weight = amounts.weights.filter(Self.isUsable).min()
            let isSoldOut = Self.soldOut.contains { TextNormalizer.normalize(line.evidence).contains($0) }
            return FoodDraft.Candidate(
                candidateID: "", name: name, role: .menuOption, availability: isSoldOut ? .soldOut : .available,
                price: price, currency: Self.currency(in: line.evidence),
                portion: FoodDraft.Portion(value: weight, unit: weight == nil ? .unknown : .g, source: .menu),
                portionMeaning: .served, dairy: Self.dairy(in: line.evidence), observations: [line]
            )
        }
    }

    // MARK: Log, label and correction

    private var foods: [FoodDraft.Candidate] {
        let note = request.note ?? ""
        // All label text describes one product: the front and the back of a pack are two views of it.
        guard var product = labelledProduct else {
            return note.split(whereSeparator: { ",;\n".contains($0) }).compactMap { noted(String($0)) }
        }
        guard !note.isEmpty else { return [product] }
        product.observations.append(Self.observation(note, in: FoodAnalysisRequest.noteInputID))
        let amounts = TextAmounts(note)
        if let weight = amounts.weights.filter(Self.isUsable).min() {
            product.portion = FoodDraft.Portion(value: weight, unit: .g, source: .user)
            product.portionMeaning = .consumed
        } else if let fraction = amounts.fractions.min() ?? (amounts.saysWhole ? 1 : nil) {
            product.consumedFraction = fraction
        }
        return [product]
    }

    private var labelledProduct: FoodDraft.Candidate? {
        var column = FoodDraft.Facts()
        var net: Rational?
        var name: String?
        for line in lines {
            let amounts = TextAmounts(line.evidence)
            let words = Self.leadingWords(of: line.evidence)
            let nutrient = NutrientID(draftName: words)
            if nutrient.customName == nil, !words.isEmpty {
                column.values += Self.facts(nutrient, in: line.evidence)
            } else if amounts.weights.contains(100), column.basisValue == nil {
                column.basisValue = 100
                column.basisUnit = TextNormalizer.words(line.evidence).contains { ["ml", "мл"].contains($0) } ? .ml : .g
            }
            if TextNormalizer.words(line.evidence).contains(where: Self.netWords.contains) {
                net = net ?? amounts.weights.filter { $0 != 100 && $0.isPositive && Self.isUsable($0) }.max()
            } else if name == nil, nutrient.customName != nil, words.count > 2, amounts.numbers.isEmpty {
                name = words
            }
        }
        // Without a line that looks like a name, the first readable one has to do.
        let readable = lines.map(\.evidence).first { $0.contains(where: \.isLetter) }
        guard !column.values.isEmpty || net != nil, let name = name ?? readable else { return nil }
        return FoodDraft.Candidate(
            candidateID: "", name: Self.clipped(name), role: .packagedProduct,
            portion: FoodDraft.Portion(value: net, unit: net == nil ? .unknown : .g, source: .label, state: .asSold),
            portionMeaning: net == nil ? .unknown : .packageNet, packageNetGrams: net,
            facts: column.values.isEmpty ? [] : [column],
            observations: Array(lines.prefix(FoodDraftValidator.Limits.listItems - 1))
        )
    }

    /// "200 г риби", "2 банани" or "половина піци".
    private func noted(_ part: String) -> FoodDraft.Candidate? {
        let amounts = TextAmounts(part)
        let words = TextNormalizer.words(part).filter { word in
            word.count > 2 && word.allSatisfy { $0.isLetter || $0 == "-" || $0 == "'" }
        }
        guard !words.isEmpty else { return nil }
        var candidate = FoodDraft.Candidate(
            candidateID: "", name: Self.clipped(words.joined(separator: " ")), role: .mealComponent,
            portion: FoodDraft.Portion(source: .user), portionMeaning: .consumed, dairy: Self.dairy(in: part),
            observations: [Self.observation(part, in: FoodAnalysisRequest.noteInputID)]
        )
        if let weight = amounts.weights.filter(Self.isUsable).min() {
            candidate.portion.value = weight
            candidate.portion.unit = .g
        } else if let fraction = amounts.fractions.min() {
            candidate.portion = FoodDraft.Portion(value: 1, unit: .serving, source: .user)
            candidate.portionMeaning = .served
            candidate.consumedFraction = fraction
        } else if let count = amounts.numbers.first(where: { $0.isWhole && $0.isPositive && Self.isUsable($0) }) {
            candidate.portion.value = count
            candidate.portion.unit = .piece
        } else {
            candidate.portionMeaning = .unknown
            candidate.portion.source = .unknown
        }
        return candidate
    }

    // MARK: Words

    private static func observation(_ text: String, in inputID: String) -> FoodDraft.Observation {
        FoodDraft.Observation(inputID: inputID, evidence: String(text.prefix(FoodDraftValidator.Limits.textLength)))
    }

    private static func isUsable(_ value: Rational) -> Bool { value <= FoodDraftValidator.Limits.number }

    private static func clipped(_ name: String) -> String { String(name.prefix(FoodDraftValidator.Limits.nameLength)) }

    private static func leadingWords(of line: String) -> String {
        clipped(String(line.prefix { !$0.isNumber && !"₴$€£".contains($0) }))
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters).union(.controlCharacters))
    }

    private static func facts(_ nutrient: NutrientID, in line: String) -> [FoodDraft.Fact] {
        let words = TextNormalizer.words(line)
        return zip(words, words.dropFirst()).compactMap { number, unit in
            guard let value = Rational(canonical: number.replacingOccurrences(of: ",", with: ".")), isUsable(value),
                  let unit = factUnits[unit],
                  (unit == .kcal || unit == .kJ) == (nutrient == .energy) else { return nil }
            return FoodDraft.Fact(
                nutrient: nutrient.rawValue, value: value, unit: unit, qualifier: .equals,
                visibleText: String(line.prefix(FoodDraftValidator.Limits.textLength))
            )
        }
    }

    private static func currency(in line: String) -> String? {
        let text = TextNormalizer.normalize(line)
        let signs = [("₴", "UAH"), ("грн", "UAH"), ("zł", "PLN"), ("€", "EUR"), ("$", "USD")]
        return signs.first { text.contains($0.0) }?.1
    }

    private static func dairy(in text: String) -> FoodDraft.Dairy {
        let words = TextNormalizer.words(text)
        return words.contains { word in dairyStems.contains { word.hasPrefix($0) } } ? .explicit : .unknown
    }

    private static let soldOut = ["немає", "закінчи", "недоступ", "sold out", "unavailable", "brak", "wyprzedan"]
    private static let netWords: Set<String> = ["netto", "нетто", "net", "маса", "вага", "masa", "waga"]
    private static let dairyStems = [
        "сир", "вершк", "молок", "молоч", "сметан", "йогурт", "cheese", "cream", "milk", "śmietan", "mlek",
    ]
    private static let factUnits: [String: FoodDraft.FactUnit] = [
        "kcal": .kcal, "ккал": .kcal, "kj": .kJ, "кдж": .kJ, "g": .g, "г": .g, "mg": .mg, "мг": .mg,
        "µg": .ug, "μg": .ug, "мкг": .ug,
    ]
}
