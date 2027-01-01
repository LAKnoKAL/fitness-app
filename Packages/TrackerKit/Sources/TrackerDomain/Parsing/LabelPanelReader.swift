/// Reads nutrition tables and running text such as "w 100 g: energia 544 kJ/130 kcal, tłuszcz 8,1 g".
struct LabelPanelReader {
    private let layout: LabelLayout
    private let scanner: LabelScanner
    private var table = LabelTable()
    private var row = 0

    private(set) var panels: [PrintedPanel] = []
    private(set) var unreadable: [UnreadableField] = []
    private(set) var withoutValue: [NutrientMention] = []
    /// Headings of tables that had facts. They also state serving sizes.
    private(set) var headings: [LabelHeading] = []
    /// Lines that turned out to be nutrition facts, so "100 g" there is not the net weight.
    private(set) var usedLines: Set<Int> = []

    init(_ scanner: LabelScanner) {
        layout = scanner.layout
        self.scanner = scanner
        read()
    }

    private mutating func read() {
        let pieces = layout.lines.indices.map(scanner.pieces)
        let running = layout.blocks.filter { block in block.contains { Self.isRunning(pieces[$0]) } }
        let streamed = Set(running.joined())
        for lines in layout.rows {
            let cells = lines.filter { !streamed.contains($0) }.flatMap { pieces[$0] }
            if !cells.isEmpty { add(cells) }
            for block in running where lines.contains(block[0]) {
                table.isRunning = true
                add(block.flatMap { pieces[$0] })
                finishTable()
            }
        }
        finishTable()
    }

    /// Running text has to be read line by line, not by columns. It states two nutrients in one line, or goes on with the next
    /// one after a value: "8,1 г; вуглеводи –".
    private static func isRunning(_ pieces: [LabelPiece]) -> Bool {
        var stated = 0
        var isOpen = false, hasValue = false, isSeparated = false
        for piece in pieces {
            if piece.name != nil {
                if isSeparated { return true }
                isOpen = true
            } else if let number = piece.number, !number.isPercent {
                if isOpen { stated += 1 }
                isOpen = false
                hasValue = true
            } else if hasValue, piece.isSymbol([",", ";", "."]) {
                isSeparated = true
            }
        }
        return stated > 1
    }

    private mutating func finishTable() {
        defer { table = LabelTable() }
        guard table.hasFacts else { return }
        let columns = LabelColumnReader(table, scanner)
        panels += columns.panels
        unreadable += columns.unreadable
        withoutValue += columns.withoutValue
        headings += table.headings
        usedLines.formUnion(table.lines)
    }

    // MARK: Rows

