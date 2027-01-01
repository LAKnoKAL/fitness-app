import Foundation
import TrackerDomain

/// How one value came out.
enum Outcome: Sendable {
    case right, wrong
    /// Not read, or asked for.
    case missing
    /// It is not printed, and the app shows a value.
    case invented
}

struct Tally: Sendable {
    var right = 0, wrong = 0, missing = 0, invented = 0
    /// Values that are printed.
    var printed: Int { right + wrong + missing }

    static func + (a: Tally, b: Tally) -> Tally {
        Tally(right: a.right + b.right, wrong: a.wrong + b.wrong, missing: a.missing + b.missing, invented: a.invented + b.invented)
    }
}

/// Kilocalories: what is true and what the app shows.
struct EnergyPair: Sendable { let actual: Rational, shown: Rational }

/// The comparison of one case, or of many added up.
struct Score: Sendable {
    var cases = 0
    var fields: [String: Tally] = [:]
    /// Of the missing values, those the app asks for.
    var asked = 0
    var printedEnergy: [EnergyPair] = [], eatenEnergy: [EnergyPair] = [], eatenGrams: [EnergyPair] = []
    /// Meals with a known weight or energy for which the app gave no number.
    var eatenWithoutAnswer = 0
    var dishes = 0, found = 0, missed = 0, doubled = 0, inventedDishes = 0
    var wrongSoldOut = 0, wrongDairy = 0, pricesAsWeights = 0
    /// One line for each thing that is not right.
    var remarks: [String] = []

    /// What must never happen, however bad the photo is.
    var hasForbidden: Bool { pricesAsWeights + doubled + fields.values.map(\.invented).reduce(0, +) > 0 }

    static func + (a: Score, b: Score) -> Score {
        var sum = a
        sum.cases += b.cases
        sum.fields.merge(b.fields, uniquingKeysWith: +)
        sum.asked += b.asked
        sum.printedEnergy += b.printedEnergy
        sum.eatenEnergy += b.eatenEnergy
        sum.eatenGrams += b.eatenGrams
        sum.eatenWithoutAnswer += b.eatenWithoutAnswer
        (sum.dishes, sum.found, sum.missed) = (a.dishes + b.dishes, a.found + b.found, a.missed + b.missed)
        (sum.doubled, sum.inventedDishes) = (a.doubled + b.doubled, a.inventedDishes + b.inventedDishes)
        (sum.wrongSoldOut, sum.wrongDairy) = (a.wrongSoldOut + b.wrongSoldOut, a.wrongDairy + b.wrongDairy)
        sum.pricesAsWeights += b.pricesAsWeights
        sum.remarks += b.remarks
        return sum
    }
}

extension Score {
    init(_ item: Case, named name: String, _ reading: Reading) {
        cases = 1
        if let label = item.label { compare(label, reading) }
        if let menu = item.menu { compare(menu, reading.dishes) }
        if let eaten = item.eaten {
            for (actual, shown, keep) in [
                (eaten.energy, reading.eatenEnergy, \Score.eatenEnergy), (eaten.grams, reading.eatenGrams, \.eatenGrams),
            ] as [(Rational?, Rational?, WritableKeyPath<Score, [EnergyPair]>)] {
                guard let actual, actual.isPositive else { continue }
                if let shown { self[keyPath: keep].append(EnergyPair(actual: actual, shown: shown)) } else { eatenWithoutAnswer += 1 }
            }
        }
        remarks = remarks.map { name + ": " + $0 }
    }

    private mutating func note<Value: Equatable>(
        _ field: String, _ actual: Stated<Value>, _ shown: Value?, isAsked: Bool = false, text: (Value) -> String,
        isSame: (Value, Value) -> Bool = { $0 == $1 }
    ) {
        let outcome: Outcome
        switch (actual, shown) {
        case (.unchecked, _), (.absent, nil): return
        case (.absent, let shown?):
            outcome = .invented
            remarks.append("\(field) \(text(shown)) is not printed")
        case (.printed(let actual), let shown?) where isSame(actual, shown): outcome = .right
        case (.printed(let actual), let shown?):
            outcome = .wrong
            remarks.append("\(field) \(text(shown)) instead of \(text(actual))")
        case (.printed(let actual), nil):
            outcome = .missing
            asked += isAsked ? 1 : 0
            remarks.append("\(field) \(text(actual)) \(isAsked ? "is asked for" : "was not read")")
        }
        switch outcome {
        case .right: fields[field, default: Tally()].right += 1
        case .wrong: fields[field, default: Tally()].wrong += 1
        case .missing: fields[field, default: Tally()].missing += 1
        case .invented: fields[field, default: Tally()].invented += 1
        }
    }

