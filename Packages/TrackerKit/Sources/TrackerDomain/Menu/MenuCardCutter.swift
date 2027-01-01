/// Cuts one column of rows into dish cards.
///
/// Apps order a card differently: name, description, price; or name, price, description. No single row
/// settles which one it is, so whole-column readings are scored and the best one wins. The scores only
/// compare readings with each other. They are layout heuristics, not measurements, and no nutrition or
/// money value depends on them.
struct MenuCardCutter {
    struct Card: Sendable {
        var name: [MenuRow] = []
        var details: [MenuRow] = []
        var values: [MenuRow] = []
        var options: [MenuAddOn] = []
        var rows: [MenuRow] = []
        /// The top or bottom edge of the picture hides part of the card.
        var isCutOff = false
        /// First card of its column. What looks like a name may be the description of a card whose name
        /// has scrolled off the screen.
        var isFirst = false
    }

    /// Restaurants print the name first. Shops also put the price above it.
    private enum Style: CaseIterable { case priceLast, priceSecond, priceFirst }

    /// What scoring needs to know about a row, read once.
    private struct Traits {
        /// `hasPrice` includes a number whose unit nobody could read. It marks a dish of its own, whatever it is.
        var isText = false, isOption = false, hasPrice = false, hasSize = false, isSoldOut = false, isCategory = false
        var titleScore = 0.0, length = 0
        /// Space below the row beyond normal line spacing, in letter heights. Zero inside a card.
        var gapBelow = 0.0
        /// Read as a name, it goes on in the row below.
        var isContinued = false
    }

    private let rows: [MenuRow]
    private let options: [Int: MenuAddOn]
    private var traits: [Traits] = []
    private var hasCardGaps = false
    private let hasBasePrice: Bool
    /// Cards are told apart by prices or sold-out marks. Without either, by their weights.
    private let hasPrices: Bool
    private let innerGap: Double
    private let textHeight: Double
    private let widestText: Double
    private let isUniform: Bool

    static func cards(in rows: [MenuRow]) -> [Card] {
        MenuCardCutter(rows).bestReading()
    }

    // MARK: Preparation

    private init(_ source: [MenuRow]) {
        var rows: [MenuRow] = [], options: [Int: MenuAddOn] = [:]
        let hasBasePrice = source.contains { !$0.basePrices.isEmpty }
        var isInsideOptions = false
        for (position, row) in source.enumerated() {
            if row.lines.contains(where: { $0.role == .optionsHeading }) {
                isInsideOptions = true
                continue
            }
            if isInsideOptions, Self.endsOptions(source, at: position) { isInsideOptions = false }
            let text = row.text
            if isInsideOptions {
                let price = row.extraPrices.first ?? row.basePrices.first
                if row.hasText {
                    rows.append(row)
                    options[rows.count - 1] = MenuAddOn(name: text, price: price)
                } else if let price, let last = rows.indices.last, options[last] != nil {
                    options[last]?.price = price
                }
                continue
            }
            if let price = row.extraPrices.first {
                if row.hasText {
                    rows.append(row)
                    options[rows.count - 1] = MenuAddOn(name: Self.withoutAddVerb(text), price: price)
                    continue
                }
                // "+60 ₴" under its name. When nothing else on the page has a price, "+ 239 ₴" is a buy button.
                if hasBasePrice, let last = rows.indices.last, rows[last].hasText, rows[last].basePrices.isEmpty,
                   options[last] == nil {
                    options[last] = MenuAddOn(name: Self.withoutAddVerb(rows[last].text), price: price)
                    continue
                }
                var button = row
                for index in button.lines.indices {
                    for mark in button.lines[index].prices.indices { button.lines[index].prices[mark].isExtra = false }
                }
                rows.append(button)
                continue
            }
            rows.append(row)
        }
        self.rows = rows
        self.options = options
        self.hasBasePrice = rows.contains { !$0.basePrices.isEmpty }
        hasPrices = self.hasBasePrice || rows.contains { row in row.isSoldOut || row.lines.contains(where: \.isPriceUnsettled) }
        let gaps = zip(rows, rows.dropFirst()).map { max(0, $1.top - $0.bottom) }.sorted()
        let heights = rows.filter(\.hasText).map(\.height).sorted()
        textHeight = heights.isEmpty ? 0.02 : heights[heights.count / 2]
        // Most neighbours belong to the same card, so a small gap is the normal one.
        innerGap = gaps.isEmpty ? 0 : gaps[gaps.count / 4]
        let widths = Set(rows.flatMap(\.lines).map(\.box.width))
        isUniform = widths.count <= 1
        widestText = rows.flatMap(\.lines).filter(\.hasText).map(\.box.maxX).max() ?? 1
        traits = rows.indices.map { index in
            let row = rows[index], isOption = options[index] != nil
            return Traits(
                isText: row.hasText && !isOption, isOption: isOption,
                hasPrice: !row.basePrices.isEmpty || !isOption && !row.unclearNumbers.isEmpty,
                hasSize: !row.portions.isEmpty, isSoldOut: row.isSoldOut, isCategory: row.isCategory,
                titleScore: row.hasText ? titleScore(row) : 0, length: row.text.count,
                gapBelow: gapPenalty(below: index)
            )
        }
        hasCardGaps = traits.dropLast().contains { $0.gapBelow > 1 }
        for index in rows.indices.dropLast() { traits[index].isContinued = isNameContinued(below: index) }
    }