    private mutating func add(_ pieces: [LabelPiece]) {
        row += 1
        let headings = LabelHeadingReader(scanner, table).matches(in: pieces)
        if headings.isEmpty, continuesHeading(pieces) { return }

        var current: LabelTable.Segment?
        var words: [LabelPiece] = [], orphans: [LabelPiece] = []
        // "Білки | Жири | Вуглеводи" above their values are three names, not one long name.
        let areNamesAlone = !table.isRunning && !pieces.contains { $0.number != nil }
        var index = 0
        while index < pieces.count {
            let piece = pieces[index]
            if let nutrient = current?.titles.last?.name.nutrient, current?.cells.isEmpty == true,
               let end = endOfSource(pieces, from: index, of: nutrient) {
                current?.addSource(pieces[index..<end])
                words = []
                index = end
                continue
            }
            if let position = headings.firstIndex(where: { $0.match.pieces.lowerBound == index }) {
                let (match, isAccepted) = headings[position]
                if isAccepted {
                    if current?.cells.isEmpty == false { close(&current) }
                    if table.headings.isEmpty, table.hasFacts, followsValue(pieces, match.pieces.lowerBound) {
                        table.append(match.heading, row: row)
                    } else {
                        take(match.heading, group: group(headings.map(\.match), from: position, in: pieces))
                    }
                    words = []
                }
                // "Porcja: 30 g" is a statement of its own. A plain "8,1 g" is a value.
                if isAccepted || match.isCounted {
                    index = match.pieces.upperBound
                    continue
                }
            }
            index += 1
            switch piece.item {
            case .name(let name):
                // "W tym" may stand at the end of the line before. Other words there belong to something else.
                words.removeAll { $0.line != piece.line && !Self.fillers.contains(folded($0)) }
                if let unit = name.impliedUnit, name.length == 1, current?.isWaitingForEnergyUnit == true {
                    current?.add(unit)  // "1137" at the end of a line and "кДж" at the start of the next
                } else if let title = current?.titles.last, current?.cells.isEmpty == true,
                          !(areNamesAlone && title.name.meaning != name.meaning && title.pieces.last?.line != piece.line) {
                    current?.add(name, words + [piece])
                } else {
                    close(&current)
                    attach(orphans)
                    orphans = []
                    current = LabelTable.Segment(.init(name: name, pieces: words + [piece]))
                }
                words = []
            case .unit(let unit):
                current?.add(unit)
            case .number(let number) where number.isPercent:
                table.hasSignedPercentages = true
            case .number(let number) where !number.isReferenceIntake:
                if index < pieces.count, let name = pieces[index].name, standsBeforeItsName(pieces, index - 1) {
                    close(&current)
                    var stated = LabelTable.Segment(.init(name: name, pieces: [pieces[index]]))
                    stated.add(number, piece)
                    table.append(stated, row: row)
                    index += 1
                } else if current?.cells.last?.accepts(number) != true, current?.cells.isEmpty != true,
                          let title = customTitle(words, number) {
                    close(&current)
                    attach(orphans)
                    orphans = []
                    current = LabelTable.Segment(title)
                    current?.add(number, piece)
                } else if let title = current?.titles.last?.name.nutrient, let unit = number.units.first, unit.isEnergy != (title == .energy) {
                    // "..., вуглеводи 4,7 г, 53 ккал/222 кДж": energy without its name. "748 ккал" and "200 г" below is the pack.
                    let isNext = index > 1 && pieces[index - 2].isSymbol([",", ";", "."]) || orphans.last?.number?.units.first?.isEnergy == true
                    if table.isRunning, unit.isEnergy, isNext { orphans.append(piece) }
                } else if current == nil {
                    orphans.append(piece)
                } else {
                    current?.add(number, piece)
                }
                words = []
            case .number: break
            case .percentHeading:
                if current == nil { table.percentHeadings.append(piece) }
            case .word, .measure:
                if current?.cells.isEmpty == true { current?.extendTitle(with: piece) } else { words.append(piece) }
            case .symbol(let symbol):
                if table.isRunning, [",", ";", "."].contains(symbol) { words = [] }
            }
        }
        close(&current)
        attach(orphans)
    }

    private mutating func close(_ segment: inout LabelTable.Segment?) {
        if let segment { table.append(segment, row: row) }
        segment = nil
    }

    /// "Includes 10g Added Sugars", "665 mcg DFE (400 mcg folic acid)"
    private func standsBeforeItsName(_ pieces: [LabelPiece], _ index: Int) -> Bool {
        guard index > 0 else { return false }
        return pieces[index - 1].isSymbol(["("]) || ["includes", "including", "incl"].contains(folded(pieces[index - 1]))
    }

    private static let madeOfCompounds = Set(NutrientID.vitamins + NutrientID.minerals + NutrientID.fattyAcids)

    /// "(as sodium selenite)", "(from 1000 mg magnesium citrate)", "у формі калію йодиду": what a vitamin or a mineral was made
    /// from. The value behind it belongs to the name in front.
    ///
    /// `nil` when the words state amounts of their own, as in "Риб'ячий жир (ЕПК 180 мг, ДГК 120 мг)".
    private func endOfSource(_ pieces: [LabelPiece], from start: Int, of nutrient: NutrientID) -> Int? {
        guard Self.madeOfCompounds.contains(nutrient) else { return nil }
        let isBracket = pieces[start].isSymbol(["("])
        guard let opening = isBracket ? 1 : introduction(pieces, at: start) else { return nil }
        func namesSource(_ index: Int) -> Bool {
            guard index < pieces.count else { return false }
            if let name = pieces[index].name { return name.nutrient != nil }
            return LabelLexicon.isCompoundWord(folded(pieces[index]))
        }
        var end = start + opening, isWeighed = false
        while end < pieces.count, !pieces[end].isSymbol(isBracket ? [")"] : [",", ";", "."]) {
            if let number = pieces[end].number, !number.units.isEmpty {
                // "1000 mg magnesium citrate" weighs the source. "EPA 180 mg" states a value.
                guard namesSource(end + 1) else {
                    if isBracket { return nil }
                    break
                }
                isWeighed = true
            }
            end += 1
        }
        let inside = (start + opening)..<end
        guard inside.contains(where: namesSource) else { return nil }
        // "Folate (as folic acid) 400 mcg" counts the acid.
        let named = Set(pieces[inside].compactMap { $0.name?.nutrient })
        if nutrient == .folate && named.contains(.folicAcid) || nutrient == .folicAcid && named.contains(.folate) { return nil }
        if isBracket, end < pieces.count { end += 1 }
        // "Zinc (10 mg zinc gluconate)" says nothing but the weight of the compound.
        let next = pieces[end...].first { $0.name != nil || $0.number?.units.isEmpty == false }
        return isWeighed && next?.number == nil ? nil : end
    }

