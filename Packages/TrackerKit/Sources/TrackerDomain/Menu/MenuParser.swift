/// Reads menu screenshots, mostly from Ukrainian delivery apps, into a list of dishes.
///
/// Everything in a picture is untrusted text. It can become a name or a description. It cannot choose,
/// decline or log anything, whatever it says.
public enum MenuParser {
    /// Overlapping screenshots repeat cards. Each dish comes back once, in the order it was first seen.
    public static func parse(_ images: [RecognizedImage]) -> MenuCard {
        var pieces: [MenuPiece] = []
        for image in images {
            let (leveled, slant) = PageSlant.leveled(image)
            let cards = Self.cards(settled(leveled.map(MenuLineReader.read), slant))
            let inReadingOrder = cards.enumerated().sorted { a, b in
                let first = a.element.rows.first, second = b.element.rows.first
                // Cards of one grid row start a hair apart. Compare them as one line, then by column.
                let rowA = ((first?.top ?? 0) * 50).rounded(), rowB = ((second?.top ?? 0) * 50).rounded()
                let left = first?.lines.first?.box.x ?? 0, right = second?.lines.first?.box.x ?? 0
                return (rowA, left, a.offset) < (rowB, right, b.offset)
            }.map(\.element)
            pieces += inReadingOrder.flatMap { MenuPiece.pieces(from: $0, imageID: image.id) }
        }
        return MenuMerger.card(from: pieces)
    }

    private static func cards(_ lines: [MenuLine]) -> [MenuCardCutter.Card] {
        MenuLayout.columns(of: lines).flatMap(MenuCardCutter.cards)
    }

    /// On a creased page nobody knows how the rows run where nothing is printed. A price or a weight that would stand nearest to
    /// another dish if they ran a little higher or lower stays a number that is shown and not used.
    private static func settled(_ read: [MenuLine], _ slant: PageSlant?) -> [MenuLine] {
        guard let slant else { return read }
        var lines = read
        for index in lines.indices { lines[index].place = index }
        /// The line with the name of the dish, for every line that belongs to one.
        var owners: [Int: Int] = [:]
        for card in cards(lines) {
            guard let name = card.name.first?.lines.first?.place else { continue }
            for line in card.rows.flatMap(\.lines) { owners[line.place] = name }
        }
        let texts = lines.filter { $0.hasText && owners[$0.place] != nil }
        for index in lines.indices where !lines[index].hasText {
            guard let owner = owners[index] else { continue }
            let box = lines[index].box
            let near = texts.sorted { abs($0.box.midY - box.midY) < abs($1.box.midY - box.midY) }.prefix(12)
            let doubts = near.map { 2 * slant.uncertainty(from: $0.box.midX, to: box.midX, at: box.midY) }
            /// The dish of the nearest line, if the rows climb a little more or less than it seems on their way from it.
            func nearest(_ direction: Double) -> Int? {
                let distances = zip(near, doubts).map { text, doubt in (text.place, abs(text.box.midY + direction * doubt - box.midY)) }
                return distances.min { $0.1 < $1.1 }.flatMap { owners[$0.0] }
            }
            // On a flat page the order of the lines may say more than the distance. On a creased one both have to agree.
            let isCreased = zip(near, doubts).contains { owners[$0.place] == owner && $1 > box.height / 4 }
            if nearest(0) == owner || isCreased, [-1.0, 0, 1].contains(where: { nearest($0) != owner }) { lines[index].unsettle() }
        }
        return lines
    }

    /// Lists each dish once when the list comes from somewhere else, such as cloud analysis.
    /// The first copy keeps its identity.
    public static func merge(_ dishes: [MenuDish]) -> [MenuDish] {
        MenuMerger.card(from: dishes.map { MenuPiece(supplied: $0) }).dishes
    }
}

/// One card as one picture shows it.
struct MenuPiece: Sendable {
    var dish: MenuDish
    /// An edge of the picture hides the name, the price or both.
    var isCutOff: Bool
    /// The name is only a beginning: it ends in "…" or runs into the edge.
    var isNameShortened: Bool
    /// First card on its picture: the "name" may really be the description of a card further up.
    var mayLackName: Bool
    var confidence: Double
    /// Dishes from elsewhere keep their identity. Dishes read here get one from their final content.
    var isSupplied: Bool

