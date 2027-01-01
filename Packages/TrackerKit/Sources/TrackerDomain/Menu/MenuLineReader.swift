/// One recognised line after its prices, sizes and nutrition were read and cut out of the text.
struct MenuLine: Sendable {
    struct PriceMark: Sendable {
        var price: MenuPrice
        /// "+60 ₴": the price of an extra, not of the dish.
        var isExtra: Bool
    }

    /// Half of a value whose other half is on another line.
    enum LoosePart: Sendable {
        case numbers([Rational], isMinimum: Bool, isExtra: Bool)
        case currency(MenuCurrency)
        case size(MeasureUnit, Rational)
    }

    /// Numbers without a unit after the text: "Борщ український 350 145". Only the whole page tells what they are.
    struct Ending: Sendable {
        var numbers: [Rational]
        /// The text without them.
        var text: String
        /// "Борщ 350 г 145": with a size in between, the number cannot belong to the name.
        var followsValue: Bool
    }

    /// One heading above the columns of a printed menu, with its unit if it states one.
    struct Column: Sendable {
        let kind: MenuLexicon.Column
        var size: (unit: MeasureUnit, factor: Rational)?
        var currency: MenuCurrency?
        let x: Double
    }

    enum Role: Sendable {
        case content
        /// Buttons, ratings, delivery times, banners. Never part of a dish.
        case interface
        case optionsHeading
    }

    var box: NormalizedRect
    let confidence: Double
    let source: String
    /// Which line of the picture it is.
    var place = 0
    /// Text without the values, in the original letter case.
    var text = ""
    var prices: [PriceMark] = []
    var portions: [MenuPortion] = []
    var facts: [LabelFact] = []
    /// "на 100 г", which may stand on its own line above the numbers.
    var nutritionBasis: Measure?
    /// "130/180 грн": all numbers joined to the last one. Prices of several sizes, or a weight and a price. Only the
    /// whole card tells, so `prices` holds the last one alone.
    var priceSeries: [Rational] = []
    var loosePart: LoosePart?
    var ending: Ending?
    /// Numbers next to the text that could be a price or a weight.
    var unclear: [Rational] = []
    /// It is a price, and nobody can tell of which dish.
    var isPriceUnsettled = false
    var columns: [Column] = []
    var isSoldOut = false
    var isCategory = false
    var role = Role.content

    /// Nobody can tell which dish the values belong to. They stay numbers without a meaning.
    mutating func unsettle() {
        isPriceUnsettled = isPriceUnsettled || !prices.isEmpty
        unclear += prices.map(\.price.amount) + portions.map(\.total)
        (prices, portions) = ([], [])
    }

    var words: [String] { TextNormalizer.words(text) }
    var hasText: Bool { text.filter(\.isLetter).count >= 2 }
    var isValue: Bool { !prices.isEmpty || !portions.isEmpty || !facts.isEmpty || isSoldOut || loosePart != nil }
    /// Every number without a unit that is large enough for a price or a weight. Smaller ones are counters and ratings.
    var unclearNumbers: [Rational] {
        guard case .numbers(let values, _, _) = loosePart else { return unclear }
        return unclear + values.filter { $0 >= 10 }
    }
}

/// Reads the values printed on one line. A number becomes a price only next to a currency and a weight
/// only next to a weight unit. A number with neither stays a loose part and is never guessed.
struct MenuLineReader {
    private enum Kind: Equatable { case number(Rational), word, symbol }

    private struct Token {
        let kind: Kind
        /// Lowercase, look-alike letters repaired. Digits as printed.
        let text: String
        let range: Range<Int>
        var isUsed = false
    }

    private let visible: [Character]
    private var tokens: [Token] = []

    static func read(_ line: RecognizedLine) -> MenuLine {
        var reader = MenuLineReader(line.text)
        return reader.read(line)
    }