    /// "As", "from", "у вигляді". "Z cytrynianu" needs the compound right behind it, because "z" stands everywhere.
    private func introduction(_ pieces: [LabelPiece], at index: Int) -> Int? {
        let word = folded(pieces[index]), next = index + 1 < pieces.count ? folded(pieces[index + 1]) : ""
        if ["as", "from", "jako", "як"].contains(word) { return 1 }
        if ["у", "в", "w"].contains(word), ["вигляд", "форм", "postac", "form"].contains(where: next.hasPrefix) { return 2 }
        return ["z", "ze", "з", "із", "зі"].contains(word) && LabelLexicon.isCompoundWord(next) ? 1 : nil
    }

    private func folded(_ piece: LabelPiece) -> String { layout.lines[piece.line].tokens[piece.tokens.lowerBound].folded }

    /// Words before a value that are not a known name: something the app has no identifier for, such as "Kofeina 80 mg", or a
    /// name that lost a letter.
    private func customTitle(_ words: [LabelPiece], _ number: PrintedNumber) -> LabelTable.Title? {
        guard let unit = number.units.first, table.hasFacts || !table.headings.isEmpty,
              table.isRunning || row - table.lastRow <= 1 else { return nil }
        let named = Array(words.drop { Self.fillers.contains(folded($0)) })
        guard let first = named.first, named.count <= 6 else { return nil }
        if let similar = LabelLexicon.similarName(named.map(folded)), unit.isEnergy == (similar.nutrient == .energy) {
            // One wrong letter in a long word is certain enough. Two are a question.
            let name = LabelLexicon.Name(meaning: .nutrient(similar.nutrient), length: named.count)
            return LabelTable.Title(name: name, pieces: named, isMisspelled: similar.distance > 1)
        }
        // The second line of a name starts in lowercase: "Błonnik" and "pokarmowy 2 g".
        let isNew = table.isRunning || layout.lines[first.line].tokens[first.tokens.lowerBound].isCapitalized
        let text = scanner.text(named)
        guard isNew, !unit.isEnergy, text.filter(\.isLetter).count >= 3 else { return nil }
        return LabelTable.Title(name: .init(meaning: .nutrient(.custom(text)), length: named.count), pieces: named)
    }

    /// Words between two values that do not name anything new.
    private static let fillers: Set<String> = [
        "w", "z", "tym", "czego", "of", "which", "у", "в", "з", "із", "них", "тому", "числі", "т", "ч", "и", "oraz", "and", "та", "і",
        "ne", "re", "rae", "te", "dfe", "α-te", "co", "odpowiada", "tj", "що", "відповідає",
    ]

    // MARK: Headings

    /// "130 kcal w 100 g", "130 kcal/100 g": the basis is printed after its value.
    private func followsValue(_ pieces: [LabelPiece], _ heading: Int) -> Bool {
        let before = pieces[..<heading].dropLast(pieces[heading].preposition == nil ? 0 : 1)
        return before.last { !$0.isSymbol(["("]) }?.number?.units.isEmpty == false
    }

    /// The headings that follow without a fact in between belong to the same new table.
    private func group(_ matches: [LabelHeadingReader.Match], from position: Int, in pieces: [LabelPiece]) -> [LabelHeading] {
        var group = [matches[position].heading]
        for (previous, next) in zip(matches[position...], matches[(position + 1)...]) {
            if pieces[previous.pieces.upperBound..<next.pieces.lowerBound].contains(where: { $0.name != nil }) { break }
            group.append(next.heading)
        }
        return group
    }

    private mutating func take(_ heading: LabelHeading, group: [LabelHeading]) {
        if table.hasFacts {
            // The same heading in another language does not start a new table.
            if group.allSatisfy({ new in table.headings.contains { $0.isSameColumn(as: new) } }) { return }
            let isRunning = table.isRunning
            // Names above the values serve every row below them.
            var names = table.hasNamesAbove ? table.segments : []
            for index in names.indices { names[index].cells = [] }
            finishTable()
            table.isRunning = isRunning
            table.segments = names
        } else if row - table.lastRow > 2 {
            table.headings = []
        }
        table.append(heading, row: row)
    }

