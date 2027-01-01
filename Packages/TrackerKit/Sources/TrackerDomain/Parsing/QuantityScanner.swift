import Foundation

/// First step of the quantity parser: walks through the tokens once and collects every amount.
/// `QuantityRoles` then compares neighbours to decide what each amount refers to.
struct QuantityScanner {
    private struct Amount {
        var value: Rational
        var low: Rational?
        var high: Rational?
        /// "Половина", "2/3", "2 з 3": a part of something, not a count.
        var isShare = false
        /// The three in "2 з 3".
        var total: Rational?
        var isContradictory = false
        var tokens: Range<Int>

        var start: Int { tokens.lowerBound }
        var end: Int { tokens.upperBound }
    }

    private struct Unit {
        var measure: MeasureWord
        var fill: SpoonCalibration.Fill?
        var end: Int
    }

    private struct Fact {
        var nutrient: QuantityReading.StatedNutrient
        var tokens: Range<Int>
    }

    private var context: QuantityContext
    private var found: [FoundQuantity] = []
    private var facts: [Fact] = []
    private var bareNumbers: [Range<Int>] = []
    /// "Б 5 г, Ж 1 г, В 56 г", by the place of the letter.
    private var letters: [Int: NutrientID] = [:]
    private var reading = QuantityReading()

    private var text: TokenizedText { context.text }
    private var tokens: [TextToken] { context.tokens }

    init(_ text: TokenizedText) { context = QuantityContext(text) }

    mutating func read() -> QuantityReading {
        findUnitCorrection()
        for index in tokens.indices where context.isWithBones(index) {
            reading.weightsWithBones.append(text.sourceRange(index..<index + 2))
            context.use(index..<index + 2)
        }
        findLetters()
        var index = 0
        while index < tokens.count { index = context.isMoment[index] || context.isUsed[index] ? index + 1 : step(at: index) }

        var roles = QuantityRoles(
            context: context, found: found.sorted { $0.tokens.lowerBound < $1.tokens.lowerBound }, bareNumbers: bareNumbers
        )
        roles.settle()
        context = roles.context
        reading.mentions = roles.found.map { item in
            var quantity = item.quantity
            quantity.originalText = text.sourceText(item.tokens)
            return QuantityMention(
                quantity: quantity, role: item.role, alternativeUnits: item.alternatives, isApproximate: isApproximate(item.tokens),
                deduction: item.deduction, range: text.sourceRange(item.tokens)
            )
        }
        for (index, tokens) in bareNumbers.enumerated() {
            reading.bareNumbers[index].isApproximate = isApproximate(tokens)
            reading.bareNumbers[index].deduction = roles.deductions[tokens.lowerBound]
        }
        reading.nutrients = facts.map(\.nutrient)
        reading.openLeftovers = roles.openLeftovers.map(text.sourceRange)
        let names = names()
        reading.names = names.map { text.sourceRange($0..<$0 + 1) }
        reading.remainingText = names.map { text.sourceText($0..<$0 + 1) }.joined(separator: " ")
        return reading
    }

    /// Reads whatever starts at `index` and returns the next unread token.
    private mutating func step(at index: Int) -> Int {
        if let end = notAnAmount(at: index) { return end }
        if let amount = amount(at: index) { return finish(amount) }
        if let end = multiplier(at: index) ?? whole(at: index) ?? single(at: index) { return end }
        if context.isWord(index, QuantityRoles.remainders) {
            let range = (context.word(index - 1) == "the" ? index - 1 : index)..<index + 1
            reading.remainders.append(text.sourceRange(range))
            context.use(range)
        }
        return index + 1
    }

    /// Numbers that are part of something else: "1." at the start of a line, "№5", "3в1", "14:75", "25-й".
    private func notAnAmount(at index: Int) -> Int? {
        guard context.isNumber(index) else { return nil }
        if context.isSymbol(index - 1, ["№", "#"]) { return index + 1 }
        let next = context.word(index + 1)
        let isGlued = text.touchesPrevious(index + 1)
        let startsLine = index == 0 || context.isSymbol(index - 1, ["\n", "\r\n"])
        if startsLine, isGlued, context.isSymbol(index + 1, [".", ")"]), index + 2 < tokens.count,
           !text.touchesPrevious(index + 2), !context.isSymbol(index + 2, ["\n", "\r\n"]) { return index + 2 }
        guard isGlued else { return nil }
        let isFollowed = text.touchesPrevious(index + 2)
        if context.isSymbol(index + 1, [":"]), isFollowed, context.isNumber(index + 2) { return index + 3 }
        if context.isSymbol(index + 1, ["-"]), isFollowed,
           context.isWord(index + 2, ["й", "го", "му", "ї", "ій", "та", "те", "а", "я", "е", "га", "ша"]) { return index + 3 }
        if !next.isEmpty, next.count <= 3, !context.isTimes(index + 1), MeasureLexicon.match(tokens, at: index + 1) == nil,
           !FoodWords.isNotFood(next), !context.isCurrency(index + 1) {
            return isFollowed && context.isNumber(index + 2) ? index + 3 : index + 2
        }
        return nil
    }

    // MARK: Numbers

