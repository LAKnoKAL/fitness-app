/// Lets a screen offer only units that lead somewhere, and fill in the one fact that is missing.
extension FoodSnapshot {
    /// Units that already convert to the basis of the nutrition facts, basis unit first.
    public var convertibleUnits: [MeasureUnit] {
        let candidates = [basis.unit] + MeasureUnit.allCases.filter { $0 != basis.unit && $0 != .slice }
        return candidates.filter { unit in
            let fills: [SpoonCalibration.Fill] = unit.needsCalibration ? SpoonCalibration.Fill.allCases : [.level]
            return fills.contains { fill in
                if case .success = QuantityResolver.resolve(EnteredQuantity(1, unit, fill: fill), for: self) { return true }
                return false
            }
        }
    }

    /// Unit the answer to a question should be given in. Someone who said "500 мл" is not asked for grams.
    public func answerUnit(for fact: MissingFact, entered: MeasureUnit? = nil) -> MeasureUnit {
        switch fact {
        case .piecesPerPackage: .piece
        case .pieceWeight, .cookedYield, .density: .gram
        case .amount: basis.unit
        case .packageNetContent, .batchYield, .servingSize:
            if let entered, entered == .milliliter || entered == .gram { entered } else { contentUnit }
        case .spoonCalibration: contentUnit
        }
    }

    private var contentUnit: MeasureUnit { basis.unit == .milliliter ? .milliliter : .gram }

    /// Copy with one fact supplied by the person, in `answerUnit`. Returns `nil` for an unusable value.
    public func answering(_ fact: MissingFact, with value: Rational, entered: MeasureUnit? = nil) -> FoodSnapshot? {
        guard value.isPositive else { return nil }
        var copy = self
        let usesVolume = answerUnit(for: fact, entered: entered) == .milliliter
        switch fact {
        case .amount:
            return nil
        case .packageNetContent, .batchYield:
            if usesVolume { copy.packaging.netVolume = value } else { copy.packaging.netWeight = value }
        case .piecesPerPackage:
            copy.packaging.pieces = value
        case .pieceWeight:
            copy.packaging.pieceWeight = value
        case .servingSize:
            copy.packaging.servingSize = Measure(value, usesVolume ? .milliliter : .gram)
        case .density:
            copy.density = value
        case .cookedYield:
            copy.cookedYield = value
        case .spoonCalibration(let unit, let fill):
            copy.calibrations.removeAll { $0.unit == unit && $0.fill == fill }
            copy.calibrations.append(SpoonCalibration(
                unit: unit, fill: fill, equals: Measure(value, usesVolume ? .milliliter : .gram), origin: .weighedByUser
            ))
        }
        copy.id = StableID.make("answered-food", id.uuidString, "\(fact)", value.canonicalText)
        return copy
    }

    /// The same from words such as "300 г", which carry their own unit. `nil` when they cannot be this fact: nobody says
    /// how many pieces a pack holds in grams.
    public func answering(_ fact: MissingFact, with quantity: EnteredQuantity) -> FoodSnapshot? {
        let value = quantity.value * quantity.fraction, isVolume = quantity.unit == .milliliter
        let isWeight = quantity.unit == .gram
        switch fact {
        case .amount: return nil
        case .piecesPerPackage:
            return [.piece, .slice, .serving].contains(quantity.unit) && value.isWhole ? answering(fact, with: value) : nil
        case .pieceWeight: return isWeight ? answering(fact, with: value) : nil
        // Asked for one millilitre and for one raw gram. "515 г" is the weight of all of it.
        case .density, .cookedYield: return isWeight && value <= 10 ? answering(fact, with: value) : nil
        case .packageNetContent, .batchYield, .servingSize, .spoonCalibration:
            guard isWeight || isVolume, value.isPositive else { return nil }
            var copy = answering(fact, with: value, entered: quantity.unit)
            let measure = Measure(value, quantity.unit)
            if fact == .servingSize { copy?.packaging.servingSize = measure }
            if case .spoonCalibration = fact, let last = copy?.calibrations.indices.last { copy?.calibrations[last].equals = measure }
            return copy
        }
    }
}

extension MealComponent {
    /// What can be taken for granted about an amount. It no longer holds when somebody states one. The rest is about the food.
    public static let assumptionsAboutAmount = Set(
        [ProposedItem.Assumption.unit, .total, .usualAmount].map(\.rawValue) + [ItemResolver.approximate]
            + [DishAssumption.typicalPortion, .splitOfPrintedWeight, .volumeAsWeight, .ediblePartOfWhole].map(\.rawValue)
    )
}
