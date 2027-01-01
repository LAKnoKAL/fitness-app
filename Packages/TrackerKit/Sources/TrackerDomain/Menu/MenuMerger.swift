/// Recognises the same dish on several pictures and keeps the most complete reading of it.
enum MenuMerger {
    static func card(from pieces: [MenuPiece]) -> MenuCard {
        var groups: [(order: Int, piece: MenuPiece)] = []
        // Whole cards first, so a copy at the edge of a picture always has something to be compared with.
        let whole = pieces.enumerated().filter { !$0.element.isCutOff }
        var cut = pieces.enumerated().filter(\.element.isCutOff)
        for (order, piece) in whole where !piece.mayLackName { place(piece, order, into: &groups) }
        for (order, piece) in whole where piece.mayLackName { place(piece, order, into: &groups) }
        cut.removeAll { order, piece in
            guard let index = groups.firstIndex(where: { isSame(piece, $0.piece) }) else { return false }
            groups[index] = (min(order, groups[index].order), merged(groups[index].piece, piece))
            return true
        }
        // The lower half of a card on one picture and its upper half on another.
        while let (top, bottom) = halves(in: cut) {
            let order = min(cut[top].offset, cut[bottom].offset)
            place(joined(cut[top].element, cut[bottom].element), order, into: &groups)
            for index in [top, bottom].sorted(by: >) { cut.remove(at: index) }
        }
        var leftover: [MenuEvidence] = []
        for (order, piece) in cut {
            let dish = piece.dish
            if !dish.name.isEmpty, dish.price == nil, dish.portion != nil || dish.nutrition != nil {
                // Name and size are readable, only the price is hidden. That is still a dish.
                place(piece, order, into: &groups)
            } else if let index = groups.firstIndex(where: { isContinuation(piece, of: $0.piece) }) {
                groups[index].piece = merged(groups[index].piece, piece)
            } else {
                leftover += dish.evidence
            }
        }
        let dishes = groups.sorted { $0.order < $1.order }.map(\.piece).map { piece -> MenuDish in
            var dish = piece.dish
            if !piece.isSupplied { dish.id = MenuDish.id(name: dish.name, portion: dish.portion, price: dish.price) }
            return dish
        }
        return MenuCard(dishes: distinctIDs(dishes), cutOff: leftover)
    }

    private static func place(_ piece: MenuPiece, _ order: Int, into groups: inout [(order: Int, piece: MenuPiece)]) {
        if let index = groups.firstIndex(where: { isSame(piece, $0.piece) }) {
            groups[index] = (min(order, groups[index].order), merged(groups[index].piece, piece))
        } else {
            groups.append((order, piece))
        }
    }

    /// Two readings may still agree on name, size and price while something else keeps them apart.
    private static func distinctIDs(_ dishes: [MenuDish]) -> [MenuDish] {
        var counts: [String: Int] = [:]
        return dishes.map { dish in
            let key = dish.id.uuidString
            defer { counts[key, default: 0] += 1 }
            guard let count = counts[key] else { return dish }
            var copy = dish
            copy.id = StableID.make("menu-dish-copy", key, String(count))
            return copy
        }
    }

    // MARK: Same dish?

    static func isSame(_ a: MenuPiece, _ b: MenuPiece) -> Bool {
        let samePrice = agree(prices(a.dish), prices(b.dish)), samePortion = agree(sizes(a.dish), sizes(b.dish))
        if samePortion == false { return false }
        let left = TextNormalizer.words(a.dish.name), right = TextNormalizer.words(b.dish.name)
        let areFromOnePicture = Set(a.dish.evidence.map(\.imageID)) == Set(b.dish.evidence.map(\.imageID))
        if samePrice == false {
            // Same name and same weight on two pictures: one dish, and one of the prices was misread or changed.
            return left == right && !left.isEmpty && samePortion == true && !areFromOnePicture
        }
        if left == right, !left.isEmpty { return true }
        if a.isNameShortened || a.isCutOff, isBeginning(left, of: right) { return true }
        if b.isNameShortened || b.isCutOff, isBeginning(right, of: left) { return true }
        guard samePrice == true || samePortion == true else { return false }
        // Two dishes often weigh the same, so a price without a name belongs only to a dish that already shows it.
        if samePrice != true, [a, b].contains(where: { $0.dish.composition.isEmpty && $0.dish.price != nil }) { return false }
        if a.isCutOff || a.mayLackName, isPart(a.dish, of: b.dish) { return true }
        if b.isCutOff || b.mayLackName, isPart(b.dish, of: a.dish) { return true }
        // Misread letters. Names that differ in a number or a short word are different dishes.
        return samePrice == true && !areFromOnePicture && isMisreading(left, right)
    }