    /// "Po przygotowaniu" on a line of its own below the heading.
    private mutating func continuesHeading(_ pieces: [LabelPiece]) -> Bool {
        guard table.segments.isEmpty, !table.headings.isEmpty, row - table.lastRow == 1,
              pieces.allSatisfy({ $0.name == nil && $0.number == nil }) else { return false }
        for line in Set(pieces.map(\.line)) {
            let content = layout.lines[line]
            guard let state = LabelHeadingReader.state(content.tokens, content.tokens.indices),
                  let nearest = table.nearestHeading(to: content.box.midX) else { continue }
            table.headings[nearest].state = state
        }
        table.lastRow = row
        return true
    }

    // MARK: Values without a name in their row

    private mutating func attach(_ orphans: [LabelPiece]) {
        guard !orphans.isEmpty, row - table.lastRow <= 1 else { return }
        guard let last = table.segments.indices.last else {
            addSizes(orphans)
            if !table.headings.isEmpty { addEnergy(orphans.compactMap { piece in piece.number.map { ($0, piece) } }) }
            return
        }
        if attachBelowNames(orphans) { return }
        var rest: [(PrintedNumber, LabelPiece)] = []
        for piece in orphans {
            guard let number = piece.number else { continue }
            // "375 kcal" below "1580 kJ"
            let cells = table.segments[last].cells
            let open = cells.indices.filter { cells[$0].accepts(number) }
            if let nearest = open.min(by: { abs(cells[$0].x - piece.x) < abs(cells[$1].x - piece.x) }) {
                table.segments[last].cells[nearest].numbers.append(number)
                table.segments[last].cells[nearest].pieces.append(piece)
            } else {
                rest.append((number, piece))
            }
        }
        table.lastRow = row
        // Values below a single name that has none belong to it. With two such names it would be a guess.
        if table.segments[last].cells.isEmpty, table.segments.dropLast().last?.cells.isEmpty != true {
            for (number, piece) in rest where !number.units.isEmpty || !table.segments[last].hints.isEmpty {
                table.segments[last].add(number, piece)
            }
        } else {
            addEnergy(rest)
        }
    }

    /// Names in one row and their values in the next: "Білки | Жири | Вуглеводи" above "5,2 г | 8,1 г | 8,3 г".
    private mutating func attachBelowNames(_ orphans: [LabelPiece]) -> Bool {
        let names = table.segments.indices.filter { table.segments[$0].row == table.segments.last?.row }
        let values = orphans.compactMap { piece in piece.number.map { ($0, piece) } }
        guard names.count > 1, names.count == values.count, names.allSatisfy({ table.segments[$0].cells.isEmpty })
        else { return false }
        for (index, (number, piece)) in zip(names, values) {
            let distances = names.map { abs(table.segments[$0].x - piece.x) }
            let isEnergy = table.segments[index].titles.last?.name.nutrient == .energy
            guard distances.min() == abs(table.segments[index].x - piece.x),
                  number.units.first.map({ $0.isEnergy == isEnergy }) != false else { return false }
        }
        for (index, (number, piece)) in zip(names, values) { table.segments[index].add(number, piece) }
        table.hasNamesAbove = true
        table.lastRow = row
        return true
    }

    /// "1200 kJ / 285 kcal" is energy even when its name was not recognised.
    private mutating func addEnergy(_ values: [(PrintedNumber, LabelPiece)]) {
        let energies = values.filter { $0.0.units.first?.isEnergy == true }
        let isStated = table.segments.flatMap(\.titles).contains { $0.name.nutrient == .energy }
        guard !energies.isEmpty, !isStated else { return }
        var segment = LabelTable.Segment(.init(name: .init(meaning: .nutrient(.energy), length: 0), pieces: []))
        for (number, piece) in energies { segment.add(number, piece) }
        table.append(segment, row: row)
    }

    /// "(30 g)" below "porcja"
    private mutating func addSizes(_ orphans: [LabelPiece]) {
        let sizes = orphans.compactMap { piece -> (heading: Int, size: Measure)? in
            let before = layout.lines[piece.line].tokens[..<piece.tokens.lowerBound].last
            let isBracketed = before?.isSymbol(["("]) == true
            guard let size = piece.number?.measure, size.unit.isWeightOrVolume, isBracketed || size.amount.isWhole,
                  let nearest = table.nearestHeading(to: piece.x), table.headings[nearest].size == nil,
                  !table.headings[nearest].basis.unit.isWeightOrVolume else { return nil }
            return (nearest, size)
        }
        // Anything else in the row means that these are values whose name was not recognised.
        guard sizes.count == orphans.count else { return }
        for (heading, size) in sizes { table.headings[heading].size = size }
        table.lastRow = row
    }
}
