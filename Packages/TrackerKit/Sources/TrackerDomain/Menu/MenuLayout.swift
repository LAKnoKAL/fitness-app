/// Lines that stand side by side, left to right.
struct MenuRow: Sendable {
    var lines: [MenuLine]

    var top: Double { lines.map(\.box.y).min() ?? 0 }
    var bottom: Double { lines.map(\.box.maxY).max() ?? 0 }
    /// Letter size. The tallest text line decides, because a price is often set larger than the name.
    var height: Double { (lines.filter(\.hasText).map(\.box.height).max() ?? lines.map(\.box.height).max()) ?? 0 }
    var text: String { lines.map(\.text).filter { !$0.isEmpty }.joined(separator: " ") }
    var source: String { lines.map(\.source).joined(separator: " ") }
    var hasText: Bool { lines.contains(where: \.hasText) }
    var isSoldOut: Bool { lines.contains(where: \.isSoldOut) }
    var isCategory: Bool { hasText && lines.allSatisfy { !$0.hasText || $0.isCategory } }
    var basePrices: [MenuPrice] { lines.flatMap(\.prices).filter { !$0.isExtra }.map(\.price) }
    var extraPrices: [MenuPrice] { lines.flatMap(\.prices).filter(\.isExtra).map(\.price) }
    var portions: [MenuPortion] { lines.flatMap(\.portions) }
    var unclearNumbers: [Rational] { lines.flatMap(\.unclearNumbers) }
}

/// Turns the lines of one screenshot into runs of rows that can be read top to bottom.
/// `Double` appears here for picture coordinates only.
enum MenuLayout {
    /// Every element is one column of cards. A list has one, a grid has several.
    static func columns(of lines: [MenuLine]) -> [[MenuRow]] {
        split(askingBetweenRows(BareNumbers.named(in: joiningLooseParts(lines))).filter { $0.role != .interface }).map(rows)
    }

    /// In a plain list a price that could belong to either of two names stays a number that is shown and not used. Where names
    /// and descriptions alternate, a price may well stand between the two.
    private static func askingBetweenRows(_ read: [MenuLine]) -> [MenuLine] {
        var lines = read
        let names = lines.filter { $0.hasText && $0.role == .content && !$0.isCategory }.map(\.box).sorted { $0.midY < $1.midY }
        let steps = zip(names, names.dropFirst()).map { $1.midY - $0.midY }.sorted()
        guard steps.count > 2 else { return lines }
        let usual = steps[steps.count / 2]
        func isUsual(_ step: Double) -> Bool { abs(step - usual) < usual * 0.2 }
        guard steps.filter(isUsual).count * 4 > steps.count * 3 else { return lines }
        for index in lines.indices where !lines[index].hasText && lines[index].prices.contains(where: { !$0.isExtra }) {
            let box = lines[index].box, beside = names.filter { $0.maxX <= box.x }
            guard let above = beside.last(where: { $0.midY <= box.midY }), let below = beside.first(where: { $0.midY > box.midY }),
                  isUsual(below.midY - above.midY), PageSlant.isBetween(above.midY, box.midY, below.midY) else { continue }
            lines[index].unsettle()
        }
        return lines
    }

    static func rows(_ lines: [MenuLine]) -> [MenuRow] {
        rowIndices(Array(lines.indices), lines).map { row in MenuRow(lines: row.map { lines[$0] }) }
    }

    /// Lines side by side, from left to right, and the rows from top to bottom.
    static func rowIndices(_ indices: [Int], _ lines: [MenuLine]) -> [[Int]] {
        var rows: [(members: [Int], first: NormalizedRect)] = []
        for index in indices.sorted(by: { (lines[$0].box.midY, lines[$0].box.x) < (lines[$1].box.midY, lines[$1].box.x) }) {
            // Compare with the first line of the row, so a slanted photo cannot chain rows together.
            if let last = rows.last, overlap(last.first, lines[index].box) >= 0.5 {
                rows[rows.count - 1].members.append(index)
            } else {
                rows.append(([index], lines[index].box))
            }
        }
        return rows.map { $0.members.sorted { lines[$0].box.x < lines[$1].box.x } }
    }

    /// Shared height as a part of the smaller box.
    private static func overlap(_ a: NormalizedRect, _ b: NormalizedRect) -> Double {
        let shared = min(a.maxY, b.maxY) - max(a.y, b.y)
        let smaller = min(a.height, b.height)
        return smaller > 0 ? shared / smaller : 0
    }

    // MARK: Numbers and units on separate lines

