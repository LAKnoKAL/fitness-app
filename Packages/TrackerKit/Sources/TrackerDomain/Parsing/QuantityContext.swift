/// Tokens of one note together with the questions both steps of the quantity parser ask about them.
struct QuantityContext {
    let text: TokenizedText
    let clauses: [Range<Int>]
    /// Tokens of dates, times and meals.
    let isMoment: [Bool]
    /// "На роботі", "в кафе", "at home": says where, not what.
    private let isPlace: [Bool]
    /// Tokens that turned out to be part of an amount, a price or a percentage.
    private(set) var isUsed: [Bool]
    /// The "can" of "1 coke can", which on its own is a verb.
    var compoundPacks: Set<Int> = []

    var tokens: [TextToken] { text.tokens }

    init(_ text: TokenizedText) {
        self.text = text
        let moments = MomentLexer.pieces(in: text)
        var isMoment = Array(repeating: false, count: text.tokens.count)
        for piece in moments { for index in piece.tokens { isMoment[index] = true } }
        self.isMoment = isMoment
        isUsed = Array(repeating: false, count: text.tokens.count)
        clauses = ClauseSplitter.clauses(of: text.tokens, keeping: moments.map(\.tokens))
        isPlace = Self.places(in: text.tokens, clauses, isMoment)
    }

    private static func places(in tokens: [TextToken], _ clauses: [Range<Int>], _ isMoment: [Bool]) -> [Bool] {
        var isPlace = Array(repeating: false, count: tokens.count)
        func word(_ index: Int) -> String { tokens.indices.contains(index) && tokens[index].kind == .word ? tokens[index].folded : "" }
        for index in tokens.indices {
            if FoodWords.placesAlone.contains(word(index)) { isPlace[index] = true }
            guard FoodWords.places.contains(word(index)) else { continue }
            // "В новому кафе", "at the office"
            let start = (1...3).lazy.map { index - $0 }.prefix { !word($0).isEmpty }.first { FoodWords.beforePlaces.contains(word($0)) }
            if let start { for position in start...index { isPlace[position] = true } }
        }
        // "В Пузатій хаті з'їв борщ": what stands before the verb says where, whatever its name is.
        for clause in clauses {
            let start = clause.first { !isMoment[$0] && !["я", "ми", "i", "we", "ja"].contains(word($0)) } ?? clause.lowerBound
            guard ["на", "в", "у", "at", "in", "na", "w"].contains(word(start)) else { continue }
            let verb = (start + 1..<min(start + 6, clause.upperBound)).prefix { !word($0).isEmpty }.first { EatingVerbs.contains(tokens[$0].text) }
            if let verb { for position in start..<verb where !isMoment[position] { isPlace[position] = true } }
        }
        return isPlace
    }

    mutating func use(_ range: Range<Int>) { for index in range { isUsed[index] = true } }

    // MARK: Single tokens. An index outside the text is simply "not that".

    /// Word without Polish diacritics, or "" when there is none.
    func word(_ index: Int) -> String {
        tokens.indices.contains(index) && tokens[index].kind == .word ? tokens[index].folded : ""
    }

    func isWord(_ index: Int, _ words: Set<String>) -> Bool { words.contains(word(index)) }

    func isSymbol(_ index: Int, _ symbols: Set<String>) -> Bool {
        tokens.indices.contains(index) && tokens[index].isSymbol(symbols)
    }

    func isNumber(_ index: Int) -> Bool { tokens.indices.contains(index) && tokens[index].kind == .number }

    func isCurrency(_ index: Int) -> Bool { tokens.indices.contains(index) && CurrencyLexicon.isCurrency(tokens[index]) }

    func isEatingVerb(_ index: Int) -> Bool {
        tokens.indices.contains(index) && EatingVerbs.contains(tokens[index].text)
    }

    /// "Не доїв", "didn't eat", "nie zjadłem"
    func isDeniedEating(_ index: Int) -> Bool {
        guard isWord(index, ["не", "nie", "didn't", "not", "haven't"]), tokens.indices.contains(index + 1) else { return false }
        return EatingVerbs.isEaten(tokens[index + 1].text) || isWord(index + 1, ["eat", "finish", "drink", "touch"])
    }

