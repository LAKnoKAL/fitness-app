import Foundation

/// One food named in a message, before anything was looked up.
struct NamedFood: Sendable, Hashable {
    /// The words for the food. Empty when a clause only states an amount.
    var name: String
    /// What was served. `deductions` say what of it was not eaten.
    var quantity: EnteredQuantity?
    /// Other units the same words allow.
    var alternativeUnits: [MeasureUnit] = []
    /// "200 курки": a number whose unit was left out.
    var isUnitAssumed = false
    /// "2 котлети, 160 г": read as the weight of both, which the review points out.
    var isTotalAssumed = false
    /// "Десь 200 г".
    var isApproximate = false
    /// "Цілий сібас": the weight of a whole fish includes head and bones.
    var isWhole = false
    /// "Курка з кістками 300 г", "яйце зі шкаралупою"
    var isWeighedWithBones = false
    /// "Залишив 100 г", "з них 50 г кістки". In the unit of `quantity` when there is one.
    var deductions: [PortionDeduction] = []
    /// "Не доїв": less than `quantity` was eaten, and nobody said how much.
    var isPartOpen = false
    /// "Третину піци 600 г": a weight was said, and it may be that of the whole or of the part.
    var hasUnclearWeight = false
    var packageNet: EnteredQuantity?
    var piecesPerPackage: Rational?
    var servingsPerPackage: Rational?
    var fatPercentage: Rational?
    /// Energy and nutrients the words state: "350 ккал, білки 20 г".
    var facts: [LabelFact] = []
    /// What the facts are for: 100 g, one bar, the pizza before half of it was eaten. `nil` when it is everything eaten.
    var factsBasis: Measure?
    /// "Решту протеїну". Only the batch knows how much that is.
    var isRest = false
    /// Where the clause stood, for telling which moment it belongs to.
    var range: Range<String.Index>
    /// Everything the person said about it, in their words.
    var words = ""
    /// The unit in front of the name, which puts it in the genitive: "тарілка борщу", "2 шматки піци".
    var unitBefore: MeasureUnit?

    /// Size of one of several: "по 80 г".
    fileprivate(set) var each: EnteredQuantity?
    /// How many there were, once a weight has taken the place of the number.
    private var count: Rational?
    private var areFactsOfEach = false

    init(name: String, range: Range<String.Index>) {
        self.name = name
        self.range = range
    }

    /// "220 ккал", for the amount eaten or for 100 g.
    struct StatedEnergy: Sendable, Hashable {
        var kilocalories: Rational
        /// `nil` when the number is for everything that was eaten.
        var basis: Measure?
    }

    var energy: StatedEnergy? {
        let stated = facts.filter { $0.nutrient == .energy }
        guard let fact = stated.first(where: { $0.unit == .kcal }) ?? stated.first, let value = fact.value,
              let kilocalories = UnitConverter.convert(value, from: fact.unit, for: .energy).value else { return nil }
        return StatedEnergy(kilocalories: kilocalories, basis: factsBasis)
    }
}

// MARK: Taking in what was said, in the order it was said

extension NamedFood {
    /// - Parameter isEaten: An eating verb stands between this and what was said before: "піца 800 ккал, з'їв половину".
    mutating func take(_ mention: QuantityMention, isEaten: Bool) {
        if let reason = mention.deduction { return leave(mention.quantity, reason) }
        switch mention.role {
        case .consumed: eat(mention.quantity, mention.alternativeUnits, isEaten: isEaten)
        case .each: size(mention.quantity)
        case .packageNet: packageNet = packageNet ?? mention.quantity
        case .perPackageCount:
            if mention.quantity.unit == .serving {
                servingsPerPackage = servingsPerPackage ?? mention.quantity.value
            } else {
                piecesPerPackage = piecesPerPackage ?? mention.quantity.value
            }
        // "2 котлети, 160 г" most likely weighs both. Without something counted the number may be anything and stays open.
        case .unclear where mention.quantity.isWeighed && isCounted:
            weigh(mention.quantity)
            isTotalAssumed = true
        case .unclear, .context:
            hasUnclearWeight = hasUnclearWeight || (mention.role == .unclear && mention.quantity.isWeighed)
            return
        }
        isApproximate = isApproximate || mention.isApproximate
    }