    /// `nil` when one side does not show the value.
    private static func agree<T: Hashable>(_ a: Set<T>, _ b: Set<T>) -> Bool? {
        a.isEmpty || b.isEmpty ? nil : !a.isDisjoint(with: b)
    }

    private static func prices(_ dish: MenuDish) -> Set<MenuPrice> {
        Set([dish.price].compactMap { $0 } + dish.otherPrices)
    }

    private static func sizes(_ dish: MenuDish) -> Set<Measure> {
        Set([dish.portion].compactMap { $0 }.map { Measure($0.total, $0.unit) })
    }

    /// "Скляна ку…" begins "Скляна курка з рисом".
    private static func isBeginning(_ short: [String], of long: [String]) -> Bool {
        guard let last = short.last, short.count <= long.count, short.joined().count >= 4 else { return false }
        return short.dropLast() == long.prefix(short.count - 1) && long[short.count - 1].hasPrefix(last)
    }

    /// The visible words of a cut card all appear on the whole one. The last word may be cut as well.
    private static func isPart(_ piece: MenuDish, of whole: MenuDish) -> Bool {
        let visible = TextNormalizer.words(piece.composition), all = Set(TextNormalizer.words(whole.composition))
        guard let last = visible.last else { return true }
        return visible.dropLast().allSatisfy(all.contains) && all.contains { $0.hasPrefix(last) }
    }

    private static func isMisreading(_ a: [String], _ b: [String]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        return zip(a, b).allSatisfy { x, y in
            if x == y { return true }
            guard min(x.count, y.count) >= 5, !(x + y).contains(where: \.isNumber) else { return false }
            return editDistanceIsOne(Array(x), Array(y))
        }
    }

    private static func editDistanceIsOne(_ a: [Character], _ b: [Character]) -> Bool {
        let shared = zip(a, b).prefix { $0 == $1 }.count
        let x = a.dropFirst(shared), y = b.dropFirst(shared)
        return x.dropFirst() == y.dropFirst() || x == y.dropFirst() || x.dropFirst() == y
    }

    // MARK: Halves and option pages

    private static func halves(in cut: [(offset: Int, element: MenuPiece)]) -> (top: Int, bottom: Int)? {
        for (top, upper) in cut.enumerated() where upper.element.dish.price == nil && !upper.element.dish.name.isEmpty {
            for (bottom, lower) in cut.enumerated() where bottom != top && lower.element.dish.price != nil {
                let first = TextNormalizer.words(upper.element.dish.composition)
                let second = TextNormalizer.words(lower.element.dish.composition)
                // They must share a line of text. Two unrelated halves stay apart.
                if second.count >= 2, sharedCount(endOf: first, startOf: second) >= 2 { return (top, bottom) }
            }
        }
        return nil
    }

    /// Longest run of words that ends one text and starts the other.
    private static func sharedCount(endOf first: [String], startOf second: [String]) -> Int {
        stride(from: min(first.count, second.count), to: 0, by: -1)
            .first { first.suffix($0) == second.prefix($0) } ?? 0
    }

    private static func joined(_ upper: MenuPiece, _ lower: MenuPiece) -> MenuPiece {
        var piece = upper
        let first = TextNormalizer.words(upper.dish.composition), second = TextNormalizer.words(lower.dish.composition)
        let rest = second.count - sharedCount(endOf: first, startOf: second)
        // Continue the visible text of the upper half with the words only the lower half shows.
        let addition = lower.dish.composition.split(separator: " ").suffix(rest).joined(separator: " ")
        piece.dish = merge(upper.dish, lower.dish)
        piece.dish.name = upper.dish.name
        let details = [upper.dish.details, rest > 0 ? addition : nil].compactMap { $0 }.joined(separator: " ")
        piece.dish.details = details.isEmpty ? nil : details
        piece.dish.dairy = DairyReader.read(name: piece.dish.name, details: piece.dish.details)
        piece.isCutOff = false
        return piece
    }