    private init(_ text: String) {
        var visible: [Character] = [], lower: [Character] = []
        for character in text.precomposedStringWithCanonicalMapping {
            guard let normal = TextNormalizer.normalize(String(character)).first else { continue }
            visible.append(character.isLetter ? character : normal)
            lower.append(normal)
        }
        self.visible = visible
        // The slash of "350/50 г" separates parts. The shared scanner would read it as a fraction.
        let numbers = NumberScanner.scan(String(lower.map { $0 == "/" ? "|" : $0 }))
            .filter { $0.range.upperBound <= lower.count }
        var starts = Dictionary(numbers.map { ($0.range.lowerBound, $0) }, uniquingKeysWith: { first, _ in first })
        var index = 0
        while index < lower.count {
            if let number = starts.removeValue(forKey: index) {
                index = number.range.upperBound
                // "1 250" is one number. "350 145" is a weight and a price, because no dish costs that much.
                let groups = number.value < 10_000 ? [lower[number.range]] : lower[number.range].split(separator: " ")
                for group in groups {
                    let text = String(group)
                    let value = groups.count == 1 ? number.value : Rational(canonical: text) ?? number.value
                    tokens.append(Token(kind: .number(value), text: text, range: group.startIndex..<group.endIndex))
                }
            } else if lower[index].isLetter {
                var end = index + 1
                while end < lower.count, lower[end].isLetter
                    || "'-".contains(lower[end]) && end + 1 < lower.count && lower[end + 1].isLetter { end += 1 }
                tokens.append(Token(
                    kind: .word, text: TextNormalizer.unifyScript(String(lower[index..<end])), range: index..<end
                ))
                index = end
            } else {
                if lower[index] != " " {
                    tokens.append(Token(kind: .symbol, text: String(lower[index]), range: index..<index + 1))
                }
                index += 1
            }
        }
    }

    private mutating func read(_ source: RecognizedLine) -> MenuLine {
        var line = MenuLine(box: source.box, confidence: source.confidence, source: source.text)
        if Self.isService(TextNormalizer.words(source.text)) || isClockOrRating {
            line.role = .interface
            return line
        }
        useLeaders()
        line.isSoldOut = takeSoldOut()
        let basis = takeHundredBasis()
        line.facts = readNutrition()
        let startsWithPlus = isSymbol(0, "+") && token(1)?.kind == .word
        (line.prices, line.priceSeries) = readPrices(per: line.facts.isEmpty ? basis : nil)
        if startsWithPlus { for index in line.prices.indices { line.prices[index].isExtra = true } }
        if line.prices.isEmpty { line.nutritionBasis = basis }
        line.portions = readPortions()
        useServings(besideValue: !line.portions.isEmpty || !line.prices.isEmpty)
        line.loosePart = loosePart()
        line.text = line.loosePart == nil ? remainder() : ""
        if MenuLexicon.nutritionHeading.coversAll(line.words) { line.text = "" }
        // "Велика 350 г 125 грн" is a size of the dish above.
        if !line.portions.isEmpty || !line.prices.isEmpty, MenuLexicon.sizeNames.coversAll(line.words) { line.text = "" }
        line.ending = ending()

        let words = line.words
        if line.loosePart == nil { line.columns = columns(line.box) }
        if !line.columns.isEmpty {
            line.role = .interface
        } else if MenuLexicon.optionsHeading.matches(in: words).first?.words.lowerBound == 0, line.prices.isEmpty {
            line.role = .optionsHeading
        } else if !line.isSoldOut, isInterface(words, line) {
            line.role = .interface
        }
        // "овочі" in small letters is the end of an ingredient list, "Овочі" may be a heading.
        line.isCategory = line.text.first?.isUppercase == true && MenuLexicon.category.coversAll(words)
        return line
    }

    /// "Знижка 20% на все меню" is about the shop. "Комбо з безкоштовним напоєм" is still food.
    private static func isService(_ words: [String]) -> Bool {
        guard let first = MenuLexicon.service.matches(in: words).first else { return false }
        let before = words[..<first.words.lowerBound].filter { $0.contains(where: \.isLetter) }
        return before.isEmpty || MenuLexicon.interface.coversAll(before) || !DishLexicon.namesFood(words)
    }

    private func isInterface(_ words: [String], _ line: MenuLine) -> Bool {
        if line.loosePart != nil { return false }
        let letters = words.filter { $0.contains(where: \.isLetter) }
        if letters.isEmpty {
            // Only symbols or percentages are left. With a value next to them the line is still useful.
            return !line.isValue && line.nutritionBasis == nil
        }
        // "Додати за 239 ₴" repeats a price on a button. "Додати сир +25 ₴" is an extra.
        return MenuLexicon.interface.coversAll(letters) && line.portions.isEmpty && line.facts.isEmpty
    }

    // MARK: Token helpers

