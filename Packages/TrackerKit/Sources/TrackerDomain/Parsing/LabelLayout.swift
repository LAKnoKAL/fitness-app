/// One recognised line. Knows roughly where each word stands, because text recognition often returns a whole table
/// row, or a heading over several columns, as a single line.
struct LabelLine: Sendable {
    let text: TokenizedText
    let box: NormalizedRect

    init(_ text: String, _ box: NormalizedRect) {
        self.text = TokenizedText(text)
        self.box = box
    }

    var tokens: [TextToken] { text.tokens }

    /// Horizontal centre of some tokens, as if all characters were equally wide.
    func midX(_ range: Range<Int>) -> Double {
        let start = tokens[range.lowerBound].span.lowerBound, end = tokens[range.upperBound - 1].span.upperBound
        return box.x + box.width * Double(start + end) / 2 / Double(max(text.length, 1))
    }
}

/// The lines of one picture put back into rows and paragraphs.
struct LabelLayout: Sendable {
    let imageID: String
    let lines: [LabelLine]
    /// Lines that stand next to each other, top to bottom and left to right.
    let rows: [[Int]]
    /// Lines that follow each other in the same column of text.
    let blocks: [[Int]]

    init(_ image: RecognizedImage) {
        imageID = image.id
        let (leveled, slant) = PageSlant.leveled(image), printed = leveled.filter { line in line.text.contains { !$0.isWhitespace } }
        // What the rows themselves say corrects a measured slope only a little.
        let isMeasured = printed.contains { $0.slope != nil }
        let slope = Self.slope(of: printed.map { LabelLine($0.text, $0.box) }, upTo: isMeasured ? 0.03 : 0.4)
        let boxes = printed.map { Self.straightened($0.box, slope ?? 0) }
        blocks = Self.blocks(boxes)
        let unsettled = Self.unsettled(printed.map { LabelLine($0.text, $0.box) }, boxes, slant)
        rows = Self.rows(boxes).map { $0.filter { !unsettled.contains($0) } }.filter { !$0.isEmpty }
        // Without a table and without measured slopes the direction of a tilt stays unknown. The size of the letters does not.
        let rise = slope.map(abs) ?? (isMeasured ? 0 : Self.steepness(printed.map(\.box)))
        lines = zip(Self.joiningHyphens(printed.map(\.text), blocks), printed).map { text, line in
            LabelLine(text, Self.straightened(line.box, slope ?? 0, rise: rise))
        }
    }

    func row(of line: Int) -> [Int] { rows.first { $0.contains(line) } ?? [line] }

    /// "Węglo-" at the end of a line and "wodany" at the start of the next are one word.
    private static func joiningHyphens(_ printed: [String], _ blocks: [[Int]]) -> [String] {
        var texts = printed
        for block in blocks {
            for (upper, lower) in zip(block, block.dropFirst()) {
                let end = texts[upper].reversed().drop(while: \.isWhitespace)
                guard let hyphen = end.first, "-\u{00AD}\u{2010}".contains(hyphen), end.dropFirst().first?.isLetter == true,
                      texts[lower].first?.isLowercase == true else { continue }
                let rest = texts[lower].prefix { !$0.isWhitespace }
                texts[upper] = String(end.dropFirst().reversed()) + rest
                texts[lower] = String(texts[lower].dropFirst(rest.count))
            }
        }
        return texts
    }

    // MARK: Geometry

    /// A pack is rarely photographed straight, and a tilt of three degrees already moves the values of a wide table by one
    /// row. The right slope puts a value next to every name and kcal next to energy. `nil` when there is no table.
    private static func slope(of lines: [LabelLine], upTo limit: Double) -> Double? {
        struct Entry {
            let box: NormalizedRect
            /// `nil` when the text does not tell.
            let isEnergy: Bool?
            var isNutrient = false
        }
        var labels: [Entry] = [], values: [Entry] = []
        for line in lines {
            let nutrient = line.tokens.indices.lazy.compactMap { LabelLexicon.name(line.tokens, at: $0)?.nutrient }.first
            if nutrient == nil, line.tokens.first(where: { $0.kind != .symbol })?.kind == .number {
                let unit = line.tokens.lazy.compactMap { $0.kind == .word ? LabelLexicon.unit($0.text) : nil }.first
                values.append(Entry(box: line.box, isEnergy: unit?.isEnergy))
            } else {
                labels.append(Entry(box: line.box, isEnergy: nutrient.map { $0 == .energy }, isNutrient: nutrient != nil))
            }
        }
        guard labels.filter(\.isNutrient).count > 1, values.count > 1 else { return nil }

        let boxes = lines.map(\.box)
        let expected = steepness(boxes)
        func cost(_ slope: Double) -> Double {
            /// How far a value is from its place beside or just below a name, in line heights.
            func distance(_ label: Entry, _ value: Entry) -> Double {
                let drop = value.box.midY - label.box.midY - slope * (value.box.midX - label.box.midX)
                let lines = drop / max(min(label.box.height, value.box.height), .leastNonzeroMagnitude)
                if label.isNutrient, (0.8...2.5).contains(lines), overlap(label.box, value.box) >= 0.5 { return 0.25 }
                return label.box.midX < value.box.midX ? abs(lines) : .infinity
            }
            // A straight picture stays straight unless a tilt explains the rows better.
            var cost = 2 * abs(slope) + 40 * max(abs(abs(slope) - expected) - 0.07, 0)
            for value in values {
                guard let nearest = labels.map({ ($0, distance($0, value)) }).min(by: { $0.1 < $1.1 }), nearest.1 < 1 else {
                    cost += 1
                    continue
                }
                let disagree = value.isEnergy != nil && nearest.0.isEnergy != nil && value.isEnergy != nearest.0.isEnergy
                cost += nearest.1 + (disagree ? 2 : 0)
            }
            for label in labels where label.isNutrient {
                cost += min(values.map { distance(label, $0) }.min() ?? 1, 1)
            }
            return cost
        }
        // The box of a tilted line is at least as tall as the line rises.
        let steepest = boxes.map { $0.height / max($0.width, .leastNonzeroMagnitude) }.min() ?? 0
        let slopes = (-40...40).map { Double($0) / 100 }.filter { abs($0) <= min(steepest, limit) }
        return slopes.map { ($0, cost($0)) }.min { $0.1 < $1.1 }?.0 ?? 0
    }

