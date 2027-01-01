import Foundation
import TrackerDomain

/// What a person says is printed. A value that is left out was not checked, `null` means that it is not there.
enum Stated<Value: Codable & Sendable & Hashable>: Sendable, Hashable {
    case unchecked, absent
    case printed(Value)
}

/// `case.json`: photos of one product or one menu and what they really say.
struct Case: Codable, Sendable {
    enum Kind: String, Codable, Sendable { case label, menu }

    struct Label: Codable, Sendable {
        var name = Stated<String>.unchecked
        /// "100 g", "30 g"
        var basis = Stated<String>.unchecked
        /// By `NutrientID`: "energy" in kilocalories, the rest in their usual unit.
        var values: [String: Rational?] = [:]
        /// "500 g", "330 ml"
        var netContent = Stated<String>.unchecked

        enum CodingKeys: String, CodingKey { case name, basis, energy, protein, fat, carbohydrate, other, netContent }
    }

    struct Dish: Codable, Sendable {
        var name: String
        var price = Stated<Rational>.unchecked
        /// Grams or millilitres of the whole dish.
        var weight = Stated<Rational>.unchecked
        var isSoldOut: Bool?
        /// The menu names something with milk in it.
        var hasDairy: Bool?

        enum CodingKeys: String, CodingKey { case name, price, weight, isSoldOut = "soldOut", hasDairy = "dairy" }
    }

    /// What was really eaten of it, weighed on scales, and the words typed with the photos.
    struct Eaten: Codable, Sendable {
        var note: String
        var grams: Rational?
        var energy: Rational?

        enum CodingKeys: String, CodingKey { case note, grams, energy = "kcal" }
    }

    var kind: Kind
    var photos: [String]
    var language: String
    var condition: String
    var source: String
    var label: Label?
    var menu: [Dish]?
    var eaten: Eaten?
}

extension KeyedDecodingContainer {
    fileprivate func stated<Value>(_ key: Key) throws -> Stated<Value> {
        guard contains(key) else { return .unchecked }
        return try decodeNil(forKey: key) ? .absent : .printed(decode(Value.self, forKey: key))
    }
}

extension KeyedEncodingContainer {
    fileprivate mutating func encode<Value>(_ value: Stated<Value>, forKey key: Key) throws {
        switch value {
        case .unchecked: break
        case .absent: try encodeNil(forKey: key)
        case .printed(let value): try encode(value, forKey: key)
        }
    }
}

extension Case.Label {
    private static let main: [(CodingKeys, NutrientID)] = [
        (.energy, .energy), (.protein, .protein), (.fat, .fat), (.carbohydrate, .carbohydrate),
    ]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.stated(.name)
        basis = try container.stated(.basis)
        netContent = try container.stated(.netContent)
        values = try container.decodeIfPresent([String: Rational?].self, forKey: .other) ?? [:]
        for (key, nutrient) in Self.main where container.contains(key) {
            values[nutrient.rawValue] = .some(try container.decodeIfPresent(Rational.self, forKey: key))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self), other = values
        try container.encode(name, forKey: .name)
        try container.encode(basis, forKey: .basis)
        try container.encode(netContent, forKey: .netContent)
        for (key, nutrient) in Self.main {
            guard let value = other.removeValue(forKey: nutrient.rawValue) else { continue }
            try container.encode(value, forKey: key)
        }
        if !other.isEmpty { try container.encode(other, forKey: .other) }
    }
}

extension Case.Dish {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        price = try container.stated(.price)
        weight = try container.stated(.weight)
        isSoldOut = try container.decodeIfPresent(Bool.self, forKey: .isSoldOut)
        hasDairy = try container.decodeIfPresent(Bool.self, forKey: .hasDairy)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(price, forKey: .price)
        try container.encode(weight, forKey: .weight)
        try container.encodeIfPresent(isSoldOut, forKey: .isSoldOut)
        try container.encodeIfPresent(hasDairy, forKey: .hasDairy)
    }
}