    private func token(_ index: Int) -> Token? { tokens.indices.contains(index) ? tokens[index] : nil }
    private func isSymbol(_ index: Int, _ symbols: String) -> Bool {
        guard let token = token(index), token.kind == .symbol else { return false }
        return symbols.contains(token.text)
    }
    private func freeNumber(_ index: Int) -> Rational? {
        guard let token = token(index), !token.isUsed, case .number(let value) = token.kind else { return nil }
        return value
    }
    private func freeWord(_ index: Int) -> String? {
        guard let token = token(index), !token.isUsed, token.kind == .word else { return nil }
        return token.text
    }
    private func touches(_ left: Int, _ right: Int) -> Bool {
        guard let a = token(left), let b = token(right) else { return false }
        return a.range.upperBound == b.range.lowerBound
    }
    /// Marks tokens as read, with the full stop of an abbreviation such as "гр." or "грн.".
    private mutating func use(_ range: ClosedRange<Int>) {
        for index in range where tokens.indices.contains(index) { tokens[index].isUsed = true }
        let next = range.upperBound + 1
        if token(range.upperBound)?.kind == .word, isSymbol(next, "."), touches(range.upperBound, next) {
            tokens[next].isUsed = true
        }
    }

    /// "12:45", "10:00 - 22:00", "4.8 (500+)", "25-35 хв", "-20%". Never a line with money: "199 ₴ -17%".
    private var isClockOrRating: Bool {
        let words = tokens.filter { $0.kind == .word }.map(\.text)
        let numbers = tokens.compactMap { token -> Rational? in
            if case .number(let value) = token.kind { return value }
            return nil
        }
        guard !numbers.isEmpty, !tokens.contains(where: { MenuLexicon.currency($0.text) != nil }) else { return false }
        if words.isEmpty {
            let isClock = tokens.indices.contains { index in
                isSymbol(index, ":") && touches(index - 1, index) && touches(index, index + 1)
            }
            let hasStarOrPercent = tokens.contains { $0.kind == .symbol && "★⭐☆%👍♥".contains($0.text) }
            let isRating = numbers[0] <= 5 && !numbers[0].isWhole && (numbers.count > 1 || hasStarOrPercent)
            return isClock || hasStarOrPercent || isRating
        }
        let durations: Set<String> = ["хв", "хвилин", "min", "mins", "minut", "км", "km"]
        return words.allSatisfy(durations.contains)
    }

    /// The dots of "Борщ ........ 145" lead the eye to the price.
    private mutating func useLeaders() {
        var run: [Int] = []
        for index in 0...tokens.count {
            if isSymbol(index, ".…·_") { run.append(index); continue }
            if run.reduce(0, { $0 + (tokens[$1].text == "…" ? 3 : 1) }) > 3 { for dot in run { tokens[dot].isUsed = true } }
            run = []
        }
    }

    /// "Немає в наявності" anywhere, or a part of the line that says nothing else: "Сібас (тимчасово немає)".
    private mutating func takeSoldOut() -> Bool {
        var isSoldOut = false
        var part: [Int] = []
        for index in 0...tokens.count {
            if index < tokens.count, tokens[index].kind != .symbol || isSymbol(index, ":") { part.append(index); continue }
            let positions = part.filter { tokens[$0].kind == .word }, words = positions.map { tokens[$0].text }
            let phrases = MenuLexicon.soldOut.matches(in: words)
            let covered = [MenuLexicon.soldOut, MenuLexicon.soldOutAlone, MenuLexicon.soldOutMoment]
                .reduce(into: Set<Int>()) { found, table in for match in table.matches(in: words) { found.formUnion(match.words) } }
            let saysNothingElse = covered.count == words.count
            if !phrases.isEmpty || saysNothingElse && MenuLexicon.soldOutAlone.contains(words) {
                isSoldOut = true
                for used in saysNothingElse ? part : phrases.flatMap(\.words).map({ positions[$0] }) { tokens[used].isUsed = true }
            }
            part = []
        }
        return isSoldOut
    }

    // MARK: Headings of columns

