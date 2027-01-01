/// One printed value in one column, before anything is checked.
struct PrintedFact: Sendable {
    var fact: LabelFact
    var problem: UnreadableField.Reason?
    var suggestion: Rational?
    /// The number as it was read: "5,29".
    let written: String
    /// A unit stood next to the number, in the name cell or in the name itself.
    let hasUnit: Bool

    func states(_ nutrient: NutrientID, _ unit: NutrientUnit) -> Bool { fact.nutrient == nutrient && fact.unit == unit }

    /// Digits after the separator.
    var decimals: Int { written.split(whereSeparator: { ".,".contains($0) }).dropFirst().first?.count ?? 0 }
}

/// One column of nutrition facts in one picture.
struct PrintedPanel: Sendable {
    var basis: Measure?
    var state: PreparationState
    var convention: CarbohydrateConvention
    var facts: [PrintedFact] = []
    let imageID: String
}

/// Puts the values of a table under their headings. A value whose column is not certain is reported, never placed.
struct LabelColumnReader {
    let table: LabelTable
    let scanner: LabelScanner
    private(set) var panels: [PrintedPanel] = []
    private(set) var unreadable: [UnreadableField] = []
    private(set) var withoutValue: [NutrientMention] = []

    private var layout: LabelLayout { scanner.layout }

    init(_ table: LabelTable, _ scanner: LabelScanner) {
        var table = table
        if !table.isRunning { table.headings.sort { $0.x < $1.x } }
        self.table = table
        self.scanner = scanner
        read()
    }

    private mutating func read() {
        let convention = convention()
        func panel(_ basis: Measure?, _ state: PreparationState) -> PrintedPanel {
            PrintedPanel(basis: basis, state: state, convention: convention, imageID: layout.imageID)
        }
        var columns = table.headings.map { panel($0.reference, $0.state) }
        for segment in table.segments {
            for (title, cells) in resolved(segment) {
                guard let nutrient = title.name.nutrient else { continue }
                guard let cells else {
                    report(nutrient, .unclearColumn, title.pieces)
                    continue
                }
                let assigned = assignment(of: cells)
                let filled = Set(assigned.compactMap { $0 })
                for (cell, column) in zip(cells, assigned) {
                    guard let column else { continue }
                    while columns.count <= column { columns.append(panel(nil, .unknown)) }
                    columns[column].facts += facts(title, nutrient, cell, hints: segment.hints)
                }
                // A value left over beside a full set of columns belongs to a column without a heading.
                let open = table.headings.indices.filter { !filled.contains($0) }
                if assigned.contains(nil) {
                    if !open.isEmpty { report(nutrient, .unclearColumn, title.pieces + cells.flatMap(\.pieces)) }
                } else if NutrientID.labelCore.contains(nutrient) {
                    if table.headings.isEmpty, cells.isEmpty { report(nutrient, .missingValue, title.pieces) }
                    for column in open { report(nutrient, .missingValue, title.pieces, basis: table.headings[column].reference) }
                }
            }
        }
        panels = columns.filter { !$0.facts.isEmpty }
        withoutValue = mentions()
    }

    /// Rows of the table with the name of a vitamin or a mineral and nothing else.
    private func mentions() -> [NutrientMention] {
        let rows = table.segments.filter { !$0.cells.isEmpty }.map(\.row), named = NutrientID.vitamins + NutrientID.minerals + NutrientID.fattyAcids
        guard !table.isRunning, let first = table.headings.isEmpty ? rows.min() : table.firstRow, let last = rows.max() else { return [] }
        return table.segments.compactMap { segment in
            guard segment.cells.isEmpty, segment.titles.count == 1, (first...last + 1).contains(segment.row), let title = segment.titles.first,
                  let nutrient = title.name.nutrient, named.contains(nutrient), words(in: title.pieces).count - words(in: title.source).count <= 4
            else { return nil }
            return NutrientMention(nutrient: nutrient, evidence: LabelEvidence(imageID: layout.imageID, text: scanner.text(title.pieces)))
        }
    }

