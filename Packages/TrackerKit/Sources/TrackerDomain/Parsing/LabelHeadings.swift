/// What a column of nutrition facts refers to: "100 g", "w porcji (30 g)", "2 kapsułki".
struct LabelHeading: Sendable, Hashable {
    var basis: Measure
    /// "(30 g)" behind a serving, a piece or a scoop.
    var size: Measure?
    var state = PreparationState.unknown
    let x: Double
    let line: Int

    var reference: Measure { size ?? basis }

    func isSameColumn(as other: LabelHeading) -> Bool { reference == other.reference && state == other.state }
}

/// Finds headings in one row of a label.
struct LabelHeadingReader {
    struct Match {
        var heading: LabelHeading
        var pieces: Range<Int>
        /// The words leave no doubt: "100 g", "w porcji". "Porcja: 30 g" may also be a statement of its own.
        var isExplicit: Bool
        var isCounted: Bool { !heading.basis.unit.isWeightOrVolume }
    }

    let scanner: LabelScanner
    let isRunning: Bool
    /// In "на 100 г | 5,2 г | 8,1 г" below a row of names, the other weights are values.
    let areNamesAbove: Bool

    init(_ scanner: LabelScanner, _ table: LabelTable) {
        self.scanner = scanner
        isRunning = table.isRunning
        areNamesAbove = !table.isRunning && table.awaitsRowOfValues
    }

    /// Every heading in a table row or a paragraph. Statements that only look like a heading are marked as not accepted.
    func matches(in pieces: [LabelPiece]) -> [(match: Match, isAccepted: Bool)] {
        var found: [Match] = []
        var index = 0
        while index < pieces.count {
            if let match = match(in: pieces, at: index) {
                if let last = found.indices.last, isAddition(match, to: found[last], pieces) {
                    found[last].heading.state = .asPrepared
                } else {
                    found.append(match)
                }
                index = match.pieces.upperBound
            } else {
                index += 1
            }
        }
        return found.map { match in
            guard !areNamesAbove else { return (match, match.isExplicit) }
            let start = match.pieces.lowerBound
            // What stands next to a statement tells more than the rest of a paragraph.
            let row = pieces.indices.filter { !isRunning || pieces[$0].line == pieces[start].line }
            let isHeadingRow = row.contains { index in
                announcesFacts(pieces[index]) || found.contains { $0.isExplicit && $0.pieces.lowerBound == index }
            }
            let isBeforeNames = row.first { pieces[$0].name != nil }.map { start < $0 } ?? true
            return (match, match.isExplicit || (isHeadingRow && isBeforeNames) || introducesFacts(match, pieces))
        }
    }

    /// "Porcja (30 g): energia 474 kJ"
    private func introducesFacts(_ match: Match, _ pieces: [LabelPiece]) -> Bool {
        let next = pieces[match.pieces.upperBound...].drop { $0.isSymbol([")"]) }.prefix(2)
        return next.count == 2 && next.first?.isSymbol([":", "-"]) == true && next.last?.name != nil
    }

    /// The milk in "40 g z 125 ml mleka". The column describes what is eaten, not what is in the pack.
    private func isAddition(_ match: Match, to previous: Match, _ pieces: [LabelPiece]) -> Bool {
        let piece = pieces[match.pieces.lowerBound], index = piece.tokens.lowerBound
        guard !match.isCounted, !previous.isCounted, index > 0, piece.line == previous.heading.line else { return false }
        let before = scanner.layout.lines[piece.line].tokens[index - 1]
        return before.isSymbol(["+"]) || before.isWord(["z", "ze", "з", "зі", "із", "with", "plus"])
    }

    private func announcesFacts(_ piece: LabelPiece) -> Bool {
        if case .percentHeading = piece.item { return true }
        guard case .word = piece.item else { return false }
        let word = scanner.layout.lines[piece.line].tokens[piece.tokens.lowerBound].folded
        return ["odzywcz", "zywieniow", "nutrition", "харчов", "поживн", "пищев", "supplement", "aktywn", "активн", "zawiera",
                "dostarcz", "містит", "contain", "provid", "содерж"].contains(where: word.hasPrefix)
    }

    private func match(in pieces: [LabelPiece], at index: Int) -> Match? {
        let piece = pieces[index]
        guard let first = measure(piece) else { return nil }
        var heading = LabelHeading(basis: first, x: piece.x, line: piece.line)
        var end = index + 1
        if let (second, next) = partner(of: first, in: pieces, after: index) {
            // "Porcja (30 g)" and "30 g (1 porcja)" say the same.
            (heading.basis, heading.size) = first.unit.isWeightOrVolume ? (second, first) : (first, second)
            end = next
        }
        heading.state = state(around: pieces[index..<end])

        let before = pieces[..<index]
        let isAfterName = before.contains { $0.name != nil }
        let isExplicit: Bool
        if first.unit.isWeightOrVolume {
            // "Węglowodany 100 g" is a value, "energia 100 g produktu" is not: energy has no grams.
            let isHundred = first.amount == 100 && (piece.preposition == .slash || !isAfterName || followsEnergy(before))
            isExplicit = piece.preposition == .word || isHundred
        } else {
            // "17 porcji w opakowaniu" counts what the pack holds.
            let countsPack = first.unit == .package && before.contains { piece in
                piece.number != nil && measure(piece)?.unit.isWeightOrVolume == false
            }
            isExplicit = piece.preposition != nil && !countsPack
        }
        return Match(heading: heading, pieces: index..<end, isExplicit: isExplicit)
    }