    /// "Вихід, г" and "Ціна, грн", or both in one line. Empty for anything that says more.
    private func columns(_ box: NormalizedRect) -> [MenuLine.Column] {
        let places = tokens.indices.filter { tokens[$0].kind == .word || MenuLexicon.currency(tokens[$0].text) != nil }
        guard !places.isEmpty, !tokens.contains(where: { if case .number = $0.kind { true } else { false } }) else { return [] }
        let words = places.map { tokens[$0].text }, names = MenuLexicon.columns.matches(in: words)
        var found: [MenuLine.Column] = [], index = 0
        while index < words.count {
            let name = names.first { $0.words.lowerBound == index }
            let end = name?.words.upperBound ?? index + 1
            let first = tokens[places[index]].range.lowerBound, last = tokens[places[end - 1]].range.upperBound
            let x = box.x + box.width * Double(first + last) / 2 / Double(max(visible.count, 1))
            let size = MenuLexicon.size(words[index]), currency = MenuLexicon.currency(words[index])
            if let name {
                found.append(.init(kind: name.value, x: x))
            } else if let size {
                if found.last?.kind != .size { found.append(.init(kind: .size, x: x)) }
                // "Вихід, г/мл" leaves it open.
                found[found.count - 1].size = found[found.count - 1].size == nil ? size : nil
            } else if let currency {
                if found.last?.kind != .price { found.append(.init(kind: .price, x: x)) }
                found[found.count - 1].currency = currency
            } else {
                return []
            }
            index = end
        }
        return found.contains { $0.kind != .name } ? found : []
    }

    // MARK: Nutrition

    /// Takes "на 100 г" or "/100 г" out of the line, so 100 g is never read as the size of the dish.
    private mutating func takeHundredBasis() -> Measure? {
        for index in tokens.indices {
            guard let word = freeWord(index), let size = MenuLexicon.size(word) else { continue }
            let number = freeNumber(index - 1), hasNumber = number != nil
            let lead = hasNumber ? index - 2 : index - 1
            let isIntroduced = isSymbol(lead, "/") || (freeWord(lead).map(Self.prepositions.contains) ?? false)
            guard isIntroduced || number == 100 && isSymbol(index + 1, ":") else { continue }
            let amount = (number ?? 1) * size.factor
            // "350/50 г" is a two-part size, "/кг" and "на 100 г" are a basis.
            if isSymbol(lead, "/"), hasNumber, freeNumber(lead - 1) != nil { continue }
            guard hasNumber ? amount == 100 || amount == 1000 : size.factor == 1000 else { continue }
            use((isIntroduced ? lead : index - 1)...index)
            return Measure(amount, size.unit)
        }
        return nil
    }

    private mutating func readNutrition() -> [LabelFact] {
        var facts: [LabelFact] = []
        let printed = String(visible)
        func add(_ nutrient: NutrientID, _ value: Rational, _ unit: NutrientUnit) {
            facts.append(LabelFact(nutrient, value, unit, visibleText: printed))
        }
        for (code, nutrients) in codeSequences() {
            var values: [Rational] = []
            var cursor = afterServingWords(code.upperBound + 1)
            while values.count < nutrients.count, let token = token(cursor) {
                if let value = freeNumber(cursor) {
                    values.append(value)
                } else if token.kind == .word, !isNutritionUnit(cursor) {
                    break
                }
                cursor += 1
            }
            guard values.count == nutrients.count else { continue }
            for (nutrient, value) in zip(nutrients, values) { add(nutrient, value, nutrient == .energy ? .kcal : .g) }
            use(code.lowerBound...(isNutritionUnit(cursor) ? cursor : cursor - 1))
        }
        for index in tokens.indices {
            guard let word = freeWord(index) else { continue }
            if let unit = MenuLexicon.energyUnit(word), let value = freeNumber(index - 1) {
                add(.energy, value, unit)
                use(index - 1...index)
            } else if MenuLexicon.energyLabels.contains(word), let next = numberAfter(index), !isFollowedByUnit(next) {
                add(.energy, freeNumber(next) ?? 0, .kcal)
                use(index...next)
            } else if let nutrient = MenuLexicon.macro(word) {
                if let next = numberAfter(index), !isSymbol(next + 1, "%") {
                    add(nutrient, freeNumber(next) ?? 0, .g)
                    use(index...(isGram(next + 1) ? next + 1 : next))
                } else if isGram(index - 1), let value = freeNumber(index - 2) {
                    add(nutrient, value, .g)
                    use(index - 2...index)
                }
            }
        }
        readLetterMacros(add)
        if !facts.isEmpty {
            for index in tokens.indices {
                if let word = freeWord(index), MenuLexicon.energyLabels.contains(word) { use(index...index) }
            }
            useServingWords()
        }
        return facts
    }