    private func amount(at index: Int) -> Amount? {
        // "від 150 до 200 г", "between 150 and 200 g"
        if context.isWord(index, ["від", "from", "od", "між", "between", "miedzy"]), let first = number(at: index + 1),
           context.isWord(first.end, ["до", "to", "do", "і", "та", "and", "a", "i"]),
           let second = number(at: first.end + 1), !first.isShare, !second.isShare {
            return range(first, second, start: index)
        }
        guard var first = number(at: index) else { return nil }
        if first.isShare {
            if first.value == 1 { first.isShare = false }  // two halves are one whole
            return first
        }
        if let share = share(of: first) { return share }
        let isDash = context.isSymbol(first.end, ["-"])
        if isDash || context.isWord(first.end, ["до", "to", "do", "або", "чи", "or", "lub", "albo", "czy"]), first.low == nil,
           let second = number(at: first.end + 1), !second.isShare, isDash || first.value < second.value {
            return range(first, second, start: index)
        }
        return first
    }

    private func range(_ first: Amount, _ second: Amount, start: Int) -> Amount {
        let low = min(first.value, second.value), high = max(first.value, second.value)
        return Amount(
            value: (low + high) / 2, low: low, high: high, isContradictory: first.value >= second.value, tokens: start..<second.end
        )
    }

    /// "2 з 3", "two out of three". A weight or a spoon after the second number means something else.
    private func share(of first: Amount) -> Amount? {
        let next = context.word(first.end) == "out" ? first.end + 1 : first.end
        guard first.value.isWhole, context.isWord(next, ["з", "із", "зі", "of", "z", "ze"]), let second = number(at: next + 1),
              second.value.isWhole, !second.isShare, first.value < second.value else { return nil }
        if let unit = MeasureLexicon.match(tokens, at: second.end), unit.isWeightOrVolume || unit.isSpoon { return nil }
        return Amount(value: first.value / second.value, isShare: true, total: second.value, tokens: first.start..<second.end)
    }

    /// One number in digits or words, with a fraction after it when there is one.
    private func number(at index: Int) -> Amount? {
        guard index < tokens.count, !context.isMoment[index], !context.isUsed[index] else { return nil }
        let token = tokens[index]
        if token.kind == .number {
            guard let value = token.value else { return nil }
            var end = index + 1
            // "2-х", "5-ти"
            if context.isSymbol(end, ["-"]), text.touchesPrevious(end), text.touchesPrevious(end + 1),
               context.isWord(end + 1, ["х", "x", "ох", "ма", "ти", "и", "ьох"]) { end += 2 }
            if value < 1, Self.isWrittenFraction(token.text) { return Amount(value: value, isShare: true, tokens: index..<end) }
            return combine(value, index..<end)
        }
        if NumberLexicon.oneAndHalf.contains(token.text) { return Amount(value: Rational(3, 2), tokens: index..<index + 1) }
        if let cardinal = NumberLexicon.cardinal(tokens, at: index) {
            let low = Rational(cardinal.low), high = Rational(cardinal.high)
            return low < high
                ? Amount(value: (low + high) / 2, low: low, high: high, tokens: index..<cardinal.next)
                : combine(low, index..<cardinal.next)
        }
        if ["a", "an"].contains(token.text), index + 1 < tokens.count {
            if let part = NumberLexicon.part(tokens[index + 1].text) {
                return Amount(value: part, isShare: true, tokens: index..<index + 2)
            }
            return unit(at: index + 1) == nil ? nil : Amount(value: 1, tokens: index..<index + 1)
        }
        guard let part = NumberLexicon.part(token.text) else { return nil }
        // "The third slice" is an ordinal.
        let isOrdinal = ["third", "thirds", "quarter", "quarters"].contains(token.text) && context.word(index + 1) != "of"
        return isOrdinal ? nil : Amount(value: part, isShare: true, tokens: index..<index + 1)
    }

    private static func isWrittenFraction(_ text: String) -> Bool { text.contains { "/½⅓⅔¼¾⅕⅛".contains($0) } }

    /// Adds what may follow a whole number: "1 1/2", "2 з половиною", "one and a half". "Дві третини" multiplies.
    private func combine(_ value: Rational, _ range: Range<Int>) -> Amount {
        let end = range.upperBound
        guard value.isWhole, end < tokens.count, !context.isMoment[end] else { return Amount(value: value, tokens: range) }
        let token = tokens[end]
        func sum(_ part: Rational, _ last: Int) -> Amount { Amount(value: value + part, tokens: range.lowerBound..<last) }
        if token.kind == .number, let part = token.value, part < 1, Self.isWrittenFraction(token.text) { return sum(part, end + 1) }
        if token.kind == .word, let part = NumberLexicon.partAfterNumber(token.text) {
            return Amount(value: value * part, isShare: true, tokens: range.lowerBound..<end + 1)
        }
        if context.isWord(end, ["з", "із"]) {
            let parts: [String: Rational] = ["половиною": Rational(1, 2), "чвертю": Rational(1, 4), "третиною": Rational(1, 3)]
            if let part = parts[context.word(end + 1)] { return sum(part, end + 2) }
        }
        if context.isWord(end, ["і", "й", "та", "and", "i"]) {
            let next = context.isWord(end + 1, ["a", "one"]) ? end + 2 : end + 1
            if context.isWord(next, ["пів", "pol", "half", "quarter", "third"]), let part = NumberLexicon.part(tokens[next].text) {
                return sum(part, next + 1)
            }
        }
        return Amount(value: value, tokens: range)
    }

    // MARK: Units