    private func measure(_ piece: LabelPiece) -> Measure? {
        switch piece.item {
        case .number(let number): number.isPercent ? nil : number.measure
        case .measure(let unit): isManyOfUnknown(piece) ? nil : Measure(1, unit)
        default: nil
        }
    }

    /// "Капсули містять", or a number in front that was not understood. One would be a guess, and every amount depends on it.
    private func isManyOfUnknown(_ piece: LabelPiece) -> Bool {
        let tokens = scanner.layout.lines[piece.line].tokens, index = piece.tokens.lowerBound
        if Self.manyPills.contains(tokens[index].folded) { return true }
        guard index > 0 else { return false }
        return tokens[index - 1].kind == .number || LabelNumberReader.endings.contains(tokens[index - 1].text) && index > 1 && tokens[index - 2].kind != .word
    }

    private static let manyPills: Set<String> = [
        "капсули", "капсул", "капсулах", "таблетки", "таблеток", "таблетках", "kapsulki", "kapsulek", "kapsulkach", "tabletki", "tabletek",
        "tabletkach", "capsules", "tablets", "softgels", "gummies",
    ]

    /// The other half of "porcja (30 g)", "1 miarka = 30 g", "porcja (2 kapsułki)" or "per 30 g serving".
    private func partner(of first: Measure, in pieces: [LabelPiece], after index: Int) -> (Measure, Int)? {
        let isNext = index + 1 < pieces.count && pieces[index + 1].line == pieces[index].line
        if first.unit.isWeightOrVolume, first.amount != 100, isNext, case .measure(let unit) = pieces[index + 1].item,
           partner(of: Measure(1, unit), in: pieces, after: index + 1) == nil { return (Measure(1, unit), index + 2) }
        var next = index + 1, words = 0
        var isLinked = false
        while next < pieces.count {
            if pieces[next].isSymbol(["(", "=", ":", "~", "≈", "-"]) {
                isLinked = true
            } else if case .word = pieces[next].item, words < 2, !first.unit.isWeightOrVolume {
                words += 1
            } else {
                break
            }
            next += 1
        }
        guard next < pieces.count, pieces[next].preposition == nil, let second = measure(pieces[next]),
              isLinked || (pieces[next].line == pieces[index].line && !first.unit.isWeightOrVolume && !areNamesAbove)
        else { return nil }
        let isSize = first.unit.isWeightOrVolume != second.unit.isWeightOrVolume
        let isServingOfPieces = first.unit == .serving && second.unit == .piece
        return isSize || isServingOfPieces ? (second, next + 1) : nil
    }

    private func followsEnergy(_ pieces: ArraySlice<LabelPiece>) -> Bool {
        for piece in pieces.reversed() {
            if let name = piece.name { return name.nutrient == .energy }
            if piece.number != nil { return false }
        }
        return false
    }

    // MARK: State

    /// "100 g produktu po przygotowaniu": the words between this heading and the next number.
    private func state(around pieces: ArraySlice<LabelPiece>) -> PreparationState {
        guard let first = pieces.first, let last = pieces.last else { return .unknown }
        let tokens = scanner.layout.lines[last.line].tokens
        let rest = tokens[last.tokens.upperBound...].prefix { $0.kind != .number }
        if let state = Self.state(tokens, rest.indices) { return state }
        let isAlone = !tokens[..<first.tokens.lowerBound].contains { $0.kind == .number } && rest.endIndex == tokens.endIndex
        return first.line == last.line && isAlone ? Self.state(tokens, 0..<first.tokens.lowerBound) ?? .unknown : .unknown
    }

    static func state(_ tokens: [TextToken], _ range: Range<Int>) -> PreparationState? {
        for index in range where tokens[index].kind == .word {
            let word = tokens[index].folded, next = index + 1 < tokens.count ? tokens[index + 1].folded : ""
            if ["przygotowan", "przyrzadzon", "приготован", "приготовлен"].contains(where: word.hasPrefix) || word == "prepared" {
                return .asPrepared
            }
            if word == "sold" || word.hasPrefix("sprzedawan") { return .asSold }
            if ["odsaczeni", "odcieku", "odcieknieci"].contains(where: word.hasPrefix) { return .drained }
            if word == "ugotowaniu" || (word == "після" && next == "варіння") { return .cooked }
            if let state = FoodWords.state(tokens, at: index) { return state }
        }
        return nil
    }
}

extension MeasureUnit {
    var isWeightOrVolume: Bool { self == .gram || self == .milliliter }
}