    /// A scrolled option list repeats at least one option of the dish it belongs to.
    private static func isContinuation(_ piece: MenuPiece, of whole: MenuPiece) -> Bool {
        piece.dish.name.isEmpty && !Set(piece.dish.addOns).isDisjoint(with: whole.dish.addOns)
    }

    // MARK: Merging

    private static func merged(_ a: MenuPiece, _ b: MenuPiece) -> MenuPiece {
        var result = completeness(b) > completeness(a) ? b : a
        let other = completeness(b) > completeness(a) ? a : b
        result.dish = merge(result.dish, other.dish)
        result.isCutOff = a.isCutOff && b.isCutOff
        if a.isSupplied || b.isSupplied {
            result.dish.id = a.isSupplied ? a.dish.id : b.dish.id
            result.isSupplied = true
        }
        return result
    }

    private static func completeness(_ piece: MenuPiece) -> Double {
        var score = piece.isCutOff ? 0.0 : 8
        if !piece.isNameShortened { score += 8 }
        if !piece.mayLackName { score += 4 }
        if piece.dish.price != nil { score += 2 }
        if piece.dish.portion != nil { score += 2 }
        if piece.dish.nutrition != nil { score += 2 }
        if let details = piece.dish.details { score += MenuPiece.isShortened(details) ? 1 : 2 }
        return score + piece.confidence
    }

    /// Keeps `main` and fills what it does not show from `other`.
    private static func merge(_ main: MenuDish, _ other: MenuDish) -> MenuDish {
        var dish = main
        let texts = [main.details, other.details].compactMap { $0 }
        dish.details = texts.max { a, b in
            (MenuPiece.isShortened(a) ? 0 : 1, a.count) < (MenuPiece.isShortened(b) ? 0 : 1, b.count)
        }
        dish.portion = main.portion ?? other.portion
        dish.price = main.price ?? other.price
        var seen = Set([dish.price].compactMap { $0 })
        dish.otherPrices = (main.otherPrices + [other.price].compactMap { $0 } + other.otherPrices)
            .filter { seen.insert($0).inserted }
        dish.nutrition = main.nutrition ?? other.nutrition
        for option in other.addOns {
            let key = TextNormalizer.words(option.name)
            if let index = dish.addOns.firstIndex(where: { TextNormalizer.words($0.name) == key }) {
                dish.addOns[index].price = dish.addOns[index].price ?? option.price
            } else {
                dish.addOns.append(option)
            }
        }
        // Sold out on any picture is sold out: recommending it would waste a trip.
        let states = [main.availability, other.availability]
        dish.availability = states.contains(.soldOut) ? .soldOut : states.contains(.available) ? .available : .unknown
        dish.dairy = cautious(DairyReader.read(name: dish.name, details: dish.details), main.dairy, other.dairy)
        let resolved = Set([dish.price?.amount].compactMap { $0 } + (dish.portion?.parts ?? []))
        dish.unclearNumbers = Array(Set(main.unclearNumbers + other.unclearNumbers).subtracting(resolved)).sorted()
        for item in other.evidence where !dish.evidence.contains(item) { dish.evidence.append(item) }
        return dish
    }

    /// The fuller text decides, unless one source already saw dairy in the dish.
    private static func cautious(_ read: MenuDairy, _ sources: MenuDairy...) -> MenuDairy {
        var result = read
        if read.status != .explicit, read.status != .lactoseFree {
            if let certain = sources.first(where: { $0.status == .explicit }) {
                result = certain
            } else if read.status != .possible, let possible = sources.first(where: { $0.status == .possible }) {
                result = possible
            }
        }
        for item in (sources + [read]).flatMap(\.lactoseFreeItems) where !result.lactoseFreeItems.contains(item) {
            result.lactoseFreeItems.append(item)
        }
        return result
    }
}