    /// The menu goes on: a category, or a dish with a weight or a description of its own. An extra has a name and a price.
    private static func endsOptions(_ rows: [MenuRow], at start: Int) -> Bool {
        if rows[start].isCategory { return true }
        guard rows[start].hasText, rows[start].extraPrices.isEmpty,
              let end = rows.indices[start...].prefix(5).first(where: { !rows[$0].basePrices.isEmpty || !rows[$0].extraPrices.isEmpty }),
              rows[end].extraPrices.isEmpty else { return false }
        let own = rows[start...end]
        return own.contains { !$0.portions.isEmpty } || own.dropFirst().contains(where: \.hasText)
    }

    private static func withoutAddVerb(_ text: String) -> String {
        guard let first = text.split(separator: " ").first,
              MenuLexicon.addVerbs.contains(TextNormalizer.normalize(String(first))) else { return text }
        let rest = text.dropFirst(first.count).drop { $0 == " " }
        return rest.isEmpty ? text : rest.prefix(1).uppercased() + String(rest.dropFirst())
    }

    // MARK: Best reading

    private struct Step { var score: Double; var end: Int; var isCard: Bool }

    private func bestReading() -> [Card] {
        guard hasPrices || !options.isEmpty || rows.contains(where: { !$0.portions.isEmpty }) else { return [] }
        var best: (score: Double, cards: [Card]) = (-.infinity, [])
        for style in Style.allCases {
            // plan[i] is the best way to read rows from i to the end.
            var plan = Array(repeating: Step(score: 0, end: rows.count, isCard: false), count: rows.count + 1)
            for start in rows.indices.reversed() {
                var choice = Step(score: skipScore(start) + plan[start + 1].score, end: start + 1, isCard: false)
                for end in (start + 1)...min(start + 40, rows.count) {
                    let score = cardScore(start..<end, style) + plan[end].score
                    if score > choice.score { choice = Step(score: score, end: end, isCard: true) }
                }
                plan[start] = choice
            }
            guard plan[0].score > best.score else { continue }
            var cards: [Card] = [], index = 0
            while index < rows.count {
                if plan[index].isCard {
                    for part in dishes(in: index..<plan[index].end) { cards.append(card(part, isFirst: cards.isEmpty)) }
                }
                index = plan[index].end
            }
            best = (plan[0].score, cards)
        }
        return best.cards
    }

    /// Where names could not be read, the values of several dishes end up below one name. Only the first ones are its own.
    /// The rest is kept without a name, so that it is reported and not given to anybody.
    private func dishes(in range: Range<Int>) -> [Range<Int>] {
        var prices: [Int] = []
        for index in range where isAnchor(index) {
            // The old price stands right above or below the new one.
            if prices.last == index - 1, traits[index - 1].gapBelow < 1 { prices[prices.count - 1] = index } else { prices.append(index) }
        }
        guard prices.count > 1, !isListOfSizes(range, prices) else { return [range] }
        let between = prices[0]..<prices[1]
        let gap = between.max { traits[$0].gapBelow < traits[$1].gapBelow } ?? prices[0]
        let hasOwnSize = range.contains { $0 <= prices[0] && traits[$0].hasSize }
        let end = traits[gap].gapBelow > 0.5 ? gap + 1 : hasOwnSize ? prices[0] + 1 : prices[1]
        return [range.lowerBound..<end] + dishes(in: end..<range.upperBound)
    }