    /// A unit with up to two adjectives before it: "2 рівні чайні ложки", "3 тонкі скибки".
    private func unit(at index: Int) -> Unit? {
        var next = index
        var fill: SpoonCalibration.Fill?
        for _ in 0...2 {
            guard next < tokens.count, tokens[next].kind == .word, !context.isMoment[next] else { return nil }
            if let measure = MeasureLexicon.match(tokens, at: next) ?? loneSpoonAdjective(at: next) {
                return Unit(measure: measure, fill: fill, end: next + measure.length)
            }
            let adjective = tokens[next].folded
            if let stated = MeasureLexicon.fill(adjective: adjective) {
                fill = stated
            } else if !FoodWords.isSizeAdjective(adjective) {
                return nil
            }
            next += 1
        }
        return nil
    }

    /// "6 чайних, не столових": the noun is understood. "Столова" and "у столовій" are also a canteen, so only the
    /// forms that follow a number count.
    private func loneSpoonAdjective(at index: Int) -> MeasureWord? {
        let units: [(MeasureUnit, Set<String>)] = [
            (.teaspoon, ["чайні", "чайних", "чайна", "чайну"]), (.tablespoon, ["столові", "столових"]), (.scoop, ["мірні", "мірних"]),
        ]
        guard let unit = units.first(where: { context.isWord(index, $0.1) })?.0, !context.isName(index + 1) else { return nil }
        return MeasureWord(unit: unit, factor: 1)
    }

    // MARK: Finishing an amount

    private mutating func finish(_ amount: Amount) -> Int {
        if let end = percentage(amount) ?? price(amount) { return end }
        var next = amount.end
        let isHyphenated = context.isSymbol(next, ["-"]) && text.touchesPrevious(next) && text.touchesPrevious(next + 1)
        // "500-грамова", "330-ml", but a "3-pack" holds three.
        if isHyphenated, !context.isPack(next + 1), unit(at: next + 1) != nil { next += 1 }
        // "2х яєць" is "двох", "2х150 г" is a multiplication.
        if context.isWord(next, ["x", "х"]), text.touchesPrevious(next), number(at: next + 1) == nil { next += 1 }
        if let end = energy(amount, at: next) ?? nutrient(amount, at: next) ?? notFood(amount, at: next) { return end }
        if let unit = unit(at: next) ?? litres(amount, at: next) { return append(amount, unit) }
        if let end = compound(amount, at: next) { return end }
        if amount.isShare { return finishShare(amount) }

        if isHyphenated || countsNoun(amount.value, at: next) || context.packReference(at: next) != nil
            || context.pack(before: amount.start, allowsNames: false) != nil || startsMultiplication(at: next)
            || context.isEvery(after: next) || isPieceLeft(amount, at: next) {
            return add(FoundQuantity(
                quantity: EnteredQuantity(amount.value, .piece, low: amount.low, high: amount.high), tokens: amount.tokens,
                alternatives: [.serving], isContradictory: amount.isContradictory
            ))
        }
        context.use(amount.tokens)
        // "Не 200, а 150": the rejected number is not an answer.
        if !context.isWord(amount.start - 1, ["не", "not", "nie"]), !amount.value.isZero {
            bareNumbers.append(amount.tokens)
            reading.bareNumbers.append(.init(
                value: amount.value, low: amount.low, high: amount.high, range: text.sourceRange(amount.tokens)
            ))
        }
        return next
    }

    /// "2 пива по 0,5", "кола 2х0,33": nobody counts drinks in half millilitres.
    private func litres(_ amount: Amount, at next: Int) -> Unit? {
        guard !amount.isShare, !amount.value.isWhole, amount.value >= "0.2", amount.value <= 3,
              context.isEach(amount.start - 1) || context.isTimes(amount.start - 1) else { return nil }
        let name = (0..<amount.start).last(where: context.isName) ?? tokens.indices.first { $0 >= next && context.isName($0) }
        guard let name, FoodWords.isLiquid(context.word(name)) else { return nil }
        return Unit(measure: MeasureWord(unit: .milliliter, factor: 1000), end: next)
    }

    /// "3 котлети, одну залишив", "2 eggs, one left"
    private func isPieceLeft(_ amount: Amount, at next: Int) -> Bool {
        amount.value.isWhole && amount.value < 20
            && [amount.start - 1, next].contains { context.isLeaving($0) || context.isDeniedEating($0) || context.isDeniedEating($0 - 1) }
    }

    // MARK: Energy and nutrients

    /// "350 ккал", "2200 кДж", "по 220 ккал", "85 ккал на 100 г"
    private mutating func energy(_ amount: Amount, at next: Int) -> Int? {
        guard !amount.isShare, let unit = FoodWords.energyUnit(context.word(next)) else { return nil }
        // "1,250 ккал" is a thousand: nobody states a thousandth of a calorie.
        let isThousand = amount.low == nil && Self.isGrouped(tokens[amount.start].text)
        return note(.energy, amount.value * (isThousand ? 1000 : 1), unit, of: amount, tokens: amount.start..<next + 1)
    }

    /// "20 г білка", "білки: 20 г", "жири 12". The word has to stand alone next to the number: "яєчні білки 100 г" and "low fat
    /// yogurt 150 g" are food.
    private mutating func nutrient(_ amount: Amount, at next: Int) -> Int? {
        let unit = unit(at: next)
        guard !amount.isShare, unit.map({ $0.measure.unit == .gram && $0.measure.factor == 1 }) ?? true else { return nil }
        // "Стейк 250 г, залишив 50 г жиру" is a piece of the steak.
        guard !context.clause(containing: amount.start).contains(where: { context.isLeaving($0) || context.isDeniedEating($0) }) else { return nil }
        let end = unit?.end ?? next
        var before = amount.start - 1
        while context.isSymbol(before, [":", "-", "~", "≈"]) || context.isWord(before, ["по", "близько", "приблизно", "about"]) { before -= 1 }
        if let id = nutrient(at: before, amount: amount, end: end), !context.isName(before - 1) || startsNutrient(after: end) {
            return note(id, amount.value, .g, of: amount, tokens: before..<end)
        }
        var after = context.isSymbol(end, ["."]) ? end + 1 : end
        if context.isWord(after, ["of"]) { after += 1 }
        guard unit != nil, let id = nutrient(at: after, amount: amount, end: after + 1), !context.isName(after + 1) else { return nil }
        return note(id, amount.value, .g, of: amount, tokens: amount.start..<after + 1)
    }

