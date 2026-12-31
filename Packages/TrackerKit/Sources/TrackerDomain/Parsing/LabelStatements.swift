/// A fact printed outside the nutrition table.
struct LabelClaim: Sendable {
    var value: Measure
    var evidence: LabelEvidence
    /// Height of a number that stands alone, such as a large "500 g" on the front. `nil` when words say what it is.
    var bareHeight: Double?
}

/// Reads what the pack holds: net content, pieces, servings and spoon equivalents.
struct LabelStatementReader {
    private struct Amount {
        var measure: Measure
        /// "4 x 125 g"
        var count: Rational?
        var isImperial: Bool
        var tokens: Range<Int>

        var total: Measure { Measure(measure.amount * (count ?? 1), measure.unit) }
    }

    private let scanner: LabelScanner
    /// Lines of the nutrition tables.
    private let factLines: Set<Int>
    private(set) var claims: [LabelField: [LabelClaim]] = [:]
    private(set) var calibrations: [SpoonCalibration] = []
    /// Lines that state something about the pack, so they do not name the product.
    private(set) var usedLines: Set<Int> = []

    init(_ scanner: LabelScanner, _ panels: LabelPanelReader) {
        self.scanner = scanner
        factLines = panels.usedLines
        readHeadings(panels.headings)
        for (index, passage) in passages.all.enumerated() { read(passage, after: index > 0 ? passages.all[index - 1] : nil) }
        let readable = layout.lines.indices.filter(isReadable)
        // Next to nutrition facts a lone "13 g" is a value whose name was not recognised, unless it is printed larger.
        let hasFacts = readable.filter(namesNutrient).count > 1
        let heights = layout.lines.map(\.box.height).sorted()
        for line in readable {
            readEquivalents(line)
            let isLoose = !factLines.contains(line) && !usedLines.contains(line)
            let isAlone = !hasFacts && layout.row(of: line).count == 1
            if isLoose, isAlone || layout.lines[line].box.height > heights[heights.count / 2] * 1.2 { readBareAmount(line) }
        }
    }

    private func namesNutrient(_ line: Int) -> Bool {
        let tokens = layout.lines[line].tokens
        return tokens.indices.contains { LabelLexicon.name(tokens, at: $0)?.nutrient != nil }
    }

    private var layout: LabelLayout { scanner.layout }
    private var passages: LabelPassages { scanner.passages }

    private mutating func claim(_ field: LabelField, _ value: Measure, _ text: String, _ line: Int, bareHeight: Double? = nil) {
        guard value.amount.isPositive else { return }
        usedLines.insert(line)
        let evidence = LabelEvidence(imageID: layout.imageID, text: text)
        claims[field, default: []].append(LabelClaim(value: value, evidence: evidence, bareHeight: bareHeight))
    }

    // MARK: Amounts

    private func amounts(_ line: Int, _ range: Range<Int>) -> [Amount] {
        let content = layout.lines[line], tokens = content.tokens
        let reader = LabelNumberReader(line: content)
        var found: [Amount] = []
        var count: Rational?
        var index = range.lowerBound
        while index < range.upperBound {
            guard let (number, end) = reader.number(at: index), end <= range.upperBound else {
                index += 1
                continue
            }
            let isTimes = end < tokens.count && (tokens[end].isWord(["x", "х"]) || tokens[end].isSymbol(["×", "*"]))
            if isTimes, let value = number.value, number.measure?.unit.isWeightOrVolume != true {
                count = value
                index = end + 1
                continue
            }
            if let measure = number.measure, !number.isPercent {
                let isImperial = tokens[index..<end].contains { ["oz", "lb", "lbs", "ounce", "ounces"].contains($0.folded) }
                found.append(Amount(measure: measure, count: count, isImperial: isImperial, tokens: index..<end))
            }
            count = nil
            index = end
        }
        return found
    }

    /// Metric first: "NET WT 17.6 OZ (500 g)" states the same content twice.
    private static func content(_ amounts: [Amount], _ unit: MeasureUnit) -> Amount? {
        let matching = amounts.filter { $0.measure.unit == unit }
        return matching.first { !$0.isImperial } ?? matching.first
    }

