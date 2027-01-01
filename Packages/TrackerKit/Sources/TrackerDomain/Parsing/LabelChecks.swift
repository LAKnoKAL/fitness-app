/// Separates values that can be trusted from values that text recognition probably got wrong.
struct LabelPanelCheck {
    private(set) var panel: PrintedPanel
    private(set) var unreadable: [UnreadableField] = []

    init(_ panel: PrintedPanel) {
        self.panel = panel
        checkNumbers()
        checkUnits()
        checkLimits()
        checkEnergyUnits()
        checkSeparators()
        checkRows()
    }

    private mutating func reject(
        _ isWrong: (PrintedFact) -> Bool, _ reason: UnreadableField.Reason, suggestion: (PrintedFact) -> Rational? = { _ in nil }
    ) {
        for printed in panel.facts where isWrong(printed) {
            unreadable.append(UnreadableField(
                field: .nutrient(printed.fact.nutrient, basis: panel.basis),
                evidence: LabelEvidence(imageID: panel.imageID, text: printed.fact.visibleText ?? printed.written),
                reason: printed.problem ?? reason, suggestion: suggestion(printed),
                unit: printed.hasUnit || reason == .unitReadAsDigit ? printed.fact.unit : nil
            ))
        }
        panel.facts.removeAll(where: isWrong)
    }

    private mutating func checkNumbers() {
        reject({ $0.problem != nil || $0.fact.value == nil }, .letterInNumber, suggestion: \.suggestion)
    }

    /// One value without a unit among others that have one. The "g" was read as the last digit of "5,29", or the end of the
    /// number is lost together with it.
    private mutating func checkUnits() {
        let withUnit = panel.facts.filter(\.hasUnit).count
        guard withUnit * 2 > panel.facts.count else { return }
        let decimals = panel.facts.filter { $0.hasUnit && $0.fact.nutrient != .salt }.map(\.decimals).max() ?? 0
        func withoutLastDigit(_ printed: PrintedFact) -> Rational? {
            let rest = printed.written.dropLast()
            let looksLikeUnit = printed.written.hasSuffix("9") || (printed.written.hasSuffix("8") && printed.decimals > decimals)
            return looksLikeUnit && rest.last?.isNumber == true ? Rational(canonical: String(rest).replacing(",", with: ".")) : nil
        }
        reject({ !$0.hasUnit && withoutLastDigit($0) != nil }, .unitReadAsDigit, suggestion: withoutLastDigit)
        reject({ !$0.hasUnit }, .missingUnit)
    }

    // MARK: Limits

    private mutating func checkLimits() {
        guard let basis = panel.basis, basis.unit.isWeightOrVolume else { return }
        // Syrup is denser than water, so 100 ml can hold more than 100 g.
        let weight = basis.unit == .gram ? basis.amount : basis.amount * "1.5"
        // Pure fat has 9 kcal per gram. Labels round it up to 900 kcal and 3700 kJ.
        let energy = weight * "9.2"
        reject({ printed in
            guard let value = printed.fact.value else { return false }
            switch printed.fact.unit {
            case .kcal: return value > energy
            case .kJ: return value > energy * UnitConverter.kilojoulesPerKilocalorie
            case .g, .mg, .ug: return (printed.fact.unit.micrograms ?? 0) * value / 1_000_000 > weight
            case .iu, .percentDV: return false
            }
        }, .exceedsBasis)
    }

    /// More saturated fat than fat, and macronutrients that do not make the stated energy: on a creased pack the values have
    /// moved to the next row. All of them are asked for, because the ones that look possible have moved as well.
    private mutating func checkRows() {
        guard let basis = panel.basis, [(NutrientID.saturatedFat, NutrientID.fat), (.sugars, .carbohydrate)].contains(where: { part, whole in
            guard let some = value(part, .g), let all = value(whole, .g) else { return false }
            return some > all * "1.1" + "0.1"
        }) else { return }
        let stated = value(.energy, .kcal) ?? value(.energy, .kJ).map { $0 / UnitConverter.kilojoulesPerKilocalorie }
        if let stated, let estimate = estimate(panel.facts.map(\.fact), basis), !EnergyResolver.isMaterial(stated, estimate, basis: basis) { return }
        reject({ $0.fact.unit == .g }, .missingValue)
    }

    // MARK: Energy

    private func value(_ nutrient: NutrientID, _ unit: NutrientUnit) -> Rational? {
        panel.facts.first { $0.states(nutrient, unit) }?.fact.value
    }

    private func estimate(_ facts: [LabelFact], _ basis: Measure) -> Rational? {
        let label = LabelNormalizer.normalize(facts, basis: basis, convention: panel.convention, allowMacroEnergy: false)
        return EnergyResolver.macroEstimate(label.nutrients, convention: label.convention)
    }

    /// When kcal and kJ disagree, the other values usually support only one of them.
    private mutating func checkEnergyUnits() {
        guard let basis = panel.basis, let kilocalories = value(.energy, .kcal), let kilojoules = value(.energy, .kJ),
              let estimate = estimate(panel.facts.map(\.fact), basis) else { return }
        let converted = kilojoules / UnitConverter.kilojoulesPerKilocalorie
        let isOff = { (value: Rational) in EnergyResolver.isMaterial(value, estimate, basis: basis) }
        guard EnergyResolver.isMaterial(kilocalories, converted, basis: basis),
              isOff(kilocalories) != isOff(converted) else { return }
        let wrong: NutrientUnit = isOff(kilocalories) ? .kcal : .kJ
        let other = wrong == .kcal ? converted : kilocalories * UnitConverter.kilojoulesPerKilocalorie
        reject({ $0.fact.nutrient == .energy && $0.fact.unit == wrong }, .contradictsEnergy) { _ in other.rounded(places: 0) }
    }