    private mutating func eat(_ amount: EnteredQuantity, _ alternatives: [MeasureUnit], isEaten: Bool) {
        // What was stated so far describes more than this.
        if isEaten { settleFacts() }
        guard let known = quantity else {
            if amount.isShare { settleFacts() }
            // "Батончик 220 ккал, 2 шт": the calories were said for one.
            if !facts.isEmpty, factsBasis == nil, !amount.isWeighed, amount.value > 1, !isEaten, isOneNamed { areFactsOfEach = true }
            quantity = amount
            alternativeUnits = alternatives
            return
        }
        // "З'їв все" changes nothing about 350 g.
        if amount.unit == .serving, amount.value == 1, amount.fraction == 1, !alternatives.isEmpty { return }
        if amount.isShare {
            // "Рис 200 г, пів пачки" says the same twice.
            guard isEaten || (amount.unit != .package && amount.unit != .batch) || !known.isWeighed else { return }
            settleFacts()
            quantity = known.scaled(by: amount.fraction)
        } else if known.isWeighed, amount.isWeighed {
            // "Курка 300 г, з'їв 200 г"
            guard isEaten else { return }
            quantity = amount
            isUnitAssumed = false
        } else if amount.isWeighed {
            weigh(amount)
        } else if known.isWeighed, !isEaten {
            multiply(known, by: amount)
        } else {
            quantity = amount
            alternativeUnits = alternatives
        }
    }

    /// "Йогурт 150 г х2", "банан 120 г, 2 шт". "Котлети 160 г, 2 шт" and "хліб 60 г, 2 скибки" may weigh that much together.
    private mutating func multiply(_ size: EnteredQuantity, by number: EnteredQuantity) {
        guard number.value != 1, count == nil, !number.unit.needsCalibration else { return }
        count = number.value
        guard each != nil || (isOneNamed && MeasureLexicon.countsThings(number.originalText ?? "")) else { return isTotalAssumed = true }
        settleFacts()
        each = each ?? size
        quantity = size.times(number.value)
    }

    /// "3 котлети по 80 г" is 240 g.
    private mutating func size(_ amount: EnteredQuantity) {
        each = amount
        alternativeUnits = []
        guard let known = quantity, !known.isWeighed else { return quantity = amount }
        count = known.value * known.fraction
        quantity = amount.times(known.value * known.fraction)
        quantity?.originalText = known.originalText.map { $0 + " " + (amount.originalText ?? "") } ?? amount.originalText
    }

    /// The weight of several things together takes the place of their number.
    private mutating func weigh(_ amount: EnteredQuantity) {
        if let known = quantity { count = known.value * known.fraction }
        quantity = amount
        alternativeUnits = []
    }

    private mutating func leave(_ amount: EnteredQuantity, _ reason: PortionDeduction.Reason) {
        settleFacts()
        deductions.append(PortionDeduction(reason: reason, quantity: amount))
    }

    /// A number without a unit: "200 курки" is grams, "пиво 0,5" is litres.
    mutating func take(_ number: QuantityReading.BareNumber, isEaten: Bool) {
        let isLiquid = NameMatcher.keywords(name).first.map(FoodWords.isLiquid) ?? false
        let isLitres = isLiquid && number.value >= "0.1" && number.value <= 3
        guard isLitres || number.value >= 20 else { return }
        let factor: Rational = isLitres ? 1000 : 1
        let unit = quantity.flatMap { $0.isWeighed ? $0.unit : nil } ?? (isLiquid ? .milliliter : .gram)
        let amount = EnteredQuantity(number.value * factor, unit, low: number.low.map { $0 * factor }, high: number.high.map { $0 * factor })
        if let reason = number.deduction { return leave(amount, reason) }
        if quantity?.unit == .package {
            if isLitres { packageNet = packageNet ?? amount }
        } else if quantity == nil || isEaten {
            isUnitAssumed = quantity.map { !$0.isWeighed } ?? true
            // A drink without a known density still counts in grams.
            eat(amount, unit == .milliliter && !isLitres ? [.gram] : [], isEaten: isEaten)
            isApproximate = isApproximate || number.isApproximate
        }
    }