    private static func isSameName(_ a: String, _ b: String) -> Bool {
        min(NameMatcher.score(a, against: b), NameMatcher.score(b, against: a)) >= 0.85
    }

    // MARK: Labels

    private mutating func compare(_ label: Case.Label, _ reading: Reading) {
        note("name", label.name, reading.label?.names.first?.text, text: { "“\($0)”" }, isSame: Self.isSameName)
        note("basis", label.basis, reading.food.map { Reading.text($0.basis) }, text: { $0 })
        let packaging = reading.label?.packaging
        let content = packaging?.netWeight.map { Measure($0, .gram) } ?? packaging?.netVolume.map { Measure($0, .milliliter) }
        note("net content", label.netContent, content.map(Reading.text), text: { $0 })
        for (key, value) in label.values.sorted(by: { $0.key < $1.key }) {
            let isEstimated = key == NutrientID.energy.rawValue && reading.food?.energyOrigin == .estimatedFromMacros
            // An energy worked out from the other values says so in the app and claims nothing about the pack.
            let shown = isEstimated ? nil : reading.food?.nutrients[NutrientID(rawValue: key)]?.value
            note(key, value.map { .printed($0) } ?? .absent, shown, isAsked: reading.asked.contains(key), text: \.canonicalText)
            if key == NutrientID.energy.rawValue, let value, value.isPositive, let shown {
                printedEnergy.append(EnergyPair(actual: value, shown: shown))
            }
        }
    }

    // MARK: Menus

    private mutating func compare(_ menu: [Case.Dish], _ shown: [MenuDish]) {
        dishes = menu.count
        var open = Array(shown.indices)
        /// The same name may stand for two sizes, so price and weight decide between equal names.
        func take(_ dish: Case.Dish) -> MenuDish? {
            let fitting = open.filter { Self.isSameName(dish.name, shown[$0].name) }
            func fits(_ found: MenuDish) -> Int {
                (dish.price == .printed(found.price?.amount ?? -1) ? 1 : 0) + (dish.weight == .printed(found.portion?.total ?? -1) ? 1 : 0)
            }
            guard let best = fitting.max(by: { fits(shown[$0]) < fits(shown[$1]) }) else { return nil }
            open.removeAll { $0 == best }
            return shown[best]
        }
        for dish in menu {
            guard let read = take(dish) else {
                missed += 1
                remarks.append("dish “\(dish.name)” was not found")
                continue
            }
            found += 1
            note("price", dish.price, read.price?.amount, isAsked: !read.unclearNumbers.isEmpty, text: \.canonicalText)
            note("weight", dish.weight, read.portion?.total, isAsked: !read.unclearNumbers.isEmpty, text: \.canonicalText)
            if case .printed(let price) = dish.price, read.portion?.total == price, dish.weight != .printed(price) {
                pricesAsWeights += 1
                remarks.append("price of “\(dish.name)” is shown as its weight")
            }
            if let isSoldOut = dish.isSoldOut, isSoldOut != (read.availability == .soldOut) {
                wrongSoldOut += 1
                remarks.append("“\(dish.name)” is \(isSoldOut ? "sold out and offered" : "there and shown as sold out")")
            }
            let hasWarning = read.dairy.status == .explicit || read.dairy.status == .possible
            if let hasDairy = dish.hasDairy, hasDairy ? !hasWarning : read.dairy.status == .explicit {
                wrongDairy += 1
                remarks.append("“\(dish.name)” \(hasDairy ? "has dairy and no mark" : "has no dairy and is marked")")
            }
        }
        for index in open {
            if menu.contains(where: { Self.isSameName($0.name, shown[index].name) }) {
                doubled += 1
                remarks.append("dish “\(shown[index].name)” is there twice")
            } else {
                inventedDishes += 1
                remarks.append("“\(shown[index].name)” is no dish of this menu")
            }
        }
    }
}