    /// The nutrient named at `index`, when the words around it are about nutrition: it follows a food, and "протеїн 40 г" counts
    /// only next to another value, because it is also a powder.
    private func nutrient(at index: Int, amount: Amount, end: Int) -> NutrientID? {
        guard index >= 0, index < tokens.count, !context.isUsed[index],
              let nutrient = letters[index].map({ (id: $0, isAlsoFood: false) }) ?? FoodWords.nutrient(context.word(index)) else { return nil }
        let start = min(index, amount.start), isFollowed = startsNutrient(after: end)
        guard isFollowed || (0..<start).contains(where: { context.isName($0) || context.isMoment[$0] }) || !facts.isEmpty else { return nil }
        guard nutrient.isAlsoFood else { return nutrient.id }
        // "Протеїн 40 г 150 ккал" has calories of its own.
        if let number = number(at: end), FoodWords.energyUnit(context.word(number.end)) != nil { return nil }
        let previous = facts.last.flatMap { fact in
            (fact.tokens.upperBound..<max(start, fact.tokens.upperBound)).allSatisfy(isSeparator) ? fact : nil
        }
        // "350 ккал, протеїну 20 г" is part of the label. "Вівсянка 180 ккал, протеїн 40 г" goes on with the powder.
        let isNextToValue = previous.map { $0.nutrient.fact.nutrient != .energy || context.word(index) != "протеїн" } ?? false
        return isFollowed && (0..<start).contains(where: context.isName) || isNextToValue ? nutrient.id : nil
    }

    /// The short form of Ukrainian diaries: a letter and its number, at least two different ones in a row. "В 100 г" alone is no
    /// carbohydrate, and a single "Б" can be anything.
    private mutating func findLetters() {
        let meanings: [String: NutrientID] = ["б": .protein, "ж": .fat, "в": .carbohydrate, "у": .carbohydrate]
        var run: [Int: NutrientID] = [:], index = 0
        /// "Б 25 г, Ж 27 г в 100 г": what the values are for.
        func isBasis(_ letter: Int, _ amount: Amount, isWeighed: Bool) -> Bool {
            meanings[context.word(letter)] == .carbohydrate && isWeighed && amount.value == 100 && !context.isSymbol(letter - 1, [",", ";", "/", "\n"])
                && text.sourceText(letter..<letter + 1) == context.word(letter)
        }
        func keepRun() { if Set(run.values).count > 1 { letters.merge(run) { first, _ in first } } }
        while index < tokens.count {
            let value = context.isSymbol(index + 1, [":", "-"]) ? index + 2 : index + 1
            if let nutrient = meanings[context.word(index)], !context.isMoment[index], let amount = number(at: value), !amount.isShare {
                let unit = unit(at: amount.end)
                if unit.map({ $0.measure.unit == .gram && $0.measure.factor == 1 }) ?? true, !isBasis(index, amount, isWeighed: unit != nil) {
                    run[index] = nutrient
                    index = unit?.end ?? amount.end
                    continue
                }
            }
            if !isSeparator(index) {
                keepRun()
                run = [:]
            }
            index += 1
        }
        keepRun()
    }

    private func isSeparator(_ index: Int) -> Bool {
        context.isSymbol(index, [",", ";", ".", "/", "(", ")", ":", "-", "\n"]) || FoodWords.function.contains(context.word(index))
    }

    /// Another nutrient that is no food comes next: "протеїн 20 г, жири 12 г".
    private func startsNutrient(after index: Int) -> Bool {
        var next = index
        while next < tokens.count, isSeparator(next) { next += 1 }
        func isNutrient(_ index: Int) -> Bool {
            letters[index] != nil || FoodWords.nutrient(context.word(index)).map { !$0.isAlsoFood } ?? false
        }
        if isNutrient(next) { return true }
        guard let number = number(at: next), !number.isShare, let unit = unit(at: number.end), unit.measure.unit == .gram else { return false }
        return isNutrient(context.isWord(unit.end, ["of"]) ? unit.end + 1 : unit.end)
    }

    private mutating func note(_ id: NutrientID, _ value: Rational, _ unit: NutrientUnit, of amount: Amount, tokens range: Range<Int>) -> Int {
        let isEach = context.isEach(range.lowerBound - 1) || context.isTimes(range.lowerBound - 1) || isOneOfSeveral(range.lowerBound - 1)
        let per = basis(after: range.upperBound) ?? basis(before: range.lowerBound)
        let isEstimate = amount.low != nil || isApproximate(range)
        facts.append(Fact(nutrient: .init(
            fact: LabelFact(id, value, unit, qualifier: isEstimate ? .approximate : .equals, visibleText: text.sourceText(range)),
            basis: per, isPerThing: isEach || context.isEvery(after: range.upperBound) || context.every(before: range.lowerBound) != nil,
            range: text.sourceRange(range)
        ), tokens: range))
        context.use(isEach ? range.lowerBound - 1..<range.upperBound : range)
        return range.upperBound
    }

