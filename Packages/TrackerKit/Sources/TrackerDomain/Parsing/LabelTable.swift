/// Nutrition facts of one table or paragraph as they are collected row by row: headings, names and values, not yet
/// put into columns.
struct LabelTable {
    struct Title {
        var name: LabelLexicon.Name
        /// Everything printed as the name, including "w tym" and "(as glycinate)".
        var pieces: [LabelPiece]
        /// The letters only resemble a known nutrient: "Tłuszoz".
        var isMisspelled = false
        /// "(as sodium selenite)", "(from 1000 mg magnesium citrate)": what it was made from. Also part of `pieces`.
        var source: [LabelPiece] = []
    }

    /// One amount, possibly written in two units: "1580 kJ" and "375 kcal", "25 µg" and "1000 IU".
    struct Cell {
        var numbers: [PrintedNumber]
        var pieces: [LabelPiece]

        var x: Double { pieces.map(\.x).reduce(0, +) / Double(max(pieces.count, 1)) }
        var units: [NutrientUnit] { numbers.flatMap(\.units) }

        func accepts(_ number: PrintedNumber) -> Bool {
            guard let unit = number.units.first, let own = units.first, units.count == 1 else { return false }
            if unit.isEnergy || own.isEnergy { return unit.isEnergy && own.isEnergy && unit != own }
            return (unit == .iu) != (own == .iu)
        }
    }

    /// A nutrient name, or several printed in one cell, with the values next to it.
    struct Segment {
        var titles: [Title]
        /// Units printed in the name cell: "Білки, г".
        var hints: [NutrientUnit] = []
        var cells: [Cell] = []
        /// Row the name was printed in.
        var row = 0

        /// "Kwasy tłuszczowe" alone, still waiting for "nasycone".
        var isPartial: Bool { titles.allSatisfy { $0.name.meaning == .partial } }
        var isFattyAcid: Bool { titles.count == 1 && titles[0].name.nutrient.map(LabelTable.fattyAcids.contains) == true }

        /// "Енергетична цінність 1137", still without kJ or kcal.
        var isWaitingForEnergyUnit: Bool {
            titles.last?.name.nutrient == .energy && cells.last.map { $0.numbers.last?.units.isEmpty == true } == true
        }

        /// Middle of the printed names.
        var x: Double {
            let positions = titles.flatMap(\.pieces).map(\.x)
            return positions.reduce(0, +) / Double(max(positions.count, 1))
        }

        init(_ title: Title) { titles = [title] }

        /// Another name before any value: the same one in a second language, a more exact one, or the next nutrient of a
        /// cell that holds several.
        mutating func add(_ name: LabelLexicon.Name, _ pieces: [LabelPiece]) {
            let last = titles.count - 1
            if name.meaning == .partial || titles[last].name.meaning == name.meaning {
                titles[last].pieces += pieces
            } else if titles[last].name.meaning == .partial {
                titles[last].name = name
                titles[last].pieces += pieces
            } else {
                titles.append(Title(name: name, pieces: pieces))
            }
        }

        mutating func extendTitle(with piece: LabelPiece) { titles[titles.count - 1].pieces.append(piece) }

        mutating func addSource(_ pieces: ArraySlice<LabelPiece>) {
            titles[titles.count - 1].pieces += pieces
            titles[titles.count - 1].source += pieces
        }

        mutating func add(_ unit: NutrientUnit) {
            if hints.isEmpty, let cell = cells.indices.last, let number = cells[cell].numbers.indices.last,
               cells[cell].numbers[number].units.isEmpty {
                cells[cell].numbers[number].units = [unit]
            } else if cells.isEmpty || !hints.isEmpty {
                hints.append(unit)
            }
        }

        mutating func add(_ number: PrintedNumber, _ piece: LabelPiece) {
            if let last = cells.indices.last {
                // "544 / 130" without units, or with the second one on the next line
                let isSecondHalf = piece.preposition == .slash && number.units.isEmpty && cells[last].numbers.count == 1
                    && titles.last?.name.nutrient == .energy
                if cells[last].accepts(number) || isSecondHalf {
                    cells[last].numbers.append(number)
                    cells[last].pieces.append(piece)
                    return
                }
            }
            cells.append(Cell(numbers: [number], pieces: [piece]))
        }
    }

    static let fattyAcids: Set<NutrientID> = [
        .saturatedFat, .custom("trans_fat"), .custom("monounsaturated_fat"), .custom("polyunsaturated_fat"),
        .custom("unsaturated_fat"),
    ]

    var isRunning = false
    /// The names stand in one row above their values.
    var hasNamesAbove = false
    var headings: [LabelHeading] = []
    /// "% RWS"
    var percentHeadings: [LabelPiece] = []
    var hasSignedPercentages = false
    var segments: [Segment] = []
    /// Row that last added something.
    var lastRow = 0
    /// Row of the first heading.
    private(set) var firstRow: Int?

    var hasFacts: Bool { segments.contains { !$0.cells.isEmpty } }

    /// The next row holds values for the names above it.
    var awaitsRowOfValues: Bool {
        let names = segments.filter { $0.row == segments.last?.row }
        return hasNamesAbove || (names.count > 1 && names.allSatisfy(\.cells.isEmpty))
    }

    var lines: Set<Int> {
        let named = segments.flatMap(\.titles).flatMap(\.pieces), stated = segments.flatMap(\.cells).flatMap(\.pieces)
        return Set((named + stated + percentHeadings).map(\.line) + headings.map(\.line))
    }

    mutating func append(_ next: Segment, row: Int) {
        var segment = next
        segment.row = row
        let isNextRow = row - lastRow <= 1
        lastRow = row
        if isNextRow, let last = segments.indices.last {
            // "W tym kwasy tłuszczowe" and "nasycone" on two lines, with the value next to either of them.
            if segments[last].isPartial, segments[last].cells.isEmpty {
                segment.titles[0].pieces = segments.removeLast().titles[0].pieces + segment.titles[0].pieces
            } else if segments[last].isPartial, segment.isFattyAcid, segment.cells.isEmpty {
                segments[last].titles[0].name = segment.titles[0].name
                segments[last].titles[0].pieces += segment.titles[0].pieces
                return
            } else if segment.isPartial, segments[last].isFattyAcid, segments[last].cells.isEmpty {
                segments[last].cells = segment.cells
                return
            }
        }
        segments.append(segment)
    }

    mutating func append(_ heading: LabelHeading, row: Int) {
        // The lower of two header rows is nearer to the values.
        headings.removeAll { $0.isSameColumn(as: heading) }
        headings.append(heading)
        firstRow = firstRow ?? row
        lastRow = row
    }

    func nearestHeading(to x: Double) -> Int? {
        headings.indices.min { abs(headings[$0].x - x) < abs(headings[$1].x - x) }
    }
}