    /// "52 g" where every other row has a decimal: the comma is lost if only 5.2 agrees with the stated energy, or if a part
    /// would weigh more than the whole.
    private mutating func checkSeparators() {
        guard let basis = panel.basis else { return }
        let withDecimals = panel.facts.filter { $0.decimals > 0 }.count
        for (part, whole) in [(NutrientID.saturatedFat, NutrientID.fat), (.sugars, .carbohydrate)] {
            guard withDecimals > 1, let all = value(whole, .g), let some = value(part, .g), some > all, some / 10 <= all else { continue }
            reject({ $0.fact.nutrient == part && $0.decimals == 0 }, .missingSeparator) { $0.fact.value.map { $0 / 10 } }
        }
        let suspects = panel.facts.filter { printed in
            printed.decimals == 0 && printed.fact.value.map { $0 >= 10 } == true
                && (NutrientID.macros + [.fiber]).contains(printed.fact.nutrient)
        }
        let stated = value(.energy, .kcal) ?? value(.energy, .kJ).map { $0 / UnitConverter.kilojoulesPerKilocalorie }
        guard withDecimals > 1, let stated, let estimate = estimate(panel.facts.map(\.fact), basis),
              EnergyResolver.isMaterial(stated, estimate, basis: basis) else { return }
        let explaining = suspects.filter { suspect in
            let corrected = panel.facts.map(\.fact).map { fact in
                var fact = fact
                if fact.nutrient == suspect.fact.nutrient { fact.value = fact.value.map { $0 / 10 } }
                return fact
            }
            return self.estimate(corrected, basis).map { !EnergyResolver.isMaterial(stated, $0, basis: basis) } == true
        }
        guard explaining.count == 1 else { return }
        reject({ $0.fact.nutrient == explaining[0].fact.nutrient }, .missingSeparator) { $0.fact.value.map { $0 / 10 } }
    }
}

/// Two columns of one table state the same food twice, so 5.8 g per 100 g and 17 g per 30 g cannot both be right.
struct LabelColumnCheck {
    private(set) var panels: [PrintedPanel]
    private(set) var unreadable: [UnreadableField] = []

    init(_ panels: [PrintedPanel]) {
        self.panels = panels
        for first in panels.indices {
            for second in panels.indices.dropFirst(first + 1) { compare(first, second) }
        }
    }

    private mutating func compare(_ first: Int, _ second: Int) {
        guard let one = panels[first].basis, let other = panels[second].basis, one.unit == other.unit, one.unit.isWeightOrVolume,
              panels[first].state == panels[second].state, let factor = other.amount.divided(by: one.amount) else { return }
        func agree(_ a: Rational?, _ one: PrintedFact, _ b: Rational?, _ other: PrintedFact) -> Bool {
            guard let a, let b else { return false }
            return Self.agree(a, one.decimals, b, other.decimals, factor)
        }
        var agreeing = 0
        var suspects: [(PrintedFact, PrintedFact)] = []
        for a in panels[first].facts where a.fact.qualifier == .equals {
            guard let b = panels[second].facts.first(where: { $0.states(a.fact.nutrient, a.fact.unit) }), b.fact.qualifier == .equals
            else { continue }
            if agree(a.fact.value, a, b.fact.value, b) { agreeing += 1 } else { suspects.append((a, b)) }
        }
        // When most rows disagree, the columns describe different things, for example cereal with and without milk.
        guard agreeing >= 3, agreeing > 2 * suspects.count else { return }
        for (a, b) in suspects {
            let repairedFirst = repairs(a).filter { agree($0, a, b.fact.value, b) }
            let repairedSecond = repairs(b).filter { agree(a.fact.value, a, $0, b) }
            // If one side makes sense without a typical misreading of a digit, only that side is wrong.
            if repairedSecond.isEmpty || !repairedFirst.isEmpty { reject(a, in: first, suggestion: repairedFirst.first) }
            if repairedFirst.isEmpty || !repairedSecond.isEmpty { reject(b, in: second, suggestion: repairedSecond.first) }
        }
    }

    /// What the number says when a comma was lost or a "g" became a digit.
    private func repairs(_ printed: PrintedFact) -> [Rational] {
        guard let value = printed.fact.value else { return [] }
        let withoutLast = Rational(canonical: String(printed.written.dropLast()).replacing(",", with: "."))
        return [value / 10, value / 100, withoutLast].compactMap { $0 }
    }

    /// Both values are rounded, and a label may round the smaller column more coarsely.
    private static func agree(_ a: Rational, _ decimalsOfA: Int, _ b: Rational, _ decimalsOfB: Int, _ factor: Rational) -> Bool {
        func step(_ decimals: Int) -> Rational { (0..<decimals).reduce(1) { step, _ in step / 10 } }
        let expected = a * factor
        return (expected - b).magnitude <= step(decimalsOfA) * factor + step(decimalsOfB) + expected * "0.05"
    }

    private mutating func reject(_ printed: PrintedFact, in panel: Int, suggestion: Rational?) {
        unreadable.append(UnreadableField(
            field: .nutrient(printed.fact.nutrient, basis: panels[panel].basis),
            evidence: LabelEvidence(imageID: panels[panel].imageID, text: printed.fact.visibleText ?? printed.written),
            reason: .contradictsColumn, suggestion: suggestion, unit: printed.fact.unit
        ))
        panels[panel].facts.removeAll { $0.fact == printed.fact }
    }
}
