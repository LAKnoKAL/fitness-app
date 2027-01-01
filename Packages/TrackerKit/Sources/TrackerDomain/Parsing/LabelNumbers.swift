/// A number on a label with whatever is written around it.
struct PrintedNumber: Sendable, Hashable {
    /// `nil` when the characters are not a clean number.
    var value: Rational?
    var written: String
    /// Usually one. "544/130 kJ/kcal" has two.
    var units: [NutrientUnit] = []
    /// Set when the number can tell what a column refers to: "100 g", "30 ml", "2 kapsułki".
    var measure: Measure?
    var qualifier = NutrientAmount.Qualifier.equals
    var isPercent = false
    var problem: UnreadableField.Reason?
    var suggestion: Rational?

    /// "544/130"
    var isPair: Bool { written.contains("/") }

    /// "8400 kJ/2000 kcal" is the reference intake of an adult, printed below the table.
    var isReferenceIntake: Bool { (units.first == .kJ && thousands == 8400) || (units.first == .kcal && thousands == 2000) }

    // MARK: Thousands

    private var separator: Character? {
        let digits = written.drop { $0.isNumber }
        return digits.count == 4 && !written.hasPrefix("0") ? digits.first.flatMap { ".,".contains($0) ? $0 : nil } : nil
    }

    /// The value with "1,580" read as a thousand.
    var thousands: Rational? { separator == nil ? value : Rational(canonical: written.filter(\.isNumber)) }

    /// Energy and IU are never printed with three decimals. For milligrams "1,000" can mean either, so the separator of the
    /// other numbers decides.
    func isThousands(for unit: NutrientUnit?, separators: Set<Character>) -> Bool {
        guard let unit, let separator else { return false }
        if unit.isEnergy || unit == .iu { return true }
        return (unit == .mg || unit == .ug) && !separators.isEmpty && !separators.contains(separator)
    }

    /// "1,000 mg" on a label without any other decimal.
    func isAmbiguous(for unit: NutrientUnit?, separators: Set<Character>) -> Bool {
        separator != nil && (unit == .mg || unit == .ug) && separators.isEmpty
    }
}

/// Reads numbers with their units from one recognised line and notices typical recognition errors.
struct LabelNumberReader {
    let line: LabelLine

    private var tokens: [TextToken] { line.tokens }

    /// The number that starts at `index`, including "<" or "mniej niż" before it and the unit after it.
    func number(at index: Int) -> (number: PrintedNumber, end: Int)? {
        let qualifier = qualifier(at: index)
        let start = qualifier?.end ?? index
        guard start < tokens.count else { return nil }
        var number: PrintedNumber
        var end: Int
        if let misread = misread(at: start) {
            (number, end) = misread
        } else if tokens[start].kind == .number {
            number = PrintedNumber(value: tokens[start].value, written: tokens[start].text)
            end = start + 1
        } else {
            return nil
        }
        number.qualifier = qualifier?.qualifier ?? .equals
        if isSymbol(end, "%") {
            number.isPercent = true
            return (number, end + 1)
        }
        if let unit = unit(at: end) {
            number.units = [unit]
            end += 1
            // "544/130 kJ/kcal"
            if isSymbol(end, "/"), let second = self.unit(at: end + 1), second != unit {
                number.units.append(second)
                end += 2
            }
        } else if number.value != nil, isLoneNine(at: end) {
            number.problem = .unitReadAsDigit  // "5,2 9"
            number.suggestion = number.value
            number.value = nil
            number.units = [.g]
            end += 1
        }
        let next = number.units.isEmpty ? afterEnding(end) : end - 1
        if let value = number.value, let measure = measure(at: next, value), next <= end || !measure.measure.unit.isWeightOrVolume {
            number.measure = measure.measure
            end = max(end, measure.end)
        }
        return (number, end)
    }

    /// "Дві капсули", "two capsules". A number word counts only in front of something that is counted.
    func numberInWords(at index: Int) -> (number: PrintedNumber, end: Int)? {
        guard let (low, high, next) = NumberLexicon.cardinal(tokens, at: index), low == high, low > 0,
              let counted = measure(at: next, Rational(low)), !counted.measure.unit.isWeightOrVolume else { return nil }
        return (PrintedNumber(value: Rational(low), written: line.text.sourceText(index..<next), measure: counted.measure), counted.end)
    }

    private func isSymbol(_ index: Int, _ symbol: String) -> Bool { index < tokens.count && tokens[index].isSymbol([symbol]) }

    /// "2-х капсулах", "2х", "1-й": the ending belongs to the number.
    private func afterEnding(_ index: Int) -> Int {
        let start = isSymbol(index, "-") && line.text.touchesPrevious(index) ? index + 1 : index
        guard start < tokens.count, line.text.touchesPrevious(start), Self.endings.contains(tokens[start].text) else { return index }
        return start + 1
    }

    static let endings: Set<String> = ["х", "x", "ох", "ьох", "ти", "ма", "ми", "м", "й", "ї", "го", "ої"]