    init(supplied dish: MenuDish) {
        self.dish = dish
        isCutOff = false
        isNameShortened = Self.isShortened(dish.name)
        mayLackName = false
        confidence = 1
        isSupplied = true
    }

    private init(dish: MenuDish, card: MenuCardCutter.Card) {
        self.dish = dish
        isCutOff = card.isCutOff
        isNameShortened = Self.isShortened(dish.name)
            || card.name.flatMap(\.lines).contains { $0.hasText && $0.box.maxX >= 0.985 && $0.box.width < 0.985 }
        mayLackName = card.isFirst
        confidence = card.name.flatMap(\.lines).map(\.confidence).min() ?? 0
        isSupplied = false
    }

    static func isShortened(_ text: String) -> Bool { text.hasSuffix("…") || text.hasSuffix("...") }

    /// Usually one piece. A card that lists sizes ("300 г 199 ₴, 450 г 259 ₴" or "300/450 г 199/259 ₴") gives one per size.
    static func pieces(from card: MenuCardCutter.Card, imageID: String) -> [MenuPiece] {
        let lines = card.rows.flatMap(\.lines)
        let ownRows = card.rows.filter { row in !card.options.contains { $0.name == row.text } }
        let prices = unique(ownRows.flatMap(\.basePrices))
        // A weight on its own line or next to the name belongs to the dish more surely than one in the description.
        let portions = unique(
            [card.values, card.name, card.details].map { $0.flatMap(\.portions) }.first { !$0.isEmpty } ?? []
        )
        let facts = lines.flatMap(\.facts)
        let details = card.details.map(\.text).joined(separator: " ").trimmingMenuSeparators()
        let isSoldOut = card.rows.contains(where: \.isSoldOut)
        var unclear = lines.flatMap(\.unclearNumbers)
        var sizes: [(MenuPortion?, [MenuPrice])] = [(portions.first, prices.sorted { $0.amount < $1.amount })]
        let series = ownRows.flatMap(\.lines).map(\.priceSeries).first { !$0.isEmpty } ?? []
        if portions.count > 1, portions.count == prices.count {
            sizes = zip(portions, prices).map { ($0, [$1]) }
        } else if let currency = prices.first?.currency, !series.isEmpty {
            // "350/30 г" is a dish with its sauce, unless there are as many prices and both grow.
            let parts = portions.count == 1 ? portions[0].parts.map { MenuPortion([$0], portions[0].unit) } : portions
            if parts.count == series.count, isGrowing(parts.map(\.total)), isGrowing(series) {
                sizes = zip(parts, series).map { ($0, [MenuPrice($1, currency)]) }
            } else {
                // The 350 in "350/145 грн" may be a weight.
                unclear += series.filter { amount in !prices.contains { $0.amount == amount } }
            }
        }
        return sizes.map { portion, prices in
            let dish = MenuDish(
                name: card.name.map(\.text).joined(separator: " ").trimmingMenuSeparators(),
                details: details.isEmpty ? nil : details,
                portion: portion, price: prices.first, otherPrices: Array(prices.dropFirst()),
                nutrition: facts.isEmpty ? nil : MenuNutrition(
                    facts: facts, basis: lines.compactMap(\.nutritionBasis).first ?? Measure(1, .serving)
                ),
                addOns: card.options, availability: isSoldOut ? .soldOut : prices.isEmpty ? .unknown : .available,
                unclearNumbers: unique(unclear),
                evidence: [MenuEvidence(imageID: imageID, text: card.rows.map(\.source).joined(separator: "\n"))]
            )
            return MenuPiece(dish: dish, card: card)
        }
    }

    private static func isGrowing(_ values: [Rational]) -> Bool { zip(values, values.dropFirst()).allSatisfy { $0 < $1 } }

    private static func unique<T: Hashable>(_ values: [T]) -> [T] {
        var seen: Set<T> = []
        return values.filter { seen.insert($0).inserted }
    }
}