    private func isGram(_ index: Int) -> Bool { freeWord(index).flatMap(MenuLexicon.size)?.unit == .gram }
    private func isNutritionUnit(_ index: Int) -> Bool {
        isGram(index) || freeWord(index).flatMap(MenuLexicon.energyUnit) != nil
    }

    /// Steps over "на порцію:" or "на 1 порцію:" between a label and its numbers.
    private func afterServingWords(_ index: Int) -> Int {
        var cursor = index
        while let token = token(cursor) {
            let isCount = freeWord(cursor + 1).map(MenuLexicon.servings.contains) ?? false
            let isServingWord = token.kind == .word
                && (MenuLexicon.servings.contains(token.text) || Self.prepositions.contains(token.text))
            guard token.isUsed || token.kind == .symbol || isServingWord || isCount else { break }
            cursor += 1
        }
        return cursor
    }

    private func isFollowedByUnit(_ index: Int) -> Bool {
        guard let next = token(index + 1) else { return false }
        return MenuLexicon.energyUnit(next.text) != nil || MenuLexicon.size(next.text) != nil
            || MenuLexicon.currency(next.text) != nil
    }

    /// Number right after a word, across ":" or "-".
    private func numberAfter(_ index: Int) -> Int? {
        var cursor = index + 1
        while isSymbol(cursor, ":-=.") { cursor += 1 }
        return freeNumber(cursor) == nil ? nil : cursor
    }

    /// "КБЖВ" in "КБЖВ 450/25/12/40" and "Б/Ж/В" in "Б/Ж/В 25/12/40", with what each number after it means.
    private func codeSequences() -> [(code: ClosedRange<Int>, nutrients: [NutrientID])] {
        var found: [(ClosedRange<Int>, [NutrientID])] = []
        var index = 0
        while index < tokens.count {
            guard let word = freeWord(index) else { index += 1; continue }
            if let nutrients = MenuLexicon.macroCodes[word] {
                found.append((index...index, nutrients))
                index += 1
                continue
            }
            var letters = word, cursor = index
            while isSymbol(cursor + 1, "/"), let next = freeWord(cursor + 2) {
                letters += next
                cursor += 2
            }
            let code = letters.replacingOccurrences(of: "ккал", with: "к")
            if cursor > index, let nutrients = MenuLexicon.macroCodes[code] {
                found.append((index...cursor, nutrients))
            }
            index = cursor + 1
        }
        return found
    }

    private mutating func readLetterMacros(_ add: (NutrientID, Rational, NutrientUnit) -> Void) {
        for alphabet in MenuLexicon.macroLetters {
            var hits: [(key: Int, number: Int, nutrient: NutrientID)] = []
            for index in tokens.indices {
                guard let word = freeWord(index), let nutrient = alphabet[word], let number = numberAfter(index),
                      !hits.contains(where: { $0.nutrient == nutrient }) else { continue }
                hits.append((index, number, nutrient))
            }
            guard hits.count >= 2 else { continue }
            for hit in hits {
                add(hit.nutrient, freeNumber(hit.number) ?? 0, .g)
                use(hit.key...(isGram(hit.number + 1) ? hit.number + 1 : hit.number))
            }
            return
        }
    }

    private static let prepositions: Set<String> = ["на", "в", "у", "за", "per", "w", "na", "za"]

    private mutating func useServingWords() {
        for index in tokens.indices where freeWord(index).map(MenuLexicon.servings.contains) ?? false {
            use((freeWord(index - 1).map { $0.count <= 3 } ?? false ? index - 1 : index)...index)
        }
    }

    // MARK: Prices