    /// "3 печива, одне 45 ккал", "2 котлети, одна 80 г"
    private func isOneOfSeveral(_ index: Int) -> Bool {
        context.isOne(index) && found.contains { !$0.isWeight && $0.quantity.value > 1 }
    }

    private static let per: Set<String> = ["на", "в", "у", "за", "per", "in", "w", "na", "za"]

    /// "На 100 г", "/100 г", "per 100 ml", "на порцію", "за штуку"
    private func basis(at index: Int) -> (measure: Measure, end: Int)? {
        guard context.isWord(index, Self.per) || context.isSymbol(index, ["/"]), index + 1 < tokens.count, !context.isMoment[index],
              letters[index] == nil else { return nil }
        let count = number(at: index + 1)
        guard count?.isShare != true, let unit = unit(at: count?.end ?? index + 1) else { return nil }
        return (Measure((count?.value ?? 1) * unit.measure.factor, unit.measure.unit), unit.end)
    }

    private func basis(after index: Int) -> Measure? { basis(at: index)?.measure }

    /// "На 100 г 85 ккал", "per 100 g of product: 85 kcal"
    private func basis(before index: Int) -> Measure? {
        let clause = context.clause(containing: index)
        func isNear(_ end: Int) -> Bool { end <= index && index - end <= 3 && !(end..<index).contains(where: context.isNumber) }
        if let amount = found.last, clause.contains(amount.tokens.lowerBound), isNear(amount.tokens.upperBound),
           context.isWord(amount.tokens.lowerBound - 1, Self.per), !context.isMoment[amount.tokens.lowerBound - 1] {
            return Measure(amount.quantity.value * amount.quantity.fraction, amount.quantity.unit)
        }
        return clause.reversed().lazy.compactMap { basis(at: $0) }.first { isNear($0.end) }?.measure
    }

    /// Stores an amount with its unit and returns the token after it.
    private mutating func append(_ amount: Amount, _ unit: Unit) -> Int {
        let measure = unit.measure
        var end = unit.end
        if !measure.isWeightOrVolume, let total = amount.total ?? total(of: amount, after: unit) {
            if amount.total == nil { end = unit.end + 2 }
            let share = amount.total == nil ? amount.value / total : amount.value
            if measure.unit == .package {
                // "2 з 3 в упаковці" also says how many the pack holds.
                found.append(FoundQuantity(
                    quantity: EnteredQuantity(total, .piece), tokens: amount.end - 1..<end, role: .perPackageCount
                ))
                return add(FoundQuantity(quantity: EnteredQuantity(1, .package, fraction: share), tokens: amount.start..<end))
            }
            // "2 з 8 шматків" is a quarter of the whole, not a quarter of a piece.
            return add(unnamedWhole(share, tokens: amount.start..<end))
        }

        var quantity: EnteredQuantity
        if measure.isWeightOrVolume {
            // "1,250 г" is a thousand: nobody weighs food to a milligram. "1,250 кг" comes from a scale.
            let isThousand = measure.factor == 1 && amount.low == nil && Self.isGrouped(tokens[amount.start].text)
            let factor = isThousand ? 1000 : measure.factor
            quantity = EnteredQuantity(
                amount.value * factor, measure.unit, low: amount.low.map { $0 * factor }, high: amount.high.map { $0 * factor }
            )
        } else if amount.isShare {
            quantity = EnteredQuantity(1, measure.unit, fraction: amount.value)
        } else {
            quantity = EnteredQuantity(amount.value, measure.unit, low: amount.low, high: amount.high)
        }
        if measure.isSpoon {
            quantity.fill = unit.fill
            if let phrase = fillPhrase(from: end) {
                quantity.fill = phrase.fill
                context.use(phrase.tokens)
                // "1 ст. л. з гіркою" is one phrase, although a dot closes the unit.
                let unitEnd = context.isSymbol(end, ["."]) ? end + 1 : end
                if phrase.tokens.lowerBound == unitEnd { end = phrase.tokens.upperBound }
            }
        }
        return add(FoundQuantity(
            quantity: quantity, tokens: amount.start..<end, alternatives: measure.alternatives, isVessel: measure.isVessel,
            isContradictory: amount.isContradictory
        ))
    }

    /// "2 tuna cans", "half a pizza slice": in English the food may stand between the number and its unit.
    private mutating func compound(_ amount: Amount, at index: Int) -> Int? {
        let isOne = amount.isShare || (amount.value == 1 && amount.low == nil)
        for unit in [index + 1, index + 2] {
            // "1 banana pack of nuts" is two foods, "2 yogurt packs of 170 g" is one.
            let namesAnother = context.isWord(unit + 1, ["of"]) && context.isName(unit + 2)
            guard !namesAnother, !isModalCan(unit) else { continue }
            guard let measure = MeasureLexicon.compoundUnit(context.word(unit), isOne: isOne),
                  (index..<unit).allSatisfy(isEnglishSingular) else { continue }
            found.append(FoundQuantity(
                quantity: amount.isShare ? EnteredQuantity(1, measure.unit, fraction: amount.value)
                    : EnteredQuantity(amount.value, measure.unit, low: amount.low, high: amount.high),
                tokens: amount.start..<unit + 1, isVessel: measure.isVessel, isContradictory: amount.isContradictory
            ))
            // The words in between stay behind as the name of the food.
            context.use(amount.tokens)
            context.use(unit..<unit + 1)
            if measure.unit == .package { context.compoundPacks.insert(unit) }
            return unit + 1
        }
        return nil
    }

