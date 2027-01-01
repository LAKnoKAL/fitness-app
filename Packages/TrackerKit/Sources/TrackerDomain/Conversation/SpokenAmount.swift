import Foundation

/// What a message says about the amount of one food that is already there. The same words mean different things for different
/// entries: after "2 яйця" the app asks what one weighs, so "60 г" is one egg, and "половину" of 300 g of soup is 150 g.
struct SpokenAmount {
    /// What was served.
    private var quantity: EnteredQuantity?
    private var alternatives: [MeasureUnit] = []
    /// What of it was not eaten.
    private var deductions: [PortionDeduction] = []
    /// "Не доїв", and nobody said how much was left.
    private var isPartOpen = false
    /// "Кожна 80 г", "по 60 г", "одне 60 г"
    private var each: EnteredQuantity?
    private var packageNet: EnteredQuantity?
    private var piecesPerPackage: Rational?
    private var servingsPerPackage: Rational?
    /// A small number without a unit: "1,03" for the density, "3" for the pieces in a pack.
    private var bare: Rational?
    /// "На 50 г більше" adds, "на 50 г менше" takes away.
    private var difference: Rational?
    /// "Разом 160 г" and "з'їв 160 г" are the amount eaten, whatever was asked.
    private var isTotal = false
    /// The amount came without a name, as an answer does.
    private let isAnswer: Bool

    /// With a food, only the words about it count. Without one the whole message is the answer.
    init(_ note: ConversationNote, of food: NamedFood? = nil) {
        isAnswer = food == nil
        let clauses = food.map(note.clauses(about:)) ?? note.clauses
        let text = note.message.text
        func word(before range: Range<String.Index>) -> String { TextNormalizer.words(String(text[..<range.lowerBound])).last ?? "" }
        func word(after range: Range<String.Index>) -> String { TextNormalizer.words(String(text[range.upperBound...])).first ?? "" }
        let mentions = note.reading.mentions.filter { mention in clauses.contains { $0.range.overlaps(mention.range) } }

        for mention in mentions {
            switch mention.role {
            case .each: each = each ?? mention.quantity
            case .packageNet: packageNet = packageNet ?? mention.quantity
            case .perPackageCount:
                if mention.quantity.unit == .serving {
                    servingsPerPackage = mention.quantity.value
                } else {
                    piecesPerPackage = mention.quantity.value
                }
            case .consumed, .context, .unclear: break
            }
        }
        let counts = mentions.filter { $0.role == .consumed && !$0.quantity.isMeasured && !$0.quantity.isShare }
        if let weight = mentions.first(where: { $0.role == .consumed && $0.quantity.isMeasured }) {
            let isOne = Self.perThing.contains(word(before: weight.range)) || IntentWords.one.contains(word(before: weight.range))
            // "60 г штука"
            if isOne || (counts.count == 1 && counts[0].quantity.value == 1 && food == nil) { each = each ?? weight.quantity }
        }
        // A size without a count says nothing about how many there were.
        if each == nil || counts.contains(where: { $0.quantity.value != 1 }) {
            let stated = food ?? note.foods.first { $0.quantity != nil }
            quantity = stated?.quantity
            alternatives = stated?.alternativeUnits ?? []
        }
        if let stated = food ?? note.foods.first(where: { $0.quantity != nil || !$0.deductions.isEmpty || $0.isPartOpen }) {
            deductions = stated.deductions
            isPartOpen = stated.isPartOpen
        }
        if quantity == nil, each == nil, food == nil { bare = note.reading.bareNumbers.first?.value }
        // "Упаковка 300 г, 3 штуки": without a verb the count describes the pack too.
        if packageNet != nil, piecesPerPackage == nil, let count = quantity, count.isNumberOfThings, !note.saysEaten {
            piecesPerPackage = count.value
            quantity = nil
        }
        isTotal = note.saysEaten || clauses.contains { clause in clause.words.contains { FoodWords.total.contains(TextNormalizer.foldLatin($0)) } }

        if let mention = mentions.first(where: { !$0.quantity.isShare }) {
            let before = word(before: mention.range), after = word(after: mention.range)
            let isDifference = ["на", "by", "o"].contains(before) || IntentWords.greater.contains(after) || IntentWords.smaller.contains(after)
            let says = { (words: Set<String>) in clauses.contains { $0.has(words) } }
            let sign: Rational? = says(IntentWords.greater) || says(IntentWords.enlarge) ? 1
                : says(IntentWords.smaller) || says(IntentWords.reduce) ? -1 : nil
            if isDifference, let sign {
                quantity = mention.quantity
                difference = sign
            }
        }
        if note.saysEverything {
            quantity = EnteredQuantity(1, .serving)
            if alternatives.isEmpty { alternatives = [.package, .batch] }
        }
    }

