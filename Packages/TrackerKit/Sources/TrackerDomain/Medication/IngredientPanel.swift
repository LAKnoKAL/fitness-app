/// One printed amount: "25 µg", "1000 IU" or "125 % DV".
public struct StatedAmount: Sendable, Hashable, Codable {
    public var value: Rational
    public var unit: NutrientUnit
    /// Reference table behind a percentage. Without it the percentage cannot be converted.
    public var reference: LabelJurisdiction?
    /// What a weight of beta-carotene stands for. Without it the weight cannot be converted.
    public var carotene: CaroteneWeight?

    public init(
        _ value: Rational, _ unit: NutrientUnit, reference: LabelJurisdiction? = nil, carotene: CaroteneWeight? = nil
    ) {
        self.value = value
        self.unit = unit
        self.reference = reference
        self.carotene = carotene
    }
}

public struct IngredientLine: Sendable, Hashable, Codable {
    public var nutrient: NutrientID
    public var amount: StatedAmount
    /// The same dose in another unit, as in "25 µg (1000 IU)". It is never added to `amount`.
    public var restated: StatedAmount?
    /// `.compound` when the weight includes the carrier (magnesium glycinate 1000 mg), `.elemental` when it is
    /// the mineral itself. For vitamins A and E the form decides what an IU is worth.
    public var form: NutrientForm?
    public var qualifier: NutrientAmount.Qualifier
    /// Wording on the package, for the review screen.
    public var visibleText: String?

    public init(
        _ nutrient: NutrientID, _ amount: StatedAmount, restated: StatedAmount? = nil, form: NutrientForm? = nil,
        qualifier: NutrientAmount.Qualifier = .equals, visibleText: String? = nil
    ) {
        self.nutrient = nutrient
        self.amount = amount
        self.restated = restated
        self.form = form
        self.qualifier = qualifier
        self.visibleText = visibleText
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nutrient = try container.decode(NutrientID.self, forKey: .nutrient)
        amount = try container.decode(StatedAmount.self, forKey: .amount)
        restated = try container.decodeIfPresent(StatedAmount.self, forKey: .restated)
        form = try container.decodeIfPresent(NutrientForm.self, forKey: .form)
        qualifier = try container.decodeIfPresent(NutrientAmount.Qualifier.self, forKey: .qualifier) ?? .equals
        visibleText = try container.decodeIfPresent(String.self, forKey: .visibleText)
    }
}

extension IngredientLine {
    /// Some labels name a nutrient without an amount. A percentage without a reference table is the one statement that
    /// is always unknown, so it stands for "not stated" and never counts as zero.
    public static func unstated(_ nutrient: NutrientID, visibleText: String? = nil) -> IngredientLine {
        IngredientLine(nutrient, StatedAmount(0, .percentDV), visibleText: visibleText)
    }

    public var isUnstated: Bool { amount == StatedAmount(0, .percentDV) && restated == nil }

    fileprivate var statements: [StatedAmount] { [amount, restated].compactMap { $0 } }

    /// A weight of a mineral, and nobody said whether it is the element or a compound such as magnesium glycinate.
    fileprivate var lacksMineralForm: Bool {
        form == nil && NutrientID.minerals.contains(nutrient)
            && statements.contains { $0.unit.micrograms != nil && !$0.value.isNegative }
    }

    /// Food labels are stored as salt, so sodium from an effervescent tablet joins them there.
    fileprivate var countedNutrient: NutrientID { nutrient == .sodiumOnLabel ? .salt : nutrient }

    fileprivate var countingSodiumAsSalt: IngredientLine {
        guard nutrient == .sodiumOnLabel else { return self }
        var line = self
        line.nutrient = .salt
        if amount.unit != .percentDV { line.amount.value *= NutrientID.saltPerSodium }
        if let restated, restated.unit != .percentDV { line.restated?.value *= NutrientID.saltPerSodium }
        return line
    }
}

/// What a label line amounts to in the nutrient's canonical unit.
public enum LabelAmount: Sendable, Hashable {
    case known(NutrientAmount)
    /// On the label, but not in a form that can be converted without guessing.
    case unknown(UnitConversion.Reason)
}