    func isLeaving(_ index: Int) -> Bool { isWord(index, FoodWords.leaving) }

    /// "Курка з кістками 300 г", "steak on the bone"
    func isWithBones(_ index: Int) -> Bool {
        isWord(index, ["з", "із", "зі", "на", "в", "у", "with", "in", "on", "the", "z", "ze", "w"]) && isWord(index + 1, FoodWords.withBones)
    }

    /// "3 печива, одне 45 ккал"
    func isOne(_ index: Int) -> Bool { isWord(index, ["один", "одна", "одне", "одну", "one", "jeden", "jedna", "jedno"]) }

    /// "2 x 150 г", "йогурт х2"
    func isTimes(_ index: Int) -> Bool { isWord(index, ["x", "х"]) || isSymbol(index, ["×", "*"]) }

    /// "По 80 г"
    func isEach(_ index: Int) -> Bool { isWord(index, ["по", "po"]) }

    /// A word that may name a food.
    func isName(_ index: Int) -> Bool {
        let word = word(index)
        return !word.isEmpty && !isMoment[index] && !isUsed[index] && !isPlace[index] && !FoodWords.function.contains(word)
            && !FoodWords.weighing.contains(word) && !FoodWords.total.contains(word)
            && !FoodWords.leaving.contains(word) && !FoodWords.leftovers.contains(word) && !isTimes(index) && !isDeniedEating(index - 1)
            && !FoodWords.isNotFood(word) && !isEatingVerb(index) && !isCurrency(index)
            && MeasureLexicon.match(tokens, at: index) == nil
    }

    func clause(containing index: Int) -> Range<Int> { clauses.first { $0.contains(index) } ?? index..<index + 1 }

    /// The clause in front of a comma or a full stop. "And" starts something new.
    func clause(before clause: Range<Int>) -> Range<Int>? {
        guard let previous = clauses.last(where: { $0.upperBound <= clause.lowerBound }),
              (previous.upperBound..<clause.lowerBound).allSatisfy({ isSymbol($0, [",", ".", ";", "\n", "\r\n"]) }) else { return nil }
        return previous
    }

    /// "Де 3 штуки", "в ній 3", "w którym są 3 sztuki": the clause goes on about the pack in the one before it.
    func continuesPack(_ clause: Range<Int>) -> Bool {
        let inside: Set<String> = [
            "де", "якій", "якому", "ній", "ньому", "which", "where", "gdzie", "ktorym", "ktorej", "nim", "niej", "містить", "contains",
            "holds", "has", "zawiera", "важить", "weighs", "wazy",
        ]
        guard let start = clause.prefix(3).first(where: { isWord($0, inside) }), !(clause.lowerBound..<start).contains(where: isName),
              let previous = clauses.last(where: { $0.upperBound <= clause.lowerBound }) else { return false }
        return previous.contains(where: isPack)
    }

    func clauses(nextTo clause: Range<Int>) -> [Range<Int>] {
        guard let position = clauses.firstIndex(of: clause) else { return [] }
        return [position - 1, position + 1].filter(clauses.indices.contains).map { clauses[$0] }
    }

    // MARK: Packs

    static let from: Set<String> = ["з", "із", "зі", "from", "z", "ze", "od"]
    /// Behind "in" it stands for the pack: "у кожній по 3", "3 in each".
    private static let insideEvery: Set<String> = ["кожній", "кожному", "each", "kazdym", "kazdej"]
    private static let every: Set<String> = [
        "кожен", "кожний", "кожна", "кожне", "кожну", "кожного", "кожної", "кожному", "кожній", "each", "apiece", "kazdy", "kazda",
        "kazde", "kazdego", "kazdej", "kazdemu", "kazdym",
    ]

    func isPack(_ index: Int) -> Bool {
        tokens.indices.contains(index) && !isMoment[index]
            && (compoundPacks.contains(index) || MeasureLexicon.match(tokens, at: index)?.unit == .package)
    }