    private static let perThing: Set<String> = ["по", "po"]

    var isEmpty: Bool {
        quantity == nil && each == nil && packageNet == nil && piecesPerPackage == nil && servingsPerPackage == nil && bare == nil
            && deductions.isEmpty && !isPartOpen
    }

    /// A part or all of it, which holds for every food of an entry.
    var isShareOfAll: Bool {
        guard let quantity, each == nil, difference == nil, deductions.isEmpty else { return false }
        return quantity.unit == .serving && (quantity.isShare || (quantity.value == 1 && alternatives.contains(.package) || isEverything))
    }

    private var isEverything: Bool { quantity == EnteredQuantity(1, .serving) }

    /// "По 150 г" holds for every food that waits for an amount.
    var isForEach: Bool { each != nil && quantity == nil }
    var isDifference: Bool { difference != nil }

    /// Whether these words answer what the app asks about a food.
    func answers(_ component: MealComponent) -> Bool {
        guard component.portion.problem != nil, let answered = applied(to: component, replacesShare: true) else { return false }
        return answered.portion.problem != component.portion.problem || answered.food.packaging != component.food.packaging
    }

    /// The food with this amount, or `nil` when the words change nothing about it.
    ///
    /// - Parameter replacesShare: "Третину" takes back the half that was said before, instead of being a third of it.
    func applied(to component: MealComponent, replacesShare: Bool) -> MealComponent? {
        var edited = component
        if let food = described(component) { edited.setFood(food) }
        let entered = component.portion.entered, isAmountKnown = component.portion.problem != .missing(.amount)
        if isPartOpen {
            // The amount that is known is more than what was eaten.
            return MealComponent(
                id: component.id, food: edited.food, portion: .unknown(for: edited.food, evidence: QuantityEvidence(.user)),
                link: component.link, assumptions: component.assumptions
            )
        }
        if let quantity {
            if let difference {
                guard let changed = Self.changing(component, by: quantity, difference) else { return nil }
                edited.setPortion(changed)
            } else if quantity.unit == .serving, quantity.isShare || isEverything, let seen = edited.eatingOffered(quantity.fraction) {
                // "Усе" and "половину" of what the picture shows.
                edited = seen
            } else if isAmountKnown, quantity.unit == .serving, isShareOfAll || quantity.isShare {
                let share = quantity.fraction
                let isNewShare = replacesShare || entered.unit == .batch || share == 1
                edited = edited.scaled(by: isNewShare ? share / entered.fraction : share)
                edited.setPortion(edited.portion.entered)
            } else if isAmountKnown, quantity.isShare, quantity.unit == .piece, entered.isMeasured {
                // "Пів банана" of a banana that was weighed.
                edited.setPortion(entered.eating(quantity.fraction))
            } else if isAnswer, !isTotal, let food = answered(edited.food, quantity, component) {
                edited.setFood(food)
            } else {
                // "З'їв 150 г" is what was eaten, whatever was left before.
                edited.setPortion(
                    ItemResolver.fit(quantity, alternatives, to: edited.food), deductions: isTotal || !deductions.isEmpty ? deductions : nil
                )
            }
        } else if let bare, case .missing(let fact)? = component.portion.problem, fact != .amount,
                  let food = edited.food.answering(fact, with: bare, entered: entered.unit) {
            edited.setFood(food)
        } else if let each, !isAmountKnown || entered.isMeasured {
            // "По 150 г" for foods that were never counted.
            edited.setPortion(each)
        } else if !deductions.isEmpty, isAmountKnown {
            edited.setPortion(entered, deductions: deductions, evidence: component.portion.evidence)
        }
        return edited.says(component) ? nil : edited
    }

