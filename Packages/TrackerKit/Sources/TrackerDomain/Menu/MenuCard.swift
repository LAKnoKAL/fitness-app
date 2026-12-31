import Foundation

/// Currencies a delivery app or a printed menu can show here.
public enum MenuCurrency: String, Sendable, Hashable, Codable, CaseIterable {
    case uah = "UAH", pln = "PLN", eur = "EUR", usd = "USD", gbp = "GBP"
}

public struct MenuPrice: Sendable, Hashable, Codable {
    public var amount: Rational
    public var currency: MenuCurrency
    /// "від 199 ₴": the real price depends on options.
    public var isMinimum: Bool
    /// "95 ₴ за 100 г": the price of that amount, not of the dish.
    public var per: Measure?

    public init(_ amount: Rational, _ currency: MenuCurrency, isMinimum: Bool = false, per: Measure? = nil) {
        self.amount = amount
        self.currency = currency
        self.isMinimum = isMinimum
        self.per = per
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        amount = try container.decode(Rational.self, forKey: .amount)
        currency = try container.decode(MenuCurrency.self, forKey: .currency)
        isMinimum = try container.decodeIfPresent(Bool.self, forKey: .isMinimum) ?? false
        per = try container.decodeIfPresent(Measure.self, forKey: .per)
    }
}

/// Printed size of a dish. "350/50 г" keeps both parts, usually the dish and its sauce or side.
public struct MenuPortion: Sendable, Hashable, Codable {
    public var parts: [Rational]
    /// `.gram` or `.milliliter`. Kilograms and litres are converted when the menu is read.
    public var unit: MeasureUnit

    public init(_ parts: [Rational], _ unit: MeasureUnit) {
        self.parts = parts
        self.unit = unit
    }

    public var total: Rational { parts.sum() }
}

/// Nutrition the menu itself prints, exactly as shown.
public struct MenuNutrition: Sendable, Hashable, Codable {
    public var facts: [LabelFact]
    /// One serving, unless the menu says "на 100 г".
    public var basis: Measure

    public init(facts: [LabelFact], basis: Measure = Measure(1, .serving)) {
        self.facts = facts
        self.basis = basis
    }
}

/// Extra or modifier with its own price. It is never part of the dish unless the person says so.
public struct MenuAddOn: Sendable, Hashable, Codable {
    public var name: String
    public var price: MenuPrice?

    public init(name: String, price: MenuPrice? = nil) {
        self.name = name
        self.price = price
    }
}

/// Raw values match `FoodDraft.schema.json`.
public enum MenuAvailability: String, Sendable, Hashable, Codable, CaseIterable {
    /// Listed without a sold-out mark.
    case available
    case soldOut = "sold_out"
    case unknown
}

/// What the menu text says about dairy. A menu without a warning proves nothing.
public struct MenuDairy: Sendable, Hashable, Codable {
    public var status: DairyStatus
    /// The menu states there is no dairy at all ("vegan", "без молочних продуктів").
    public var isStatedDairyFree: Bool
    /// Words behind the status.
    public var hints: [String]
    /// Ingredients the menu calls lactose-free. They still hold milk protein, and the others may hold lactose.
    public var lactoseFreeItems: [String]

    public init(
        _ status: DairyStatus, isStatedDairyFree: Bool = false, hints: [String] = [], lactoseFreeItems: [String] = []
    ) {
        self.status = status
        self.isStatedDairyFree = isStatedDairyFree
        self.hints = hints
        self.lactoseFreeItems = lactoseFreeItems
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = try container.decode(DairyStatus.self, forKey: .status)
        isStatedDairyFree = try container.decodeIfPresent(Bool.self, forKey: .isStatedDairyFree) ?? false
        hints = try container.decodeIfPresent([String].self, forKey: .hints) ?? []
        lactoseFreeItems = try container.decodeIfPresent([String].self, forKey: .lactoseFreeItems) ?? []
    }
}