    /// "300 г", "199 ₴", "450 г", "259 ₴" below each other: more for more money, and nothing else in between.
    private func isListOfSizes(_ range: Range<Int>, _ prices: [Int]) -> Bool {
        let sizes = range.filter { traits[$0].hasSize }, amounts = prices.compactMap { rows[$0].basePrices.first?.amount }
        let weights = sizes.compactMap { rows[$0].portions.first?.total }
        func grows(_ values: [Rational]) -> Bool { zip(values, values.dropFirst()).allSatisfy { $0 < $1 } }
        return sizes.count == prices.count && amounts.count == prices.count && grows(weights) && grows(amounts)
            && (prices[0]..<prices[prices.count - 1]).allSatisfy { traits[$0].gapBelow < 1 && (!traits[$0].isText || traits[$0].hasSize) }
    }

    // MARK: Scores

    /// Leaving a row out: a heading, a banner, or any other sentence that is not part of a card.
    private func skipScore(_ index: Int) -> Double {
        let row = traits[index]
        if row.isOption { return -3 }
        if row.hasPrice || row.isSoldOut { return -4 }
        if row.isCategory { return 1.5 }
        if !row.isText { return row.hasSize ? -2 : -0.2 }
        let isIsolated = (index == 0 || traits[index - 1].gapBelow > 0.5) && row.gapBelow > 0.5
        return isIsolated ? 0.6 : -0.7
    }

    private func cardScore(_ range: Range<Int>, _ style: Style) -> Double {
        let texts = range.filter { traits[$0].isText }
        let anchors = range.filter(isAnchor)
        var score = 0.0
        // One price per card. Prices with nothing between them are one price: old and new, or two sizes.
        let groups = groupCount(anchors, separatedBy: texts)
        let isAtEnd = range.upperBound == rows.count
        let sizes = range.filter { traits[$0].hasSize }
        if groups > 0 {
            score += 4 - 6 * Double(groups - 1)
        } else if range.contains(where: { traits[$0].isSoldOut }) {
            // A sold-out card may hide its price. If others show one, look for this card's price first.
            score += hasBasePrice ? 0.5 : 3
        } else if isAtEnd || texts.isEmpty && range.lowerBound == 0 {
            score -= 0.5  // The rest is below the screen, or these are options of a dish further up.
        } else {
            score -= sizes.isEmpty ? 6 : 2.5
        }
        score -= 3 * Double(max(0, groupCount(sizes, separatedBy: texts) - 1))
        // Options belong to the dish above them, however far down the page they start.
        for index in range.dropLast() where !traits[index + 1].isOption { score -= traits[index].gapBelow }

        // Cards on this page are spaced apart, so an edge between two tight rows is unlikely.
        if hasCardGaps, !isAtEnd, traits[range.upperBound - 1].gapBelow < 0.3 { score -= 1 }

        // At an edge of the picture the name may be hidden while its price, set beside it, is still visible.
        let isAtTop = range.lowerBound == 0
        let isAlone = isAtEnd && range.count == 1 && !isAtTop && traits[range.lowerBound - 1].gapBelow > 0.5
        guard let title = texts.first else { return score - ((isAtTop || isAlone) && groups > 0 ? 1 : 5) }
        score += traits[title].titleScore
        // "овочі" right below "Курка, рис," is the rest of a description.
        if title > 0, traits[title - 1].isText, traits[title - 1].gapBelow < 0.3, isLowercase(title), !isLowercase(title - 1) { score -= 2 }
        for index in range.lowerBound..<title {
            if style == .priceFirst, traits[index].hasPrice || traits[index].hasSize { continue }
            score -= traits[index].isSoldOut || isAtTop && index == 0 ? 1 : traits[index].hasSize ? 3 : 4
        }
        if style == .priceFirst { score -= anchors.first.map { $0 < title } == true ? 1 : 4 }
        let name = nameRows(from: title, in: texts)
        let details = texts.dropFirst(name.count)
        for index in details {
            score += max(-0.5, min(0.5, -0.5 * traits[index].titleScore))
            if let price = anchors.first, style == .priceLast ? index > price : index < price { score -= 2 }
        }
        if let first = details.first {
            let nameLength = name.map { traits[$0].length }.reduce(0, +)
            score += details.map { traits[$0].length }.reduce(0, +) > nameLength ? 0.4 : -0.4
            // Two name-like rows in a row, then a description: the upper one was a heading.
            if let second = details.dropFirst().first, first == title + name.count, !traits[title].hasPrice,
               traits[first].titleScore > 0.8, traits[second].titleScore < 0 { score -= 0.8 }
        }
        return score
    }

