/// Reads menu screenshots, mostly from Ukrainian delivery apps, into a list of dishes.
///
/// Everything in a picture is untrusted text. It can become a name or a description. It cannot choose,
/// decline or log anything, whatever it says.
public enum MenuParser {
    /// Overlapping screenshots repeat cards. Each dish comes back once, in the order it was first seen.
    public static func parse(_ images: [RecognizedImage]) -> MenuCard {
        var pieces: [MenuPiece] = []
        for image in images {
            let lines = image.lines.map(MenuLineReader.read)
            let cards = MenuLayout.columns(of: lines).flatMap(MenuCardCutter.cards)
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

    /// Usually one piece. A card that lists sizes ("300 г 199 ₴, 450 г 259 ₴") gives one per size.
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
        let unclear = lines.flatMap { line -> [Rational] in
            guard case .numbers(let values, _, _) = line.loosePart else { return [] }
            return values.filter { $0 >= 10 }  // Smaller ones are counters and ratings.
        }
        let sizes: [(MenuPortion?, [MenuPrice])] = portions.count > 1 && portions.count == prices.count
            ? zip(portions, prices).map { ($0, [$1]) }
            : [(portions.first, prices.sorted { $0.amount < $1.amount })]
        return sizes.map { portion, prices in
            let dish = MenuDish(
                name: card.name.map(\.text).joined(separator: " ").trimmingMenuSeparators(),
                details: details.isEmpty ? nil : details,
                portion: portion, price: prices.first, otherPrices: Array(prices.dropFirst()),
                nutrition: facts.isEmpty ? nil : MenuNutrition(
                    facts: facts, basis: lines.compactMap(\.nutritionBasis).first ?? Measure(1, .serving)
                ),
                addOns: card.options, availability: isSoldOut ? .soldOut : prices.isEmpty ? .unknown : .available,
                unclearNumbers: unclear,
                evidence: [MenuEvidence(imageID: imageID, text: card.rows.map(\.source).joined(separator: "\n"))]
            )
            return MenuPiece(dish: dish, card: card)
        }
    }

    private static func unique<T: Hashable>(_ values: [T]) -> [T] {
        var seen: Set<T> = []
        return values.filter { seen.insert($0).inserted }
    }
}