    /// "I had 1 banana can you add it": dictated notes have no commas, so what follows tells the verb from the tin.
    private func isModalCan(_ index: Int) -> Bool {
        context.isWord(index, ["can"])
            && (context.isName(index + 1) || context.isWord(index + 1, ["i", "it", "you", "we", "they", "be", "have"]))
    }

    private func isEnglishSingular(_ index: Int) -> Bool {
        let word = context.word(index)
        return context.isName(index) && word.allSatisfy { ("a"..."z").contains($0) } && (!word.hasSuffix("s") || word.hasSuffix("ss"))
    }

    /// Stores a mention, noting "по" or "x" before it, and returns the token after it.
    private mutating func add(_ item: FoundQuantity) -> Int {
        var item = item
        let start = item.tokens.lowerBound
        if context.isEach(start - 1) || context.isTimes(start - 1) || (item.isWeight && isOneOfSeveral(start - 1)) {
            item.isPerThing = true
            context.use(start - 1..<start)
        }
        context.use(item.tokens)
        found.append(item)
        return item.tokens.upperBound
    }

    /// The eight in "2 шматки з 8".
    private func total(of amount: Amount, after unit: Unit) -> Rational? {
        guard [.piece, .slice].contains(unit.measure.unit), amount.value.isWhole, amount.low == nil,
              context.isWord(unit.end, ["з", "із", "of", "z"]), let total = number(at: unit.end + 1), total.value.isWhole,
              !total.isShare, amount.value < total.value, self.unit(at: total.end) == nil, !context.isName(total.end),
              !context.isSymbol(total.end, ["%"]), !context.isCurrency(total.end) else { return nil }
        return total.value
    }

    /// "Половину від 500 мл", "third of the pack", "2/3" alone.
    private mutating func finishShare(_ amount: Amount) -> Int {
        let fillers: Set<String> = [
            "від", "з", "із", "зі", "в", "of", "the", "a", "an", "my", "this", "that", "z", "ze", "od", "w", "цієї", "цього",
            "моєї", "мого", "тієї", "tej", "tego",
        ]
        var next = amount.end
        while next < amount.end + 3, context.isWord(next, fillers) { next += 1 }
        if let whole = number(at: next), !whole.isShare, let unit = unit(at: whole.end) {
            let end = append(whole, unit)
            let last = found.count - 1
            found[last].quantity.fraction = amount.value
            found[last].tokens = amount.start..<end
            context.use(found[last].tokens)
            return end
        }
        if let unit = unit(at: next), !unit.measure.isWeightOrVolume { return append(amount, unit) }
        if let end = compound(amount, at: next) { return end }
        // Half of something unnamed. "Пів банана" is a piece, "половину борщу" is a serving.
        let last = context.word(amount.end - 1)
        let isPiece = ["пів", "pol"].contains(last) && context.isName(amount.end)
            || last == "half" && (context.isName(amount.end) || context.isWord(amount.end, ["a", "an"]))
        return add(unnamedWhole(amount.value, prefersPiece: isPiece, tokens: amount.tokens))
    }

    private func unnamedWhole(_ fraction: Rational, prefersPiece: Bool = false, tokens: Range<Int>) -> FoundQuantity {
        FoundQuantity(
            quantity: EnteredQuantity(1, prefersPiece ? .piece : .serving, fraction: fraction), tokens: tokens,
            alternatives: prefersPiece ? [.serving, .package, .batch] : [.package, .piece, .batch]
        )
    }

    /// "6 чайних ложок какао з великою гіркою": the fill may come after the food.
    private func fillPhrase(from index: Int) -> (fill: SpoonCalibration.Fill, tokens: Range<Int>)? {
        var next = index
        while next < tokens.count, next - index < 5, !context.isNumber(next), !ClauseSplitter.isBreak(tokens, at: next) {
            if let phrase = MeasureLexicon.fillPhrase(tokens, at: next) { return (phrase.fill, next..<next + phrase.length) }
            if let fill = MeasureLexicon.fill(adjective: context.word(next)) { return (fill, next..<next + 1) }
            next += 1
        }
        return nil
    }

    private static func isGrouped(_ written: String) -> Bool {
        let parts = written.split(whereSeparator: { ".,".contains($0) })
        return parts.count == 2 && parts[1].count == 3 && (1...3).contains(parts[0].count) && !parts[0].hasPrefix("0")
    }

    // MARK: Not quantities

    private mutating func percentage(_ amount: Amount) -> Int? {
        let word = context.word(amount.end)
        guard context.isSymbol(amount.end, ["%"]) || word.hasPrefix("відсот") || word.hasPrefix("процент")
                || ["percent", "proc", "procent"].contains(word) else { return nil }
        let range = amount.start..<amount.end + 1
        context.use(range)
        if amount.low == nil, !amount.isShare {
            reading.percentages.append(.init(value: amount.value, isFat: isFat(near: range), range: text.sourceRange(range)))
        }
        return range.upperBound
    }

    /// The word next to the number decides, then the nearest earlier clause: "молоко 500 мл, 0,2%".
    private func isFat(near range: Range<Int>) -> Bool {
        guard let position = clauses.firstIndex(where: { $0.contains(range.lowerBound) }) else { return false }
        for clause in clauses[...position].reversed() {
            let words = clause.filter { tokens[$0].kind == .word && !range.contains($0) }
            if words.contains(where: { FoodWords.isDairy(context.word($0)) || FoodWords.saysFat(context.word($0)) }) { return true }
            // Another food in between: the percentage belongs to that one.
            if words.contains(where: context.isName) { return false }
        }
        return false
    }