    private mutating func report(
        _ nutrient: NutrientID, _ reason: UnreadableField.Reason, _ pieces: [LabelPiece], basis: Measure? = nil
    ) {
        unreadable.append(UnreadableField(
            field: .nutrient(nutrient, basis: basis ?? (table.headings.count == 1 ? table.headings[0].reference : nil)),
            evidence: LabelEvidence(imageID: layout.imageID, text: scanner.text(pieces)), reason: reason
        ))
    }

    // MARK: Columns

    /// Splits "tłuszcz, w tym nasycone 8,1 g 1,2 g" into two nutrients. `nil` means that it is not clear whose the
    /// values are.
    private func resolved(_ segment: LabelTable.Segment) -> [(LabelTable.Title, [LabelTable.Cell]?)] {
        let titles = segment.titles.filter { $0.name.meaning != .partial }
        let cells = withoutPercentages(segment.cells)
        guard let last = titles.last, titles.count > 1, !cells.isEmpty else { return titles.map { ($0, cells) } }
        if cells.count == 1 || (table.headings.count > 1 && cells.count == table.headings.count) {
            // The names before it are a heading: "Tłuszcz, w tym:".
            return [(last, cells)]
        }
        let agrees = cells.count == titles.count && zip(titles, cells).allSatisfy { title, cell in
            cell.units.isEmpty || (title.name.nutrient == .energy) == cell.units.contains(where: \.isEnergy)
        }
        return titles.indices.map { (titles[$0], agrees ? [cells[$0]] : nil) }
    }

    /// A percentage column is sometimes printed without the sign.
    private func withoutPercentages(_ cells: [LabelTable.Cell]) -> [LabelTable.Cell] {
        guard cells.count > 1, !table.hasSignedPercentages, !table.percentHeadings.isEmpty else { return cells }
        return cells.filter { cell in
            let toPercentage = table.percentHeadings.map { abs($0.x - cell.x) }.min() ?? 1
            let toHeading = table.headings.map { abs($0.x - cell.x) }.min() ?? 1
            return !cell.units.isEmpty || toHeading <= toPercentage
        }
    }

    /// Index of the heading for every cell. `nil` where the position does not settle it.
    private func assignment(of cells: [LabelTable.Cell]) -> [Int?] {
        let headings = table.headings
        if headings.isEmpty || cells.count == headings.count { return cells.indices.map { $0 } }
        // Positions mean nothing in running text.
        if table.isRunning { return cells.map { _ in nil } }
        func distance(_ cell: Int, _ heading: Int) -> Double { abs(cells[cell].x - headings[heading].x) }
        /// The nearest one has to be this much nearer than the next.
        let margin = 0.6
        return cells.indices.map { cell in
            let ranked = headings.indices.sorted { distance(cell, $0) < distance(cell, $1) }
            let isNearest = ranked.count == 1 || distance(cell, ranked[0]) < margin * distance(cell, ranked[1])
            let hasRival = cells.indices.contains {
                $0 != cell && margin * distance($0, ranked[0]) <= distance(cell, ranked[0])
            }
            return isNearest && !hasRival ? ranked[0] : nil
        }
    }

    /// EU labels print available carbohydrate, US labels total carbohydrate including fibre.
    private func convention() -> CarbohydrateConvention {
        guard let title = table.segments.flatMap(\.titles).first(where: { $0.name.nutrient == .carbohydrate }) else {
            return .unknown
        }
        let words = words(of: title)
        if words.contains(where: { word in ["total", "ogolem", "загальн", "общ"].contains(where: word.hasPrefix) }) {
            return .total
        }
        let usesKilojoules = table.segments.contains { segment in
            segment.hints.contains(.kJ) || segment.cells.contains { $0.units.contains(.kJ) }
        }
        let isEnglish = words.contains { $0.hasPrefix("carb") }
        return !isEnglish || usesKilojoules ? .available : .unknown
    }

    private func words(of title: LabelTable.Title) -> [String] { words(in: title.pieces) }

    private func words(in pieces: [LabelPiece]) -> [String] {
        pieces.flatMap { layout.lines[$0.line].tokens[$0.tokens] }.filter { $0.kind == .word }.map(\.folded)
    }