    /// "80 g each", but not "200 g each day".
    func isEvery(after index: Int) -> Bool {
        let next = isSymbol(index, ["."]) ? index + 1 : index
        return isWord(next, Self.every) && (word(next + 1).isEmpty || FoodWords.function.contains(word(next + 1)))
    }

    /// Where the word stands in "кожна 80 г", "each pancake is about 60 g". "Each day 200 g" is about something else.
    func every(before index: Int) -> Int? {
        let start = max(clause(containing: index).lowerBound, index - 6)
        for next in stride(from: index - 1, through: start, by: -1) {
            if isWord(next, Self.every) { return next }
            let word = word(next)
            if isNumber(next) || isMoment[next] || isEatingVerb(next) || FoodWords.isNotFood(word) || FoodWords.isTimeSpan(word) {
                return nil
            }
        }
        return nil
    }

    /// Position after "в упаковці", "per pack", "/уп" or "у кожній", or `nil` when no pack is mentioned there.
    func packReference(at index: Int, allowsBareWord: Bool = false) -> Int? {
        var next = index
        while isSymbol(next, [")", "."]) { next += 1 }
        let isInside = isWord(next, ["в", "у", "w", "in", "per", "to", "a", "на"]) || isSymbol(next, ["/"])
        if isInside { next += 1 }
        while isWord(next, ["one", "a", "an", "the", "одній", "jednym", "jednej"]) || (isNumber(next) && tokens[next].text == "1") {
            next += 1
        }
        if isInside, isWord(next, Self.insideEvery) { return isPack(next + 1) ? next + 2 : next + 1 }
        return isPack(next) && (isInside || allowsBareWord) ? next + 1 : nil
    }

    /// The pack word that an amount follows: "упаковка: 3", "в упаковці по 3", "пачка рису 90 г".
    func pack(before index: Int, allowsNames: Bool) -> Int? {
        let clause = clause(containing: index)
        let connectors: Set<String> = [
            "по", "po", "of", "з", "із", "на", "нетто", "netto", "net", "вагою", "масою", "об'ємом", "є", "було", "was", "is",
            "містить", "contains", "zawiera", "jest", "bylo", "a", "приблизно", "близько", "about", "ok", "ок", "okolo", "ma",
            "має", "with", "z", "важить", "weighs", "wazy", "has", "holds",
        ]
        var next = index - 1, names = 0
        while next >= clause.lowerBound {
            if isPack(next) || (isWord(next, Self.insideEvery) && isWord(next - 1, ["в", "у", "w", "in"])) { return next }
            let isPercent = isSymbol(next, ["%"]) || (isNumber(next) && isSymbol(next + 1, ["%"]))
            if isSymbol(next, ["-", ":", "(", "=", "."]) || isWord(next, connectors) || isPercent {
                next -= 1
            } else if allowsNames, names < 5, isName(next) || isWord(next, ["в", "у", "w", "in"]) {
                names += 1
                next -= 1
            } else {
                return nil
            }
        }
        return nil
    }
}

/// A mention under construction. Token ranges are needed until the roles are settled.
struct FoundQuantity {
    var quantity: EnteredQuantity
    var tokens: Range<Int>
    var alternatives: [MeasureUnit] = []
    var role = QuantityMention.Role.consumed
    /// "По 80 г", "x 150 г", "80 g each": the size of each thing counted before it.
    var isPerThing = false
    /// The same said with "each" or "кожна", so it is clear even when the count was in an earlier message.
    var isOfEach = false
    /// A glass, or "2 рази": only multiplies a stated volume.
    var isVessel = false
    /// "Упаковка" without a number.
    var isImplied = false
    /// Left over, thrown away, bones.
    var deduction: PortionDeduction.Reason?
    /// "200-150 г": the limits are the wrong way round.
    var isContradictory = false

    var isWeight: Bool { quantity.unit == .gram || quantity.unit == .milliliter }
    var isOne: Bool { quantity.value == 1 && quantity.fraction == 1 }
    var isPack: Bool { quantity.unit == .package }
}