    private var clauses: [Range<Int>] { context.clauses }

    private mutating func price(_ amount: Amount) -> Int? {
        if context.isCurrency(amount.end) {
            context.use(amount.start..<amount.end + 1)
            return amount.end + 1
        }
        guard context.isCurrency(amount.start - 1), !context.isUsed[amount.start - 1] else { return nil }
        context.use(amount.start - 1..<amount.end)
        return amount.end
    }

    /// Milligrams, kilocalories, minutes, and measures the app does not have, such as a dessert spoon.
    private mutating func notFood(_ amount: Amount, at index: Int) -> Int? {
        let word = context.word(index)
        if ["рази", "разів", "раз", "razy", "times"].contains(word),
           context.isEach(index + 1) || context.isNumber(index + 1), !amount.isShare {
            // "2 рази по 200 мл" multiplies like a glass does.
            return add(FoundQuantity(quantity: EnteredQuantity(amount.value, .serving), tokens: amount.start..<index + 1, isVessel: true))
        }
        let isDessertSpoon = word.hasPrefix("десертн") || (word.hasPrefix("lyz") && context.word(index + 1).hasPrefix("deser"))
        let isFluidOunce = word == "fl" || word == "fluid"
        guard FoodWords.isNotFood(word) || context.isSymbol(index, ["°"]) || isDessertSpoon || isFluidOunce else { return nil }
        var end = index + 1
        if isFluidOunce, context.isSymbol(end, ["."]) { end += 1 }
        if isDessertSpoon || isFluidOunce { end += 1 }
        end = min(end, tokens.count)
        context.use(amount.start..<end)
        return end
    }

    // MARK: Counts without a unit

    private func countsNoun(_ value: Rational, at index: Int) -> Bool {
        var next = index
        while FoodWords.isSizeAdjective(context.word(next)) || (next < tokens.count && FoodWords.state(tokens, at: next) != nil) {
            next += 1
        }
        if let noun = [next, index].first(where: context.isName) { return FoodWords.isCounted(value, context.word(noun)) }
        // "2 з сиром": the pancakes were named before.
        return context.isWord(index, ["з", "із", "зі", "без", "with", "without", "z", "ze", "bez"]) && value <= 40
            && context.isName(index + 1) && MeasureLexicon.fillPhrase(tokens, at: index) == nil
    }

    /// "2 x 150 г", "2 по 150 г"
    private func startsMultiplication(at index: Int) -> Bool {
        guard context.isTimes(index) || context.isEach(index), let size = number(at: index + 1) else { return false }
        return (unit(at: size.end) ?? litres(size, at: size.end)) != nil || FoodWords.energyUnit(context.word(size.end)) != nil
    }

    /// "млинці х2", "150 г x 2"
    private mutating func multiplier(at index: Int) -> Int? {
        guard context.isTimes(index), let amount = number(at: index + 1), !amount.isShare, amount.value.isWhole,
              unit(at: amount.end) == nil, FoodWords.energyUnit(context.word(amount.end)) == nil else { return nil }
        // "Батончик 60 г 220 ккал х2": both numbers are for one of them.
        var end = index
        while let last = facts.indices.last(where: { facts[$0].tokens.upperBound == end }) {
            facts[last].nutrient.isPerThing = facts[last].nutrient.basis == nil
            end = facts[last].tokens.lowerBound
        }
        if let last = found.indices.last, found[last].tokens.upperBound == end, found[last].isWeight { found[last].role = .each }
        return add(FoundQuantity(
            quantity: EnteredQuantity(amount.value, .piece), tokens: index..<amount.end, alternatives: [.serving]
        ))
    }

    // MARK: Whole things and single things

    /// "Всю порцію", "цілу", "the whole pack", "все з'їв"
    private mutating func whole(at index: Int) -> Int? {
        let everything: Set<String> = [
            "все", "усе", "повністю", "цілком", "everything", "completely", "entirely", "wszystko", "calosc", "calkowicie",
        ]
        if context.isWord(index, everything) {
            // "Все добре" is not an amount, "все з'їв" is.
            guard context.clause(containing: index).contains(where: context.isEatingVerb) else { return nil }
            return add(unnamedWhole(1, tokens: index..<index + 1))
        }
        let words: Set<String> = [
            "вся", "всю", "весь", "увесь", "уся", "усю", "ціла", "цілу", "цілий", "ціле", "whole", "entire", "cala", "cale", "caly",
        ]
        guard context.isWord(index, words) else { return nil }
        // "Whole milk" is a kind of milk.
        if context.word(index) == "whole", context.isWord(index + 1, ["milk", "grain", "grains", "wheat", "meal", "oats", "foods"]) {
            return nil
        }
        var next = index + 1
        while context.isWord(next, ["of", "the", "my", "it", "цю", "мою", "цей", "мій", "ta", "te"]) { next += 1 }
        if FoodWords.isNotFood(context.word(next)) || FoodWords.isTimeSpan(context.word(next))
            || (next < tokens.count && context.isMoment[next]) { return next }
        if let unit = unit(at: next), !unit.measure.isWeightOrVolume {
            return append(Amount(value: 1, tokens: index..<next), unit)
        }
        return add(unnamedWhole(1, tokens: index..<index + 1))
    }

