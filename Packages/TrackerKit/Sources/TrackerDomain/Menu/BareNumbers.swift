/// Numbers of a printed menu that carry no unit themselves.
///
/// The heading above their column names it, or most rows of the page end in a number, and then it is the price. Any other
/// bare number stays unclear: a wrong guess would turn a price into a weight.
enum BareNumbers {
    static func named(in read: [MenuLine]) -> [MenuLine] {
        var lines = read
        setAsideOddGrams(&lines)
        let currency = currency(of: lines)
        nameByHeading(&lines, currency)
        nameByPosition(&lines, currency)
        for index in lines.indices {
            // "Борщ 350 г 145": the number after the weight is no part of the name. "Сет 24" is a name.
            guard let ending = lines[index].ending, ending.followsValue else { continue }
            lines[index].take(ending)
            lines[index].unclear += ending.numbers.filter { $0 >= 10 }
        }
        return lines
    }

    /// A blurred "374 ₴" may come back as "374 g". Where all other weights say "г" it is not taken for one.
    private static func setAsideOddGrams(_ lines: inout [MenuLine]) {
        func isOdd(_ line: MenuLine) -> Bool {
            line.portions.count == 1 && line.text.isEmpty && line.prices.isEmpty && line.source.last.map { "gqGQ".contains($0) } == true
        }
        let odd = lines.indices.filter { isOdd(lines[$0]) }
        let usual = lines.filter { !$0.portions.isEmpty && $0.source.lowercased().contains("г") }.count
        guard usual >= 2, odd.count * 2 <= usual else { return }
        for index in odd {
            lines[index].loosePart = .numbers(lines[index].portions[0].parts, isMinimum: false, isExtra: false)
            lines[index].portions = []
        }
    }

    /// What the page counts money in: the sign it shows most often, or else the language it is written in.
    private static func currency(of lines: [MenuLine]) -> MenuCurrency? {
        let shown = lines.flatMap { line -> [MenuCurrency] in
            var found = line.prices.map(\.price.currency) + line.columns.compactMap(\.currency)
            if case .currency(let currency) = line.loosePart { found.append(currency) }
            return found
        }
        let counts = Dictionary(grouping: shown, by: \.self).mapValues(\.count)
        if let most = counts.max(by: { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }) { return most.key }
        let letters = lines.flatMap(\.text).filter(\.isLetter)
        if letters.contains(where: { "іїєґІЇЄҐ".contains($0) }) { return .uah }
        return letters.contains { "łżśęąŁŻŚĘĄ".contains($0) } ? .pln : nil
    }

    // MARK: Headings

    private static func nameByHeading(_ lines: inout [MenuLine], _ currency: MenuCurrency?) {
        let headings = lines.indices.filter { !lines[$0].columns.isEmpty }
        guard !headings.isEmpty else { return }
        for index in lines.indices where lines[index].columns.isEmpty {
            let box = lines[index].box
            // The nearest row of headings above. "Страва" next to them is a heading as well.
            guard let nearest = headings.filter({ lines[$0].box.midY < box.maxY }).map({ lines[$0].box.midY }).max() else { continue }
            let row = headings.filter { abs(lines[$0].box.midY - nearest) < lines[$0].box.height }
            if box.y < nearest, nearest < box.maxY {
                if MenuLexicon.columns.coversAll(lines[index].words) { lines[index].role = .interface }
                continue
            }
            let columns = row.flatMap { lines[$0].columns }.filter { $0.kind != .name }.sorted { $0.x < $1.x }
            let numbers: [Rational], isLoose: Bool
            if case .numbers(let values, _, false) = lines[index].loosePart {
                (numbers, isLoose) = (values, true)
            } else if let ending = lines[index].ending {
                (numbers, isLoose) = (ending.numbers, false)
            } else {
                continue
            }
            let owners: [MenuLine.Column]
            if numbers.count == columns.count {
                owners = columns
            } else if numbers.count == 1, isLoose, let near = columns.min(by: { abs($0.x - box.midX) < abs($1.x - box.midX) }),
                      abs(near.x - box.midX) < 0.12 {
                owners = [near]
            } else {
                continue
            }
            guard numbers.allSatisfy(\.isPositive), owners.allSatisfy({ $0.kind == .price ? ($0.currency ?? currency) != nil : $0.size != nil })
            else { continue }
            if let ending = lines[index].ending { lines[index].take(ending) }
            lines[index].loosePart = nil
            for (number, owner) in zip(numbers, owners) {
                if let size = owner.size {
                    lines[index].portions.append(MenuPortion([number * size.factor], size.unit))
                } else if let currency = owner.currency ?? currency {
                    lines[index].prices.append(.init(price: MenuPrice(number, currency), isExtra: false))
                }
            }
        }
    }

    // MARK: No heading

    /// "Борщ ........ 145" in most rows, and hardly a currency anywhere.
    private static func nameByPosition(_ lines: inout [MenuLine], _ currency: MenuCurrency?) {
        guard let currency else { return }
        func isNutrition(_ line: MenuLine) -> Bool {
            !line.facts.isEmpty || line.words.contains { MenuLexicon.macro($0) != nil || MenuLexicon.energyLabels.contains($0) }
        }
        let content = lines.indices.filter { lines[$0].role == .content && !lines[$0].isCategory }
        guard content.filter({ isNutrition(lines[$0]) }).count < 2 else { return }
        /// The last number of a row, and whether a dish stands in front of it.
        var bare: [(line: Int, isFood: Bool)] = []
        var named = 0, above: Int?
        for row in MenuLayout.rowIndices(content, lines) {
            let texts = row.filter { lines[$0].hasText }
            named += texts.isEmpty || texts.contains { lines[$0].text.contains(",") } ? 0 : 1
            let last = row.last { index in
                if case .numbers(let values, _, false) = lines[index].loosePart { return isPrice(values.last) }
                return lines[index].ending.map { isPrice($0.numbers.last) } ?? false
            }
            // "145" may also stand in the row below its name.
            if let last, let owner = texts.first ?? above {
                bare.append((last, DishLexicon.namesFood(lines[owner].words)))
            }
            above = texts.first
        }
        let priced = lines.filter { !$0.prices.isEmpty }.count
        guard bare.count >= 3, bare.count * 2 > named, bare.count > priced * 2, bare.filter(\.isFood).count * 2 >= bare.count else { return }
        for (index, _) in bare {
            var numbers: [Rational] = []
            if case .numbers(let values, _, _) = lines[index].loosePart { numbers = values }
            if let ending = lines[index].ending {
                numbers = ending.numbers
                lines[index].take(ending)
            }
            guard let price = numbers.popLast() else { continue }
            lines[index].loosePart = nil
            lines[index].prices.append(.init(price: MenuPrice(price, currency), isExtra: false))
            lines[index].unclear += numbers.filter { $0 >= 10 }
        }
    }

    private static func isPrice(_ value: Rational?) -> Bool { value.map { $0 >= 10 && $0 <= 10_000 } ?? false }
}

private extension MenuLine {
    /// Cuts the numbers off the text.
    mutating func take(_ ending: Ending) {
        text = ending.text
        self.ending = nil
    }
}