/// Something the person should look at before saving a panel.
public enum PanelIssue: Sendable, Hashable {
    case servingSizeMissing
    case negativeAmount(NutrientID)
    case notConvertible(NutrientID, UnitConversion.Reason)
    /// "25 µg (2000 IU)": the two statements of one dose disagree.
    case statementsDisagree(NutrientID)
    /// The weight of a mineral counts as the element, although the label may mean the compound.
    case mineralFormMissing(NutrientID)
    /// Several lines name the same nutrient, and they are not one dose written in two units. They may be parts, a
    /// total with one of its parts, or one row in two languages. Only the largest counts, as a lower bound, until
    /// the person merges them.
    case repeatedNutrient(NutrientID)
}

/// "Supplement facts" for one serving. A nutrient that is not listed is not claimed by the label.
public struct IngredientPanel: Sendable, Hashable, Codable {
    /// Counted units in one serving: 2 for "serving size: 2 capsules".
    public var servingUnits: Rational
    public var lines: [IngredientLine]

    public init(servingUnits: Rational, lines: [IngredientLine]) {
        self.servingUnits = servingUnits
        self.lines = lines
    }

    /// Draft for the review form from a scanned label. A nutrient printed in two units becomes one line.
    public init(servingUnits: Rational, facts: [LabelFact], reference: LabelJurisdiction? = nil) {
        self.init(servingUnits: servingUnits, lines: [])
        for fact in facts {
            guard let value = fact.value else { continue }
            let amount = StatedAmount(value, fact.unit, reference: fact.unit == .percentDV ? reference : nil)
            if let index = lines.firstIndex(where: {
                $0.nutrient == fact.nutrient && $0.restated == nil && $0.amount.unit != fact.unit
                    // Retinol and beta-carotene are two sources, and a compound weighs more than its element. Neither pair is
                    // one amount written twice.
                    && ($0.form == nil || fact.form == nil || $0.form == fact.form)
                    && ($0.form == .compound) == (fact.form == .compound)
            }) {
                lines[index].restated = amount
                lines[index].form = lines[index].form ?? fact.form
            } else {
                lines.append(IngredientLine(
                    fact.nutrient, amount, form: fact.form, qualifier: fact.qualifier, visibleText: fact.visibleText
                ))
            }
        }
    }

    /// The same panel with what a picture of another side of the package adds. Lines that are here may be checked
    /// already, so only those without an amount are replaced.
    ///
    /// `nil` when the two are written for different numbers of units. Side by side their amounts would be wrong, and
    /// converted ones could not be compared with the label any more.
    public func completed(by other: IngredientPanel) -> IngredientPanel? {
        if servingUnits.isPositive, other.servingUnits.isPositive, servingUnits != other.servingUnits { return nil }
        var panel = self
        if !panel.servingUnits.isPositive { panel.servingUnits = other.servingUnits }
        let known = Set(lines.filter { !$0.isUnstated }.map(\.nutrient)), listed = Set(lines.map(\.nutrient))
        let added = other.lines.filter { !known.contains($0.nutrient) && (!$0.isUnstated || !listed.contains($0.nutrient)) }
        panel.lines.removeAll { line in line.isUnstated && added.contains { $0.nutrient == line.nutrient } }
        panel.lines += added
        return panel
    }

    /// Amounts for the units actually taken, one entry per listed nutrient. Fish oil, omega-3, EPA and DHA stay
    /// four separate entries, because each of them contains the next.
    /// `nil` when the serving size is unusable, which makes the whole panel unknown.
    public func contribution(units: Rational) -> [NutrientID: LabelAmount]? {
        guard servingUnits.isPositive else { return nil }
        let factor = units / servingUnits
        return amountsPerServing.mapValues { amount in
            guard case .known(var known) = amount else { return amount }
            known.value *= factor
            return .known(known)
        }
    }

    public var amountsPerServing: [NutrientID: LabelAmount] {
        Dictionary(grouping: lines, by: \.countedNutrient).mapValues { Self.combine($0).amount }
    }