    /// Joins "239" with a "₴" printed next to it or under it. Where the pairing is not clear the number
    /// stays without a unit: a wrong guess would turn a price into a weight.
    static func joiningLooseParts(_ lines: [MenuLine]) -> [MenuLine] {
        var result = lines
        var used: Set<Int> = []
        let order = rowIndices(Array(lines.indices), lines).flatMap(\.self)

        func isNumber(_ index: Int) -> Bool {
            if case .numbers = lines[index].loosePart, !used.contains(index) { return true }
            return false
        }
        func isUnit(_ index: Int) -> Bool {
            switch lines[index].loosePart {
            case .currency, .size: !used.contains(index)
            default: false
            }
        }
        func isCurrency(_ index: Int) -> Bool {
            if case .currency = lines[index].loosePart { return isUnit(index) }
            return false
        }
        func join(_ number: Int, _ unit: Int) {
            guard case .numbers(let values, let isMinimum, let isExtra) = lines[number].loosePart else { return }
            switch lines[unit].loosePart {
            case .currency(let currency):
                guard values.count == 1, values[0].isPositive || isExtra else { return }
                result[number].prices = [.init(
                    price: MenuPrice(values[0], currency, isMinimum: isMinimum), isExtra: isExtra
                )]
            case .size(let unit, let factor):
                guard !isExtra, values.allSatisfy(\.isPositive) else { return }
                result[number].portions = [MenuPortion(values.map { $0 * factor }, unit)]
            default: return
            }
            result[number].loosePart = nil
            used.formUnion([number, unit])
        }

        // On one line the neighbour is certain: "239" "₴" or "₴" "239".
        for (left, right) in zip(order, order.dropFirst())
        where overlap(lines[left].box, lines[right].box) >= 0.5 && lines[right].box.x - lines[left].box.maxX <= 0.06 {
            if isNumber(left), isUnit(right) { join(left, right) }
        }
        for (left, right) in zip(order, order.dropFirst())
        where overlap(lines[left].box, lines[right].box) >= 0.5 && lines[right].box.x - lines[left].box.maxX <= 0.06 {
            if isCurrency(left), isNumber(right) { join(right, left) }
        }

        // Stacked: as many units below as there are numbers above.
        var start = 0
        while start < order.count {
            let numbers = run(order, from: start, lines, where: isNumber)
            let units = run(order, from: start + numbers.count, lines, where: isUnit)
            if !numbers.isEmpty, units.count == numbers.count, isNear(numbers.last, units.first, lines) {
                let byColumn = { (a: Int, b: Int) in lines[a].box.midX < lines[b].box.midX }
                for (number, unit) in zip(numbers.sorted(by: byColumn), units.sorted(by: byColumn)) {
                    join(number, unit)
                }
                start += numbers.count + units.count
            } else if start + 1 < order.count, isCurrency(order[start]), isNumber(order[start + 1]),
                      isNear(order[start], order[start + 1], lines),
                      start + 2 >= order.count || !isUnit(order[start + 2]) {
                join(order[start + 1], order[start])
                start += 2
            } else {
                start += max(1, numbers.count)
            }
        }
        return result.indices.filter { !used.contains($0) || result[$0].isValue && result[$0].loosePart == nil }
            .map { result[$0] }
    }

    private static func run(
        _ order: [Int], from start: Int, _ lines: [MenuLine], where condition: (Int) -> Bool
    ) -> [Int] {
        var found: [Int] = []
        for index in order.dropFirst(start) {
            guard condition(index), found.isEmpty || isNear(found.last, index, lines) else { break }
            found.append(index)
        }
        return found
    }

    /// No further apart than one line of text.
    private static func isNear(_ a: Int?, _ b: Int?, _ lines: [MenuLine]) -> Bool {
        guard let a, let b else { return false }
        let first = lines[a].box, second = lines[b].box
        return max(first.y, second.y) - min(first.maxY, second.maxY) <= max(first.height, second.height)
    }

    // MARK: Columns

    private static let columnGap = 0.03

    /// Cuts a grid into its columns. Two names side by side mean a grid, as long as both have a value of
    /// their own; otherwise the text on the right is lettering inside a photo.
    private static func split(_ lines: [MenuLine]) -> [[MenuLine]] {
        let names = lines.filter { $0.hasText && !$0.isCategory && !$0.isSoldOut && $0.role == .content }
        var gutters: [(left: Double, right: Double)] = []
        for a in names {
            for b in names where b.box.x - a.box.maxX >= columnGap && overlap(a.box, b.box) >= 0.5 {
                gutters.append((a.box.maxX, b.box.x))
            }
        }
        guard !gutters.isEmpty else { return lines.isEmpty ? [] : [lines] }
        let middles = gutters.map { ($0.left + $0.right) / 2 }
        let support = { (x: Double) in gutters.filter { $0.left < x && x < $0.right }.count }
        guard let cut = middles.max(by: { support($0) < support($1) }) else { return [lines] }

        let isRight = { (line: MenuLine) in line.box.x > cut }
        let isLeft = { (line: MenuLine) in line.box.maxX < cut }
        let cards = names.filter { name in
            isRight(name) && lines.contains { value in
                isRight(value) && value.isValue && value.box.x < name.box.maxX && name.box.x < value.box.maxX
                    && abs(value.box.midY - name.box.midY) <= 8 * name.box.height
            }
        }
        guard !cards.isEmpty else {
            return split(lines.filter { line in !(isRight(line) && names.contains { $0.box == line.box }) })
        }
        // A strip of cards may sit above an ordinary list. Only rows next to a right-hand card are a grid.
        let margin = 3 * (cards.map(\.box.height).max() ?? 0)
        let right = lines.filter { line in
            isRight(line) && cards.contains { abs($0.box.midY - line.box.midY) <= 8 * $0.box.height }
        }
        let top = (right.map(\.box.y).min() ?? 0) - margin, bottom = (right.map(\.box.maxY).max() ?? 1) + margin
        let inGrid = { (line: MenuLine) in line.box.midY >= top && line.box.midY <= bottom }
        let rightKeys = Set(right.map(\.box))
        let left = lines.filter { isLeft($0) && inGrid($0) }
        let rest = lines.filter { line in !rightKeys.contains(line.box) && !(isLeft(line) && inGrid(line)) }
        return split(rest.filter { $0.box.midY < top }) + split(left) + split(right)
            + split(rest.filter { $0.box.midY >= top })
    }
}
