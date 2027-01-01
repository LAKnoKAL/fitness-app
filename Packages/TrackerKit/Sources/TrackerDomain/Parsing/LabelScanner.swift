/// One meaningful bit of a label line: a nutrient name, a number, "w porcji", "% RWS".
struct LabelPiece: Sendable {
    enum Item: Sendable {
        case name(LabelLexicon.Name)
        case number(PrintedNumber)
        /// A unit without a number that a column can refer to: "w porcji", "на порцію".
        case measure(MeasureUnit)
        case unit(NutrientUnit)
        /// The heading of a column with percentages of a reference intake.
        case percentHeading
        case word
        case symbol(String)
    }

    let item: Item
    let line: Int
    let tokens: Range<Int>
    let x: Double
    /// "w 100 g", "per serving". A slash counts too: "kcal/100 g".
    let preposition: Preposition?

    enum Preposition: Sendable { case word, slash }

    var name: LabelLexicon.Name? { if case .name(let name) = item { name } else { nil } }
    var number: PrintedNumber? { if case .number(let number) = item { number } else { nil } }

    func isSymbol(_ symbols: Set<String>) -> Bool { if case .symbol(let text) = item { symbols.contains(text) } else { false } }
}

/// Cuts label lines into pieces. Ingredients, storage advice and net weight are left out: they mention nutrients
/// and grams without stating nutrition facts.
struct LabelScanner {
    let layout: LabelLayout
    let passages: LabelPassages

    private static let readable: Set<LabelTopic> = [.none, .nutrition, .contains, .servingSize]
    private static let prepositions: Set<String> = ["w", "na", "per", "в", "у", "на", "in", "за", "za"]

    func pieces(of line: Int) -> [LabelPiece] {
        let content = layout.lines[line], tokens = content.tokens
        let numbers = LabelNumberReader(line: content)
        var pieces: [LabelPiece] = []
        var index = 0
        func add(_ item: LabelPiece.Item, _ end: Int) {
            let previous = index > 0 ? tokens[index - 1] : nil
            let preposition: LabelPiece.Preposition? = previous?.isWord(Self.prepositions) == true ? .word
                : previous?.isSymbol(["/"]) == true ? .slash : nil
            pieces.append(LabelPiece(
                item: item, line: line, tokens: index..<end, x: content.midX(index..<end), preposition: preposition
            ))
            index = end
        }
        while index < tokens.count {
            guard Self.readable.contains(passages.topic(line, index)) else {
                index += 1
                continue
            }
            if let end = Self.percentHeading(tokens, at: index) {
                add(.percentHeading, end)
            } else if let name = LabelLexicon.name(tokens, at: index), !isUnitOfEnergy(name, after: pieces) {
                add(.name(name), index + name.length)
            } else if let (number, end) = numbers.number(at: index) {
                add(.number(number), end)
            } else if tokens[index].kind == .symbol {
                add(.symbol(tokens[index].text), index + 1)
            } else if let unit = LabelLexicon.unit(tokens[index].text) {
                add(.unit(unit), index + 1)
            } else if let (number, end) = numbers.numberInWords(at: index) {
                add(.number(number), end)
            } else if let measure = LabelLexicon.measure(tokens, at: index), !measure.isWeightOrVolume {
                add(.measure(measure.unit), index + measure.length)
            } else {
                add(.word, index + 1)
            }
        }
        return pieces
    }

    /// In "Energia (kJ/kcal)" the units are not a second name.
    private func isUnitOfEnergy(_ name: LabelLexicon.Name, after pieces: [LabelPiece]) -> Bool {
        guard name.impliedUnit != nil, name.length == 1 else { return false }
        for piece in pieces.reversed() {
            switch piece.item {
            case .name(let previous): return previous.nutrient == .energy
            case .unit(let unit): return unit.isEnergy
            case .symbol, .word: continue
            case .number, .measure, .percentHeading: return false
            }
        }
        return false
    }

    /// "% RWS", "RI*", "% від добової норми". The sign after a number belongs to the number.
    private static func percentHeading(_ tokens: [TextToken], at index: Int) -> Int? {
        let isSign = tokens[index].isSymbol(["%"])
        var end = isSign ? index + 1 : index
        let limit = min(tokens.count, end + 8)
        while end < limit, tokens[end].kind == .word || tokens[end].isSymbol(["*", "."]), isReference(tokens, at: end) || isSign {
            if tokens[end].kind == .word, LabelLexicon.name(tokens, at: end) != nil { break }
            end += 1
        }
        return end > index ? end : nil
    }

    private static func isReference(_ tokens: [TextToken], at index: Int) -> Bool {
        let word = tokens[index].folded, next = index + 1 < tokens.count ? tokens[index + 1].folded : ""
        if ["rws", "ri", "nrv", "dv", "gda", "rda", "дн", "рсп", "рнп", "*"].contains(word) { return true }
        if word.hasPrefix("referencyjn") { return true }
        return (word == "daily" && next == "value") || (word == "reference" && next == "intake")
            || (word.hasPrefix("добов") && ["норм", "потреб", "значен"].contains(where: next.hasPrefix))
    }

    /// The printed text of some pieces, with the signs between them.
    func text(_ pieces: [LabelPiece]) -> String {
        var parts: [(line: Int, tokens: Range<Int>)] = []
        for piece in pieces {
            if let last = parts.last, last.line == piece.line, last.tokens.upperBound <= piece.tokens.lowerBound {
                parts[parts.count - 1].tokens = last.tokens.lowerBound..<piece.tokens.upperBound
            } else {
                parts.append((piece.line, piece.tokens))
            }
        }
        return parts.map { part in
            let line = layout.lines[part.line], text = line.text.sourceText(part.tokens), end = part.tokens.upperBound
            let isOpen = text.contains("(") && !text.contains(")") && end < line.tokens.count && line.tokens[end].isSymbol([")"])
            return isOpen ? text + ")" : text
        }.joined(separator: " ")
    }

    func text(of passage: LabelPassage) -> String {
        passage.parts.map { layout.lines[$0.line].text.sourceText($0.tokens) }.joined(separator: " ")
    }
}