    public var issues: [PanelIssue] {
        var found: [PanelIssue] = servingUnits.isPositive ? [] : [.servingSizeMissing]
        for line in lines {
            if line.statements.contains(where: \.value.isNegative) {
                found.append(.negativeAmount(line.nutrient))
                continue
            }
            let values = line.statements.compactMap { Self.convert($0, line).value }
            if values.count == 2, !Self.agree(values[0], values[1]) { found.append(.statementsDisagree(line.nutrient)) }
        }
        var seen: Set<NutrientID> = []
        for nutrient in lines.map(\.countedNutrient) where seen.insert(nutrient).inserted {
            let own = lines.filter { $0.countedNutrient == nutrient }, combined = Self.combine(own)
            if case .unknown(let reason) = combined.amount { found.append(.notConvertible(nutrient, reason)) }
            if combined.isAmbiguous { found.append(.repeatedNutrient(nutrient)) }
            if own.contains(where: \.lacksMineralForm) { found.append(.mineralFormMissing(nutrient)) }
        }
        return found
    }

    // MARK: Reading lines

    /// One nutrient on one label is one dose, however many lines repeat it.
    private static func combine(_ lines: [IngredientLine]) -> (amount: LabelAmount, isAmbiguous: Bool) {
        let read = lines.map { read($0.countingSodiumAsSalt) }
        var known: [NutrientAmount] = [], wordings: [String] = []
        for (line, amount) in zip(lines, read) {
            guard case .known(let value) = amount else { continue }
            known.append(value)
            wordings += line.statements.map { line.nutrient.rawValue + $0.unit.rawValue }
        }
        guard var largest = known.max(by: { $0.value < $1.value }) else {
            // Every line failed; the first reason is the one next to the main statement.
            return (read.first ?? .unknown(.wrongDimension), false)
        }
        // "25 µg" and "1000 IU" are one dose in two wordings. Two lines in the same unit are something else, even
        // when the numbers happen to be equal.
        let isOneDose = Set(wordings).count == wordings.count && known.allSatisfy { agree($0.value, largest.value) }
        let isAmbiguous = known.count > 1 && !isOneDose
        // "Magnesium glycinate 1000 mg, of which magnesium 140 mg" is settled by the elemental line. Any other
        // unreadable line may be a further source.
        let hasOpenLine = read.contains { amount in
            if case .unknown(let reason) = amount { return reason != .compoundWeight }
            return false
        }
        if isAmbiguous || hasOpenLine { largest.isPartial = true }
        return (.known(largest), isAmbiguous)
    }

    private static func read(_ line: IngredientLine) -> LabelAmount {
        // A printed weight or kcal beats anything converted, and a percentage is rounded.
        func rank(_ unit: NutrientUnit) -> Int {
            switch unit {
            case .kcal, .g, .mg, .ug: 0
            case .kJ, .iu: 1
            case .percentDV: 2
            }
        }
        let statements = line.statements.filter { !$0.value.isNegative }.sorted { rank($0.unit) < rank($1.unit) }
        for statement in statements {
            guard let value = convert(statement, line).value else { continue }
            let isRounded = statement.unit == .percentDV && line.qualifier == .equals
            return .known(NutrientAmount(value, qualifier: isRounded ? .approximate : line.qualifier))
        }
        if case .notConvertible(let reason) = convert(line.amount, line) { return .unknown(reason) }
        return .unknown(.wrongDimension)
    }

    private static func convert(_ statement: StatedAmount, _ line: IngredientLine) -> UnitConversion {
        guard statement.unit == .percentDV else {
            return UnitConverter.convert(
                statement.value, from: statement.unit, for: line.nutrient, form: line.form, carotene: statement.carotene
            )
        }
        // A percentage always refers to the nutrient itself, even next to a compound weight.
        guard let jurisdiction = statement.reference,
              let amount = NutrientReference.amount(percent: statement.value, of: line.nutrient, in: jurisdiction)
        else { return .notConvertible(.referenceRequired) }
        return .converted(amount)
    }

    /// Label rounding tolerance for two statements of one dose.
    private static func agree(_ a: Rational, _ b: Rational) -> Bool { (a - b).magnitude <= max(a, b) * "0.1" }
}