    /// The food with what the words say about the pack or one piece of it.
    private func described(_ component: MealComponent) -> FoodSnapshot? {
        var food = component.food
        if let packageNet { food = food.answering(.packageNetContent, with: packageNet) ?? food }
        if let piecesPerPackage { food = food.answering(.piecesPerPackage, with: piecesPerPackage) ?? food }
        if let servingsPerPackage { food.packaging.servings = servingsPerPackage }
        if let each {
            let entered = component.portion.entered
            let fact: MissingFact? = switch entered.unit {
            case .piece, .slice: .pieceWeight
            case .serving: .servingSize
            case .package: .packageNetContent
            case .batch: .batchYield
            case .tablespoon, .teaspoon, .scoop: .spoonCalibration(entered.unit, entered.fill ?? .level)
            case .gram, .milliliter: nil
            }
            if let fact { food = food.answering(fact, with: each) ?? food }
        }
        return food == component.food ? nil : food
    }

    /// The fact the app asks about, taken from an amount that would otherwise be the one eaten.
    private func answered(_ food: FoodSnapshot, _ quantity: EnteredQuantity, _ component: MealComponent) -> FoodSnapshot? {
        guard case .missing(let fact)? = component.portion.problem else { return nil }
        // With the pack weighed, a count says how many it holds.
        if fact == .pieceWeight, food.packaging.netWeight != nil, food.packaging.pieces == nil, quantity.isNumberOfThings {
            return food.answering(.piecesPerPackage, with: quantity)
        }
        return food.answering(fact, with: quantity)
    }

    private static func changing(_ component: MealComponent, by quantity: EnteredQuantity, _ sign: Rational) -> EnteredQuantity? {
        var entered = component.portion.entered
        let step = quantity.value * quantity.fraction * sign
        if entered.unit == quantity.unit {
            entered.value = entered.value * entered.fraction + step
            entered.fraction = 1
            entered.originalText = nil
        } else {
            guard let amount = component.portion.resolved?.amount, component.food.basis.unit == quantity.unit else { return nil }
            entered = EnteredQuantity(amount + step, quantity.unit)
        }
        return entered.value.isPositive ? entered : nil
    }
}

extension EnteredQuantity {
    /// Weighed or poured, not counted.
    var isMeasured: Bool { unit == .gram || unit == .milliliter }
    /// Whole pieces, slices or servings.
    var isNumberOfThings: Bool { [.piece, .slice, .serving].contains(unit) && fraction == 1 && value.isWhole }

    /// "Половину" of what was served: 300 g stay 300 g, and half of them count.
    func eating(_ share: Rational) -> EnteredQuantity {
        var copy = self
        copy.fraction = share
        copy.originalText = nil
        return copy
    }
}

extension MealComponent {
    /// The same food and amount, however the amount was written.
    fileprivate func says(_ other: MealComponent) -> Bool {
        var mine = self, others = other
        mine.setPortion(portion.entered.unquoted, evidence: portion.evidence)
        others.setPortion(other.portion.entered.unquoted, evidence: portion.evidence)
        return mine == others && portion.problem == other.portion.problem
    }
}

extension EnteredQuantity {
    fileprivate var unquoted: EnteredQuantity {
        var copy = self
        copy.originalText = nil
        return copy
    }
}