    private func unit(at index: Int) -> NutrientUnit? {
        index < tokens.count && tokens[index].kind == .word ? LabelLexicon.unit(tokens[index].text) : nil
    }

    private func measure(at index: Int, _ value: Rational) -> (measure: Measure, end: Int)? {
        guard let word = LabelLexicon.measure(tokens, at: index) else { return nil }
        return (Measure(value * word.factor, word.unit), index + word.length)
    }

    private func qualifier(at index: Int) -> (qualifier: NutrientAmount.Qualifier, end: Int)? {
        guard index + 1 < tokens.count else { return nil }
        let token = tokens[index], next = tokens[index + 1]
        if token.isSymbol(["<", "≤"]) { return (.lessThan, index + (next.isSymbol(["="]) ? 2 : 1)) }
        if token.isSymbol(["~", "≈"]) { return (.approximate, index + 1) }
        let isLess = token.isWord(["mniej", "less", "менше", "менш", "менее"]), isMore = token.isWord(["wiecej", "more", "більше", "більш", "более"])
        if isLess || isMore {
            // "Не менше 80 мг" promises 80, and "не більше" is a limit.
            let isNegated = index > 0 && tokens[index - 1].isWord(["не", "nie", "not", "no"])
            let end = index + (next.isWord(["niz", "than", "ніж", "як", "чем"]) ? 2 : 1)
            return (isLess == isNegated ? .equals : .lessThan, end)
        }
        if token.isWord(["ponizej", "poniżej", "below", "under", "до"]) { return (.lessThan, index + 1) }
        if token.isWord(["ok", "ca", "około", "okolo", "about", "approx", "близько", "приблизно"]) {
            return (.approximate, index + (next.isSymbol(["."]) ? 2 : 1))
        }
        return nil
    }

    /// The "g" of "5,2 g" read as a nine with a space before it.
    private func isLoneNine(at index: Int) -> Bool {
        index < tokens.count && tokens[index].kind == .number && tokens[index].text == "9" && unit(at: index + 1) == nil
            && !isSymbol(index + 1, "%")
    }

    // MARK: Recognition errors

    private static let lookalikes: [Character: Character] = [
        "O": "0", "o": "0", "О": "0", "о": "0", "D": "0", "Q": "0", "l": "1", "I": "1", "i": "1", "|": "1", "І": "1", "і": "1",
        "Z": "2", "z": "2", "З": "3", "з": "3", "S": "5", "s": "5", "б": "6", "b": "6", "B": "8", "В": "8",
    ]

    /// "O,5", "l2,4", "1O0", "8,l" and "5, 2": digits that turned into letters or fell apart.
    private func misread(at start: Int) -> (PrintedNumber, Int)? {
        var digits = "", end = start
        var hasLetter = false, hasDigit = false
        scan: while end < tokens.count, end == start || line.text.touchesPrevious(end) {
            let token = tokens[end]
            switch token.kind {
            case .number:
                if token.text.contains("/") { return nil }
                digits += token.text
                hasDigit = true
            case .symbol where [",", "."].contains(token.text):
                let next = end + 1
                guard end > start, next < tokens.count, line.text.touchesPrevious(next), tokens[next].kind != .symbol
                else { break scan }
                digits += "."
            case .word, .symbol:
                if hasDigit, unit(at: end) != nil { break scan }
                let written = line.text.sourceText(end..<end + 1)
                let read = written.compactMap { $0.isNumber ? $0 : Self.lookalikes[$0] }
                guard read.count == written.count else { break scan }
                hasLetter = true
                hasDigit = hasDigit || written.contains(where: \.isNumber)
                digits += String(read)
            }
            end += 1
        }
        if !hasLetter { return brokenDecimal(at: start) }
        // A lone "O g" is a zero. Any other word without digits is a word.
        let isZero = digits == "0" && unit(at: end) != nil
        guard hasDigit || isZero, let suggestion = Rational(canonical: digits.replacing(",", with: ".")) else { return nil }
        let written = line.text.sourceText(start..<end)
        return (PrintedNumber(value: nil, written: written, problem: .letterInNumber, suggestion: suggestion), end)
    }

    /// "5, 2 g": the space may hide a decimal, or two values.
    private func brokenDecimal(at start: Int) -> (PrintedNumber, Int)? {
        guard start + 2 < tokens.count, tokens[start].kind == .number, tokens[start].value?.isWhole == true,
              tokens[start + 1].isSymbol([",", "."]), line.text.touchesPrevious(start + 1), !line.text.touchesPrevious(start + 2),
              tokens[start + 2].kind == .number, tokens[start + 2].text.count <= 2, unit(at: start + 3) != nil,
              let suggestion = Rational(canonical: tokens[start].text + "." + tokens[start + 2].text) else { return nil }
        let written = line.text.sourceText(start..<start + 3)
        return (PrintedNumber(value: nil, written: written, problem: .unclearSeparator, suggestion: suggestion), start + 3)
    }
}