    mutating func take(_ nutrient: QuantityReading.StatedNutrient) {
        facts.append(nutrient.fact)
        factsBasis = factsBasis ?? nutrient.basis
        areFactsOfEach = areFactsOfEach || (nutrient.isPerThing && factsBasis == nil)
    }

    /// Ties the stated values to the amount known so far, because what follows is only a part of it.
    private mutating func settleFacts() {
        guard !facts.isEmpty, factsBasis == nil, !areFactsOfEach else { return }
        factsBasis = quantity.map { Measure($0.value * $0.fraction, $0.unit) } ?? Measure(1, .serving)
    }

    /// Brings everything into the unit of the amount, once the whole message is read.
    mutating func settle() {
        if areFactsOfEach, factsBasis == nil {
            factsBasis = if let each, each.isWeighed {
                Measure(each.value, each.unit)
            } else if let quantity, quantity.isWeighed, let count, count.isPositive {
                Measure(quantity.value * quantity.fraction / count, quantity.unit)
            } else {
                Measure(1, quantity.map { $0.isWeighed ? .piece : $0.unit } ?? .piece)
            }
        }
        // "Залишив 100 г з 300 г курки"
        if quantity == nil, !deductions.isEmpty, let served = packageNet {
            quantity = served
            packageNet = nil
        }
        if quantity == nil, !deductions.isEmpty, !facts.isEmpty { quantity = EnteredQuantity(1, .serving) }
        guard let served = quantity else { return }
        // "Десь 200 г": limits without a distance between them mark an estimate, wherever the amount goes.
        if isApproximate, served.low == nil {
            quantity?.low = served.value
            quantity?.high = served.value
        }
        for index in deductions.indices {
            var part = deductions[index].quantity
            if part.isShare || (part.unit == .serving && part.value == 1) {
                part = served.times(part.fraction)
            } else if !part.isWeighed, served.isWeighed, let one = each ?? count.flatMap({ served.divided(by: $0) }) {
                part = one.times(part.value * part.fraction)
            } else {
                part = part.times(1)
            }
            part.state = served.state
            part.originalText = nil
            deductions[index].quantity = part
        }
    }

    /// In pieces, slices or spoons. Several packs may hold anything.
    private var isCounted: Bool { quantity.map { $0.unit == .piece || $0.unit == .slice || $0.unit.needsCalibration } ?? false }

    /// One thing by its form: "банан", not "банани".
    private var isOneNamed: Bool { NameMatcher.keywords(name).first.map(FoodWords.isSingular) ?? false }
}

extension EnteredQuantity {
    /// A weight or a volume, not a number of things.
    fileprivate var isWeighed: Bool { unit == .gram || unit == .milliliter }

    /// The same amount times `factor`, no longer quoting the words it was read from.
    func scaled(by factor: Rational) -> EnteredQuantity {
        var copy = self
        copy.fraction *= factor
        copy.originalText = nil
        return copy
    }

    /// Several of them, or a part, written as one number.
    fileprivate func times(_ factor: Rational) -> EnteredQuantity {
        var copy = scaled(by: 1)
        copy.value *= fraction * factor
        copy.fraction = 1
        copy.low = low.map { $0 * fraction * factor }
        copy.high = high.map { $0 * fraction * factor }
        return copy
    }

    fileprivate func divided(by divisor: Rational) -> EnteredQuantity? { divisor.isZero ? nil : times(1 / divisor) }
}