    /// "Скибка хліба", "порцію борщу", "пляшку": one, because the word is singular. A plural without a number stays
    /// unknown.
    private mutating func single(at index: Int) -> Int? {
        if let half = halfCompound(at: index) { return half }
        guard let measure = MeasureLexicon.match(tokens, at: index), measure.isSingular else { return nil }
        // "на порцію", "в пачку", "per serving", "за штуку" relate a number to the unit.
        guard !context.isWord(index - 1, [
            "в", "у", "на", "з", "із", "зі", "від", "до", "за", "per", "in", "from", "of", "w", "na", "z", "od", "do", "кожна", "each",
        ]), !context.isSymbol(index - 1, ["/"]) else { return nil }
        let fill = measure.isSpoon ? MeasureLexicon.fill(adjective: context.word(index - 1)) : nil
        let start = fill == nil ? index : index - 1
        let end = append(
            Amount(value: 1, tokens: start..<index), Unit(measure: measure, fill: fill, end: index + measure.length)
        )
        found[found.count - 1].isImplied = true
        return end
    }

    /// "Півпачки", "пів-літра", "піллітра", "пів'яблука" in one word.
    private mutating func halfCompound(at index: Int) -> Int? {
        let word = context.word(index)
        guard word.count > 4, word.hasPrefix("пів") || word.hasPrefix("піл") else { return nil }
        let isSeparated = word.dropFirst(3).hasPrefix("'") || word.dropFirst(3).hasPrefix("-")
        let rest = String(word.dropFirst(isSeparated ? 4 : 3))
        let spoon = rest.hasPrefix("ложк") ? MeasureWord(unit: .tablespoon, factor: 1, alternatives: [.teaspoon]) : nil
        guard let measure = MeasureLexicon.match(word: rest) ?? spoon else {
            // "Півень" and "північ" are not halves of anything.
            return isSeparated ? add(unnamedWhole(Rational(1, 2), prefersPiece: true, tokens: index..<index + 1)) : nil
        }
        return append(
            Amount(value: Rational(1, 2), isShare: !measure.isWeightOrVolume, tokens: index..<index + 1),
            Unit(measure: measure, end: index + 1)
        )
    }

    // MARK: Corrections

    /// "Чайні, не столові", "не столові, а чайні", "teaspoons, not tablespoons".
    private mutating func findUnitCorrection() {
        let measures = tokens.indices.map { index -> MeasureUnit? in
            guard tokens[index].kind == .word, !context.isMoment[index] else { return nil }
            let word = tokens[index].folded
            if word.hasPrefix("чайн") { return .teaspoon }
            return word.hasPrefix("столов") ? .tablespoon : MeasureLexicon.match(tokens, at: index)?.unit
        }
        guard let negation = tokens.indices.first(where: { context.isWord($0, ["не", "not", "nie"]) }) else { return }
        let wrong = context.isWord(negation + 1, ["в", "у", "w", "in"]) ? negation + 2 : negation + 1
        guard measures.indices.contains(wrong), let from = measures[wrong] else { return }
        let others = measures.indices.filter { !(negation...wrong).contains($0) && measures[$0] != nil && measures[$0] != from }
        guard let right = others.min(by: { abs($0 - negation) < abs($1 - negation) }), let to = measures[right] else { return }
        reading.unitCorrection = .init(
            from: from, to: to, range: text.sourceRange(min(right, negation)..<max(right, wrong) + 1)
        )
        context.use(negation..<wrong + 1)
        // Without a number in front the other word is part of the correction, not a spoon that was eaten.
        if !context.isNumber(right - 1) { context.use(right..<right + 1) }
    }

    // MARK: Surroundings

    private func isApproximate(_ amount: Range<Int>) -> Bool {
        let words: Set<String> = [
            "близько", "десь", "приблизно", "орієнтовно", "майже", "біля", "about", "around", "approximately", "approx", "roughly", "almost",
            "circa", "okolo", "ok", "jakies", "prawie",
        ]
        let clause = context.clause(containing: amount.lowerBound)
        // "Десь рису 200 г": the food may stand in between, another amount may not.
        for index in stride(from: amount.lowerBound - 1, through: clause.lowerBound, by: -1) {
            if context.isSymbol(index, ["~", "≈"]) || context.isWord(index, words) { return true }
            guard context.isName(index) || context.isSymbol(index, ["."]) || context.isEach(index) else { break }
        }
        let next = context.isSymbol(amount.upperBound, ["."]) ? amount.upperBound + 1 : amount.upperBound
        return context.isWord(next, ["приблизно", "орієнтовно", "десь", "approximately", "approx", "roughly"])
            || (context.word(next) == "or" && context.word(next + 1) == "so")
    }

    /// Names keep the prepositions between them ("млинці з маком") and "без", which changes what is meant.
    /// Everything else that is not a name goes.
    private func names() -> [Int] {
        let isName = { (index: Int) in context.isName(index) }
        return tokens.indices.filter { index in
            if isName(index) { return true }
            let word = context.word(index)
            if FoodWords.listing.contains(word), isName(index - 1), isName(index + 1) {
                // "Without milk or sugar" lists what is not in it.
                return context.clause(containing: index).prefix { $0 < index }.contains { context.isWord($0, FoodWords.without) }
            }
            var next = index + 1
            while context.isWord(next, FoodWords.determiners) { next += 1 }
            guard !context.isUsed[index], FoodWords.joiningPrepositions.contains(word), isName(next) else { return false }
            // "Сібас 180 г з лимоном": an amount may stand in between.
            return isName(index - 1) || FoodWords.without.contains(word)
                || (word != "of" && context.clause(containing: index).prefix { $0 < index }.contains(where: isName))
        }
    }
}