    /// How much the lines rise or fall, judging by their boxes alone: on a tilted picture the longer lines have taller boxes.
    private static func steepness(_ boxes: [NormalizedRect]) -> Double {
        let growth = boxes.indices.flatMap { index in
            boxes[..<index].compactMap { other -> Double? in
                let difference = boxes[index].width - other.width
                return abs(difference) > 0.05 ? (boxes[index].height - other.height) / difference : nil
            }
        }
        return growth.isEmpty ? 0 : max(growth.sorted()[growth.count / 2], 0)
    }

    /// The box the line would have without the tilt. A tilted line needs a taller box than its letters.
    private static func straightened(_ box: NormalizedRect, _ slope: Double, rise: Double? = nil) -> NormalizedRect {
        let height = max(box.height - (rise ?? abs(slope)) * box.width, box.height / 4)
        return NormalizedRect(x: box.x, y: box.midY - slope * box.midX - height / 2, width: box.width, height: height)
    }

    private static func overlap(_ a: NormalizedRect, _ b: NormalizedRect) -> Double {
        (min(a.maxX, b.maxX) - max(a.x, b.x)) / max(min(a.width, b.width), .leastNonzeroMagnitude)
    }

    private static func rows(_ boxes: [NormalizedRect]) -> [[Int]] {
        var rows: [[Int]] = []
        for index in boxes.indices.sorted(by: { boxes[$0].midY < boxes[$1].midY }) {
            if let row = rows.last {
                let middle = row.map { boxes[$0].midY }.reduce(0, +) / Double(row.count)
                let height = (row + [index]).map { boxes[$0].height }.min() ?? 0
                if boxes[index].midY - middle < height / 2, row.allSatisfy({ overlap(boxes[$0], boxes[index]) < 0.3 }) {
                    rows[rows.count - 1].append(index)
                    continue
                }
            }
            rows.append([index])
        }
        return rows.map { row in row.sorted { boxes[$0].x < boxes[$1].x } }
    }

    /// Values that could belong to either of two names, so nobody gets them and both are asked for.
    private static func unsettled(_ lines: [LabelLine], _ boxes: [NormalizedRect], _ slant: PageSlant?) -> Set<Int> {
        var names: [(box: NormalizedRect, nutrient: NutrientID)] = [], values: [Int] = []
        for (index, line) in lines.enumerated() {
            if let nutrient = line.tokens.indices.lazy.compactMap({ LabelLexicon.name(line.tokens, at: $0)?.nutrient }).first {
                names.append((boxes[index], nutrient))
            } else if line.tokens.first(where: { $0.kind != .symbol })?.kind == .number,
                      !line.tokens.contains(where: { $0.kind == .word && LabelLexicon.unit($0.text)?.isEnergy == true }) {
                values.append(index)
            }
        }
        names.sort { $0.box.midY < $1.box.midY }
        let steps = zip(names, names.dropFirst()).map { $1.box.midY - $0.box.midY }.sorted()
        guard steps.count > 1 else { return [] }
        let usual = steps[steps.count / 2]
        return Set(values.filter { index in
            let box = boxes[index], beside = names.filter { $0.box.maxX <= box.x }
            guard let above = beside.last(where: { $0.box.midY <= box.midY }), let below = beside.first(where: { $0.box.midY > box.midY }),
                  above.nutrient != below.nutrient else { return false }
            let uncertainty = slant?.uncertainty(from: above.box.midX, to: box.midX, at: box.midY) ?? 0
            // A larger step hides a second line of a name, and the value may well stand beside that one.
            return below.box.midY - above.box.midY < usual * 1.4
                && PageSlant.isBetween(above.box.midY, box.midY, below.box.midY, uncertainty: uncertainty)
        })
    }

    /// Links each line with the nearest one right below it. The gap inside a paragraph is smaller than a line.
    private static func blocks(_ boxes: [NormalizedRect]) -> [[Int]] {
        let order = boxes.indices.sorted { boxes[$0].midY < boxes[$1].midY }
        var follower: [Int: Int] = [:]
        var hasPredecessor: Set<Int> = []
        for (position, upper) in order.enumerated() {
            let box = boxes[upper]
            let lower = order[(position + 1)...].first { candidate in
                let other = boxes[candidate]
                return other.midY - box.midY < (box.height + other.height) / 2 + min(box.height, other.height)
                    && overlap(box, other) >= 0.5 && !hasPredecessor.contains(candidate)
            }
            guard let lower else { continue }
            follower[upper] = lower
            hasPredecessor.insert(lower)
        }
        return order.filter { !hasPredecessor.contains($0) }.map { first in
            var block = [first]
            while let next = follower[block[block.count - 1]] { block.append(next) }
            return block
        }
    }
}