    private func isLowercase(_ index: Int) -> Bool { rows[index].text.first(where: \.isLetter)?.isLowercase == true }

    /// Rows that mark a card. Menus without prices are read by their weights.
    private func isAnchor(_ index: Int) -> Bool {
        !traits[index].isOption && (hasPrices ? traits[index].hasPrice : traits[index].hasSize)
    }

    private func groupCount(_ indices: [Int], separatedBy texts: [Int]) -> Int {
        guard !indices.isEmpty else { return 0 }
        return 1 + zip(indices, indices.dropFirst()).filter { a, b in texts.contains { a < $0 && $0 <= b } }.count
    }

    private func gapPenalty(below index: Int) -> Double {
        guard index + 1 < rows.count else { return 2.5 }
        let extra = rows[index + 1].top - rows[index].bottom - max(innerGap * 1.3, textHeight * 0.6)
        return max(0, min(2.5, extra / textHeight * 1.2))
    }

    /// Names are short, start with a capital and have no commas. Descriptions are the opposite.
    private func titleScore(_ row: MenuRow) -> Double {
        let text = row.text
        let words = row.lines.flatMap(\.words).filter { $0.contains(where: \.isLetter) }
        let commas = text.filter { $0 == "," }.count
        var score = text.first(where: \.isLetter)?.isLowercase == true && text.first?.isNumber != true ? -1.5 : 0.5
        score += words.count <= 5 ? 0.5 : words.count <= 7 ? 0 : -1
        score += commas == 0 ? 0.3 : commas == 1 ? -0.5 : -1.2
        if let last = text.last, ".,!".contains(last), !text.hasSuffix("...") { score -= 0.6 }
        if row.isCategory { score -= 0.8 }
        // "8 шт" and "30 см / 40 см" describe a dish, they do not name one.
        if text.first?.isNumber == true, words.count == 1 && words[0].count <= 3 || words.allSatisfy(MenuLexicon.counters.contains) { score -= 2 }
        if !isUniform { score += max(-0.6, min(0.6, (row.height / textHeight - 1) * 3)) }
        return score
    }

    /// A long name takes up to three rows.
    private func nameRows(from title: Int, in texts: [Int]) -> [Int] {
        var found = [title]
        while let last = found.last, found.count < 3, traits[last].isContinued, texts.contains(last + 1) {
            found.append(last + 1)
        }
        return found
    }

    private static let connectors: Set<String> = [
        "з", "із", "зі", "та", "і", "й", "в", "у", "на", "with", "and", "in", "z", "ze", "w", "i", "na",
    ]

    /// The second half of a name follows a word like "з", or fills a wide row and goes on with a small letter.
    private func isNameContinued(below index: Int) -> Bool {
        let next = rows[index + 1]
        guard next.hasText, !traits[index].hasPrice, !traits[index].hasSize else { return false }
        if let last = rows[index].lines.last?.words.last, Self.connectors.contains(last) { return true }
        let isWide = !isUniform && (rows[index].lines.map(\.box.maxX).max() ?? 0) >= widestText * 0.85
        let isSameSize = abs(next.height / max(rows[index].height, 0.0001) - 1) < 0.1
        return isWide && isSameSize && next.text.first?.isLowercase == true && !next.text.contains(",")
    }

    // MARK: Result

    private func card(_ range: Range<Int>, isFirst: Bool) -> Card {
        var card = Card()
        card.isFirst = isFirst
        card.rows = range.map { rows[$0] }
        let texts = range.filter { traits[$0].isText }
        let name = texts.first.map { nameRows(from: $0, in: texts) } ?? []
        card.name = name.map { rows[$0] }
        card.details = texts.dropFirst(name.count).map { rows[$0] }
        card.values = range.filter { !rows[$0].hasText }.map { rows[$0] }
        card.options = range.compactMap { options[$0] }
        let isMissingTop = isFirst && (texts.first.map { traits[$0].titleScore < 0 } ?? true)
        let isMissingBottom = range.upperBound == rows.count && !range.contains { isAnchor($0) || traits[$0].isSoldOut }
        card.isCutOff = isMissingTop || isMissingBottom || name.isEmpty
        return card
    }
}