    private mutating func claimContent(_ amounts: [Amount], _ text: String, _ line: Int, bareHeight: Double? = nil) {
        for (unit, field) in [(MeasureUnit.gram, LabelField.netWeight), (.milliliter, .netVolume)] {
            guard let amount = Self.content(amounts, unit) else { continue }
            claim(field, amount.total, text, line, bareHeight: bareHeight)
            // "4 x 125 g", "500 g (4 x 125 g)"
            if let parts = amounts.first(where: { $0.count != nil && $0.total == amount.total }), let count = parts.count {
                claim(.pieces, Measure(count, .piece), text, line, bareHeight: bareHeight)
                if unit == .gram { claim(.pieceWeight, parts.measure, text, line, bareHeight: bareHeight) }
            }
        }
        if let pieces = amounts.first(where: { $0.measure.unit == .piece }) {
            claim(.pieces, pieces.total, text, line, bareHeight: bareHeight)
        }
        if let servings = amounts.first(where: { $0.measure.unit == .serving }), servings.measure.amount > 1 {
            claim(.servings, servings.total, text, line, bareHeight: bareHeight)
        }
    }

    // MARK: Statements with words

    private mutating func read(_ passage: LabelPassage, after previous: LabelPassage?) {
        guard passage.topic.isMeasure, let part = passage.parts.first else { return }
        var line = part.line
        var text = scanner.text(of: passage)
        var found = amounts(line, part.tokens)
        if found.isEmpty, passage.topic != .servingCount {
            if let before = amounts(line, 0..<part.tokens.lowerBound).last, before.tokens.upperBound == part.tokens.lowerBound,
               !isAfterPreposition(line, before.tokens.lowerBound) {
                found = [before]  // "500 g netto"
                text = layout.lines[line].text.source
            } else if !factLines.contains(line), let next = neighbour(of: line) {
                found = amounts(next, layout.lines[next].tokens.indices)
                text += " " + layout.lines[next].text.source
                line = next
            }
        }
        let weights = found.filter(\.measure.unit.isWeightOrVolume)
        switch passage.topic {
        case .netContent:
            claimContent(found, text, line)
        case .drainedWeight:
            // "Masa netto / masa po odsączeniu: 400 g / 240 g"
            let namesBoth = previous?.topic == .netContent && weights.count == 2 && previous?.parts.last.map {
                $0.line == part.line && amounts($0.line, $0.tokens).isEmpty
            } == true
            if namesBoth { claimContent([weights[0]], text, line) }
            if let drained = (namesBoth ? weights[1] : weights.first), drained.measure.unit == .gram {
                claim(.drainedWeight, drained.measure, text, line)
            }
        case .servingSize:
            let size = weights.first { !$0.isImperial } ?? weights.first ?? found.first { $0.measure.unit == .piece }
            if let size { claim(.servingSize, size.measure, text, line) }
        case .servingCount:
            if let count = layout.lines[line].tokens[part.tokens].compactMap(\.value).first {
                claim(.servings, Measure(count, .serving), text, line)
            }
        default:
            break
        }
    }

    /// "Masa netto" in one box and "500 g" to the right of it or below.
    private func neighbour(of line: Int) -> Int? {
        let right = layout.row(of: line).drop { $0 != line }.dropFirst().first
        let below = layout.blocks.first { $0.contains(line) }?.drop { $0 != line }.dropFirst().first
        return [right, below].compactMap { $0 }.first { layout.lines[$0].tokens.first?.kind == .number }
    }

    private func isAfterPreposition(_ line: Int, _ index: Int) -> Bool {
        index > 0 && layout.lines[line].tokens[index - 1].isWord(["w", "na", "per", "в", "у", "на", "za", "за"])
    }

    /// "Porcja (30 g)", "1 miarka (30 g)" above a column.
    private mutating func readHeadings(_ headings: [LabelHeading]) {
        for heading in headings {
            guard let size = heading.size else { continue }
            equate(heading.basis, nil, size, layout.lines[heading.line].text.source, heading.line)
        }
    }

    // MARK: Equivalents