    private mutating func readPrices(per basis: Measure?) -> (marks: [MenuLine.PriceMark], series: [Rational]) {
        var marks: [MenuLine.PriceMark] = [], series: [Rational] = [], previousEnd: Int?
        for index in tokens.indices {
            guard !tokens[index].isUsed, let currency = MenuLexicon.currency(tokens[index].text) else { continue }
            // "239,- ₴"
            var before = index - 1
            while isSymbol(before, ",.-"), touches(before - 1, before) { before -= 1 }
            let hasBefore = freeNumber(before) != nil, hasAfter = freeNumber(index + 1) != nil
            // "350 ₴239": the sign belongs to the number it touches.
            let isPrefix = hasAfter && (!hasBefore || touches(index, index + 1) && !touches(index - 1, index))
            guard hasBefore || isPrefix else { continue }
            var numberIndex = isPrefix ? index + 1 : before
            let last = max(index, numberIndex)
            // Small raised "00" after the price: the kopecks.
            if !isPrefix, tokens[numberIndex].text == "00", freeNumber(numberIndex - 1) != nil {
                use(numberIndex...numberIndex)
                numberIndex -= 1
            }
            guard let amount = money(numberIndex) else { continue }
            var first = min(index, numberIndex)
            // "130/180 грн": one currency for all of them.
            var joined = [amount]
            while !isPrefix, isSymbol(first - 1, "/"), let earlier = money(first - 2) {
                joined.insert(earlier, at: 0)
                first -= 2
            }
            let isExtra = isSymbol(first - 1, "+")
            let isDiscount = isSymbol(first - 1, "-") && touches(first - 1, first) && !(token(first - 2)?.kind == .word)
            if isExtra || isDiscount { first -= 1 }
            let isMinimum = freeWord(first - 1).map(MenuLexicon.startingFrom.contains) ?? false
            if isMinimum { first -= 1 }
            // "95 грн/125 грн"
            let continues = previousEnd.map { isSymbol(first - 1, "/") && $0 == first - 2 } ?? false
            use(first...last)
            if isDiscount || amount.isZero && !isExtra { continue }
            marks.append(.init(price: MenuPrice(amount, currency, isMinimum: isMinimum, per: basis), isExtra: isExtra))
            series = continues ? series + joined : joined
            previousEnd = last
        }
        return (marks, series.count > 1 ? series : [])
    }

    /// Money has at most two decimals, so "1,250" and "1.250" are thousands here.
    private func money(_ index: Int) -> Rational? {
        guard let value = freeNumber(index) else { return nil }
        let pieces = tokens[index].text.split(whereSeparator: { $0 == "," || $0 == "." })
        if pieces.count == 2, pieces[1].count == 3, pieces[0].count <= 3 {
            return Rational(canonical: String(pieces[0] + pieces[1])) ?? value
        }
        return value
    }

    // MARK: Sizes

    private mutating func readPortions() -> [MenuPortion] {
        struct Group { var parts: [Rational]; var unit: MeasureUnit; var tokens: ClosedRange<Int> }
        var groups: [Group] = []
        for index in tokens.indices {
            guard let word = freeWord(index), let size = MenuLexicon.size(word), let last = freeNumber(index - 1),
                  last.isPositive else { continue }
            var parts = [last], start = index - 1
            while isSymbol(start - 1, "/+"), let previous = freeNumber(start - 2) {
                parts.insert(previous, at: 0)
                start -= 2
            }
            // "2×75 г": two patties of 75 g.
            let isTimes = isSymbol(start - 1, "×*") || ["x", "х"].contains(freeWord(start - 1) ?? "")
            if isTimes, parts.count == 1, let count = freeNumber(start - 2), count.isWhole, count.isPositive {
                parts[0] = parts[0] * count
                start -= 2
            }
            let scaled = parts.map { $0 * size.factor }
            // "350 г / 50 г" is one size written with two units.
            if let previous = groups.last, previous.unit == size.unit, isSymbol(start - 1, "/+"),
               previous.tokens.upperBound == start - 2 {
                groups[groups.count - 1].parts += scaled
                groups[groups.count - 1].tokens = previous.tokens.lowerBound...index
            } else {
                groups.append(Group(parts: scaled, unit: size.unit, tokens: start...index))
            }
        }
        // "Курка 150 г, рис 200 г" weighs ingredients, not the dish, so it stays in the text.
        let isIngredientList = groups.contains { group in
            let before = tokens[..<group.tokens.lowerBound], after = tokens[(group.tokens.upperBound + 1)...]
            let hasWords = { (slice: ArraySlice<Token>) in slice.contains { $0.kind == .word && !$0.isUsed } }
            return hasWords(before) && hasWords(after)
                && (isSymbol(group.tokens.upperBound + 1, ",;") || groups.count > 1)
        }
        if isIngredientList { return [] }
        for group in groups {
            var first = group.tokens.lowerBound
            while isSymbol(first - 1, ":~≈.") || (freeWord(first - 1).map(MenuLexicon.sizeLabels.contains) ?? false) {
                first -= 1
            }
            use(first...group.tokens.upperBound)
        }
        return groups.map { MenuPortion($0.parts, $0.unit) }
    }