    // MARK: Values

    private func facts(
        _ title: LabelTable.Title, _ nutrient: NutrientID, _ cell: LabelTable.Cell, hints: [NutrientUnit]
    ) -> [PrintedFact] {
        var numbers = cell.numbers
        if nutrient == .energy {
            numbers = Self.energies(numbers, hints: hints, implied: title.name.impliedUnit)
        } else if numbers.count == 1, numbers[0].units.isEmpty, let hint = hints.first {
            numbers[0].units = [hint]
        }
        let text = [title.pieces, cell.pieces].map(scanner.text).filter { !$0.isEmpty }.joined(separator: " ")
        let form = LabelLexicon.form(
            of: nutrient, words: words(in: title.pieces.filter { piece in !title.source.contains { $0.line == piece.line && $0.tokens == piece.tokens } }),
            source: words(in: title.source), isSourceWeighed: title.source.contains { $0.number?.units.isEmpty == false }
        )
        let separators = decimalSeparators
        return numbers.compactMap { number in
            let unit = number.units.first
            if let unit, unit.isEnergy != (nutrient == .energy) { return nil }
            var problem = title.isMisspelled ? .misspelledName : number.problem
            // Grams are the only unit macronutrients are printed in. For anything else a missing unit is a question.
            if unit == nil, nutrient.definition.unit != .g { problem = problem ?? .missingUnit }
            if number.isAmbiguous(for: unit, separators: separators) { problem = problem ?? .unclearSeparator }
            let value = number.isThousands(for: unit, separators: separators) ? number.thousands : number.value
            return PrintedFact(
                fact: LabelFact(
                    nutrient, value, unit ?? nutrient.definition.unit, qualifier: number.qualifier, form: form, visibleText: text
                ),
                // "1,000 mg" may be one or a thousand. Neither is a better guess.
                problem: problem, suggestion: number.suggestion ?? (problem == .unclearSeparator ? nil : value),
                written: number.written, hasUnit: unit != nil
            )
        }
    }

    /// Separators this picture uses for ordinary decimals: "5,2" or "5.2".
    private var decimalSeparators: Set<Character> {
        Set(layout.lines.flatMap(\.tokens).compactMap { token in
            guard token.kind == .number, let index = token.text.firstIndex(where: { ".,".contains($0) }) else { return nil }
            return token.text.distance(from: index, to: token.text.endIndex) <= 3 ? token.text[index] : nil
        })
    }

    /// Gives both numbers of "544/130", "544 / 130 kcal" or "kJ/kcal 544/130" their unit. Without any unit the fixed ratio
    /// between kJ and kcal has to prove which is which.
    private static func energies(
        _ written: [PrintedNumber], hints: [NutrientUnit], implied: NutrientUnit?
    ) -> [PrintedNumber] {
        var numbers = written
        if written.count == 1, written[0].isPair {
            numbers = written[0].written.split(separator: "/").map(String.init).map {
                PrintedNumber(value: Rational(canonical: $0), written: $0)
            }
            guard numbers.count == 2 else { return written }
            // In "544/130 kcal" the unit belongs to the second number.
            for (index, unit) in written[0].units.enumerated() {
                numbers[written[0].units.count == 2 ? index : 1].units = [unit]
            }
        }
        guard numbers.contains(where: \.units.isEmpty) else { return numbers }
        if hints.count == numbers.count {
            for index in numbers.indices where numbers[index].units.isEmpty { numbers[index].units = [hints[index]] }
        } else if numbers.count == 1, let unit = implied ?? hints.first {
            numbers[0].units = [unit]
        } else if numbers.count == 2, let first = numbers[0].value, let second = numbers[1].value,
                  let ratio = max(first, second).divided(by: min(first, second)),
                  (ratio - UnitConverter.kilojoulesPerKilocalorie).magnitude < "0.2" {
            for (index, isLarger) in [(0, first > second), (1, second > first)] where numbers[index].units.isEmpty {
                numbers[index].units = [isLarger ? .kJ : .kcal]
            }
        }
        return numbers
    }
}