    /// "1 miarka = 30 g", "2 tbsp (32 g)", "по 3 в упаковці"
    private mutating func readEquivalents(_ line: Int) {
        let text = layout.lines[line].text.source
        let mentions = QuantityParser.parse(text).mentions
        let countsServings = layout.lines[line].tokens.indices.contains { passages.topic(line, $0) == .servingCount }
        for mention in mentions where mention.role == .perPackageCount && mention.quantity.low == nil {
            let isServing = mention.quantity.unit == .serving
            if isServing || !countsServings {
                claim(isServing ? .servings : .pieces, Measure(mention.quantity.value, mention.quantity.unit), text, line)
            }
        }
        for (first, second) in zip(mentions, mentions.dropFirst()) {
            guard Self.isLink(text[first.range.upperBound..<second.range.lowerBound]),
                  first.quantity.low == nil, second.quantity.low == nil,
                  first.quantity.unit.isWeightOrVolume != second.quantity.unit.isWeightOrVolume else { continue }
            let (counted, weight) = first.quantity.unit.isWeightOrVolume ? (second, first) : (first, second)
            guard counted.quantity.fraction == 1, counted.role != .perPackageCount else { continue }
            equate(
                Measure(counted.quantity.value, counted.quantity.unit), counted.quantity.fill,
                Measure(weight.quantity.value, weight.quantity.unit), text, line
            )
        }
    }

    /// "=", "(" or just a space. A dot may close "ст. л.", but alone it ends the sentence.
    private static func isLink(_ between: Substring) -> Bool {
        let signs = between.filter { !$0.isWhitespace }
        return !between.isEmpty && signs != "." && signs.allSatisfy { "=(:-–—~≈.".contains($0) }
    }

    private mutating func equate(
        _ counted: Measure, _ fill: SpoonCalibration.Fill?, _ size: Measure, _ text: String, _ line: Int
    ) {
        guard let each = size.amount.divided(by: counted.amount), each.isPositive else { return }
        switch counted.unit {
        case .tablespoon, .teaspoon, .scoop:
            let calibration = SpoonCalibration(
                unit: counted.unit, fill: fill ?? .level, equals: Measure(each, size.unit), origin: .label
            )
            if !calibrations.contains(calibration) { calibrations.append(calibration) }
        case .serving:
            claim(.servingSize, Measure(each, size.unit), text, line)
        case .piece, .slice:
            if size.unit == .gram { claim(.pieceWeight, Measure(each, .gram), text, line) }
        case .package where counted.amount == 1:
            claimContent([Amount(measure: size, isImperial: false, tokens: 0..<0)], text, line)
        default:
            break
        }
    }

    // MARK: Numbers without words

    /// "500 g" or "4 x 125 g" with nothing else in the line. On a front this is the net content.
    private mutating func readBareAmount(_ line: Int) {
        let content = layout.lines[line]
        let found = amounts(line, content.tokens.indices)
        guard !found.isEmpty else { return }
        let read = found.reduce(into: Set<Int>()) { $0.formUnion($1.tokens) }
        let hasOtherWords = content.tokens.indices.contains { index in
            // "e" is how the estimated sign "℮" is usually read.
            let token = content.tokens[index]
            return !read.contains(index) && token.kind == .word && !["e", "е", "x", "х"].contains(token.text)
        }
        // Nobody declares "8,0 g". That is a nutrition value that lost its name.
        let hasDecimals = found.contains { amount in
            let numbers = content.tokens[amount.tokens].filter { $0.kind == .number }
            return amount.measure.unit == .gram && numbers.contains { $0.text.contains { ".,".contains($0) } }
        }
        let isContent = !hasDecimals && found.allSatisfy { $0.total.amount >= 2 && !$0.measure.unit.needsCalibration }
        if isContent, !hasOtherWords { claimContent(found, content.text.source, line, bareHeight: content.box.height) }
    }

    /// Ingredients and storage advice also contain amounts.
    private func isReadable(_ line: Int) -> Bool {
        !layout.lines[line].tokens.indices.contains { [.ingredients, .mayContain].contains(passages.topic(line, $0)) }
    }
}