/// Visible text a value was read from. Untrusted: it is shown to the person and never obeyed.
public struct MenuEvidence: Sendable, Hashable, Codable {
    public var imageID: String
    public var text: String

    public init(imageID: String, text: String) {
        self.imageID = imageID
        self.text = text
    }
}

/// One orderable dish. Anything the menu did not show is `nil`.
public struct MenuDish: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var name: String
    /// Description or ingredient list under the name.
    public var details: String?
    public var portion: MenuPortion?
    public var price: MenuPrice?
    /// Other prices printed on the same card, such as the one before a discount.
    public var otherPrices: [MenuPrice]
    public var nutrition: MenuNutrition?
    public var addOns: [MenuAddOn]
    public var availability: MenuAvailability
    public var dairy: MenuDairy
    /// Numbers shown without a unit. Each could be a price or a weight, so neither was assumed.
    public var unclearNumbers: [Rational]
    public var evidence: [MenuEvidence]

    /// Dairy hints are read from the name and details when `dairy` is not given.
    public init(
        id: UUID? = nil, name: String, details: String? = nil, portion: MenuPortion? = nil, price: MenuPrice? = nil,
        otherPrices: [MenuPrice] = [], nutrition: MenuNutrition? = nil, addOns: [MenuAddOn] = [],
        availability: MenuAvailability = .available, dairy: MenuDairy? = nil, unclearNumbers: [Rational] = [],
        evidence: [MenuEvidence] = []
    ) {
        self.id = id ?? Self.id(name: name, portion: portion, price: price)
        self.name = name
        self.details = details
        self.portion = portion
        self.price = price
        self.otherPrices = otherPrices
        self.nutrition = nutrition
        self.addOns = addOns
        self.availability = availability
        self.dairy = dairy ?? DairyReader.read(name: name, details: details)
        self.unclearNumbers = unclearNumbers
        self.evidence = evidence
    }

    /// The same card read twice gets the same identity. Size and price keep "0,33 л" and "0,5 л" apart.
    static func id(name: String, portion: MenuPortion?, price: MenuPrice?) -> UUID {
        StableID.make("menu-dish", parts: [
            TextNormalizer.words(name).joined(separator: " "),
            portion.map { $0.total.canonicalText + $0.unit.rawValue } ?? "",
            price.map { $0.amount.canonicalText + $0.currency.rawValue } ?? "",
        ])
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        details = try container.decodeIfPresent(String.self, forKey: .details)
        portion = try container.decodeIfPresent(MenuPortion.self, forKey: .portion)
        price = try container.decodeIfPresent(MenuPrice.self, forKey: .price)
        otherPrices = try container.decodeIfPresent([MenuPrice].self, forKey: .otherPrices) ?? []
        nutrition = try container.decodeIfPresent(MenuNutrition.self, forKey: .nutrition)
        addOns = try container.decodeIfPresent([MenuAddOn].self, forKey: .addOns) ?? []
        availability = try container.decodeIfPresent(MenuAvailability.self, forKey: .availability) ?? .unknown
        dairy = try container.decodeIfPresent(MenuDairy.self, forKey: .dairy) ?? MenuDairy(.unknown)
        unclearNumbers = try container.decodeIfPresent([Rational].self, forKey: .unclearNumbers) ?? []
        evidence = try container.decodeIfPresent([MenuEvidence].self, forKey: .evidence) ?? []
    }

    /// Everything the menu says about what is in the dish.
    var composition: String { [name, details].compactMap { $0 }.joined(separator: ", ") }
}

/// Dishes read from one or more pictures of the same menu, each listed once.
public struct MenuCard: Sendable, Hashable {
    public var dishes: [MenuDish]
    /// Pieces of cards cut off by the edge of a picture that no other picture completed.
    public var cutOff: [MenuEvidence]

    public init(dishes: [MenuDish] = [], cutOff: [MenuEvidence] = []) {
        self.dishes = dishes
        self.cutOff = cutOff
    }
}