    /// "1 порція / 350 г" and "1 порція" alone say how much is served. "На 2 порції" names a dish for two.
    private mutating func useServings(besideValue hasValue: Bool) {
        let isAlone = !tokens.contains { !$0.isUsed && $0.kind == .word && !MenuLexicon.servings.contains($0.text) }
        for index in tokens.indices where freeWord(index).map(MenuLexicon.servings.contains) ?? false {
            let first = freeNumber(index - 1) == nil ? index : index - 1
            let isCounted = first < index && !(freeWord(first - 1).map { ["на", "для", "for", "na", "dla"].contains($0) } ?? false)
            if isAlone || hasValue && isCounted { use(first...index) }
        }
    }

    // MARK: What is left

    private func loosePart() -> MenuLine.LoosePart? {
        let left = tokens.filter { !$0.isUsed }
        if left.count == 1 {
            if let currency = MenuLexicon.currency(left[0].text) { return .currency(currency) }
            if left[0].kind == .word, let size = MenuLexicon.size(left[0].text) { return .size(size.unit, size.factor) }
        }
        // A blurred "239 ₴" comes back as "239 e" or "239 °". The number stays, what it counts is unknown.
        if left.count == 2, case .number(let value) = left[0].kind, isStray(left[1]) {
            return .numbers([value], isMinimum: false, isExtra: false)
        }
        var numbers: [Rational] = [], isMinimum = false, isExtra = false
        for (position, token) in left.enumerated() {
            switch token.kind {
            case .number(let value): numbers.append(value)
            case .symbol where token.text == "+" && position == 0: isExtra = true
            case .symbol where token.text == "/" && !numbers.isEmpty: break
            case .word where position == 0 && MenuLexicon.startingFrom.contains(token.text): isMinimum = true
            default: return nil
            }
        }
        return numbers.isEmpty ? nil : .numbers(numbers, isMinimum: isMinimum, isExtra: isExtra)
    }

    /// One letter or sign that is no unit.
    private func isStray(_ token: Token) -> Bool {
        switch token.kind {
        case .number: false
        case .word: token.text.count == 1 && MenuLexicon.size(token.text) == nil
        case .symbol: !"%:/+-,.№#()[]&*×".contains(token.text)
        }
    }

    /// "Борщ український 350 145": numbers at the very end, with nothing that explains them.
    private func ending() -> MenuLine.Ending? {
        var numbers: [Rational] = [], index = tokens.count - 1, start = tokens.count
        while let token = token(index), !token.isUsed {
            if case .number(let value) = token.kind {
                numbers.insert(value, at: 0)
                start = index
            } else if !isSymbol(index, "/|-•") {
                break
            }
            index -= 1
        }
        guard !numbers.isEmpty, !isSymbol(index, "№#") else { return nil }
        let text = remainder(before: start)
        guard text.filter(\.isLetter).count >= 2 else { return nil }
        return .init(numbers: numbers, text: text, followsValue: token(index)?.isUsed == true)
    }

    /// Text around the values, tidied up but never reworded.
    private func remainder(before end: Int? = nil) -> String {
        var characters = visible
        for (index, token) in tokens.enumerated() where token.isUsed || end.map({ index >= $0 }) ?? false {
            for position in token.range { characters[position] = " " }
        }
        var text = String(characters).split(separator: " ").joined(separator: " ")
        for empty in ["( )", "()", "[ ]", "[]", "(, )", "(/)", "( / )"] {
            text = text.replacingOccurrences(of: empty, with: "")
        }
        text = text.trimmingMenuSeparators()
        if text.hasSuffix("("), !text.contains(")") { text.removeLast() }
        if text.hasPrefix(")"), !text.contains("(") { text.removeFirst() }
        text = text.trimmingMenuSeparators()
        // A comma at the end of the line means the list goes on in the next one.
        let endsWithComma = tokens.last.map { !$0.isUsed && $0.text == "," } ?? false
        return endsWithComma && !text.isEmpty ? text + "," : text
    }
}

extension String {
    /// Drops the bullets, slashes and dashes that separated values from the text.
    func trimmingMenuSeparators() -> String {
        let separators: Set<Character> = [" ", "•", "·", "|", ",", ";", ":", "/", "-", "+", "~", "≈", "*"]
        var text = self[...]
        while let first = text.first, separators.contains(first) { text.removeFirst() }
        while let last = text.last, separators.contains(last) { text.removeLast() }
        return String(text)
    }
}
