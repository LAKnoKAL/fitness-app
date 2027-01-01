import Foundation
import TrackerDomain

/// Turns exact domain values into text for the current language and units. Rounding happens here and nowhere else.
struct Display: Equatable {
    let preferences: Preferences

    private var style: NumberStyle { preferences.numberStyle }
    private var calendar: ReportingCalendar { preferences.calendar }
    static let unknown = "—"
    private static let gramsPerOunce: Rational = "28.349523125"
    private static let kilogramsPerPound: Rational = "0.45359237"
    private static let millilitersPerFluidOunce: Rational = "29.5735295625"

    // MARK: Assumptions

    /// Estimates and the reader of sentences store a key, people and assistants their own words.
    func assumption(_ stored: String) -> String {
        if let known = DishAssumption(rawValue: stored) { return tr("order.assumption.\(known.rawValue)") }
        if let known = ProposedItem.Assumption(rawValue: stored) { return tr("meal.assumed.\(known.rawValue)") }
        // "Десь 200 г" is marked with a key of its own.
        if stored == "approximate" { return tr("meal.assumed.approximate") }
        return stored
    }

    /// "Припущення: олія для смаження, кількість соусу", or `nil` when there are none. That a food is a generic one
    /// stands next to its name already, as its source.
    func assumptions(of component: MealComponent) -> String? {
        let shown = component.assumptions.filter { $0 != ProposedItem.Assumption.genericFood.rawValue }
        return shown.isEmpty ? nil : tr("order.assumed", shown.map(assumption).joined(separator: ", "))
    }

    // MARK: Energy and nutrients

    var energyUnit: String { tr(preferences.energyUnit == .kcal ? "common.unit.kcal" : "common.unit.kJ") }

    func energyValue(_ kilocalories: Rational) -> Rational {
        preferences.energyUnit == .kcal ? kilocalories : kilocalories * UnitConverter.kilojoulesPerKilocalorie
    }

    /// "1 260 ккал", or a dash when unknown.
    func energy(_ kilocalories: Rational?, unit: Bool = true, signed: Bool = false) -> String {
        guard let kilocalories else { return Self.unknown }
        let number = style.string(energyValue(kilocalories), places: 0, alwaysShowSign: signed)
        return unit ? number + "\u{00A0}" + energyUnit : number
    }

    func nutrient(_ id: NutrientID, _ value: Rational?, unit: Bool = true, signed: Bool = false) -> String {
        if id == .energy { return energy(value, unit: unit, signed: signed) }
        guard let value else { return Self.unknown }
        let number = style.string(value, places: id.definition.displayPlaces, trimmingZeros: true, alwaysShowSign: signed)
        return unit ? number + "\u{00A0}" + tr("common.unit.\(id.definition.unit.rawValue)") : number
    }

    /// What is known about milk, for somebody who avoids it. `nil` when there is nothing to say. `isLabel` is a pack in
    /// the hand, where a missing list of ingredients is worth a word too.
    func dairyNote(_ food: FoodSnapshot, isLabel: Bool = false) -> String? {
        let diet = preferences.diet
        guard diet.isLactoseIntolerant || diet.hasMilkAllergy else { return nil }
        switch food.dairy {
        case .explicit: return tr("dairy.note.explicit")
        case .possible: return tr("dairy.note.possible")
        case .lactoseFree: return diet.hasMilkAllergy ? tr("dairy.note.lactoseFree") : nil
        case .notListed: return isLabel ? tr("dairy.note.notListed") : nil
        case .unknown: return isLabel ? tr("dairy.note.unknown") : nil
        }
    }

    /// Calories of one food. What was judged from a picture or a menu, or worked out from the macros, is rounded to tens,
    /// so that it does not look weighed or printed.
    func energy(of component: MealComponent) -> String {
        guard let energy = component.contribution?[.energy]?.value else { return Self.unknown }
        // A scoop or a spoon is never exactly full, whoever measured it.
        let isJudged = component.portion.evidence.source == .visualEstimate || component.food.source.kind == .estimate
            || component.portion.resolved?.isEstimate == true || component.food.energyOrigin == .estimatedFromMacros
        guard isJudged || component.contributionRange != nil else { return self.energy(energy) }
        return "≈\u{00A0}" + style.string((energyValue(energy) / 10).rounded(places: 0) * 10) + "\u{00A0}" + energyUnit
    }

    /// Adds "≥" when part of the total is unknown, so a subtotal never looks complete.
    func total(_ id: NutrientID, _ total: NutrientTotal, share: Rational = 1, unit: Bool = true) -> String {
        guard let known = total.knownValue else { return Self.unknown }
        return (total.coverage == .partial ? "≥\u{00A0}" : "") + nutrient(id, known * share, unit: unit)
    }

    /// One stated amount with what the label says about it: "<\u{00A0}0,5 г", "≈\u{00A0}12 г".
    func amount(_ id: NutrientID, _ amount: NutrientAmount?) -> String {
        guard let amount else { return Self.unknown }
        let sign = switch amount.qualifier {
        case .equals: amount.isPartial ? "≥\u{00A0}" : ""
        case .lessThan: "<\u{00A0}"
        case .approximate: "≈\u{00A0}"
        }
        return sign + nutrient(id, amount.value)
    }

    func name(_ id: NutrientID) -> String { id.customName ?? tr("nutrient.\(id.rawValue)") }

    // MARK: Amounts

    func number(_ value: Rational, places: Int = 0, trimmingZeros: Bool = false) -> String {
        style.string(value, places: places, trimmingZeros: trimmingZeros)
    }

    func count(_ value: Int) -> String { style.string(Rational(value)) }

    func percent(_ ratio: Rational?) -> String {
        ratio.map { style.string($0 * 100) + Self.percentSign } ?? Self.unknown
    }

    /// "95 %" in Ukrainian and "95%" in English.
    static var percentSign: String { Localizer.language == .english ? "%" : "\u{00A0}%" }

    /// Part of a whole in words when it is all of it: "усе", "½".
    func share(_ value: Rational) -> String { value == 1 ? tr("batch.all") : fraction(value) }

    /// Common fractions read better as fractions: "½", "⅔".
    func fraction(_ value: Rational) -> String {
        let glyphs: [Rational: String] = [
            Rational(1, 2): "½", Rational(1, 3): "⅓", Rational(2, 3): "⅔", Rational(1, 4): "¼", Rational(3, 4): "¾",
        ]
        return glyphs[value] ?? style.string(value, places: 2, trimmingZeros: true)
    }

    /// How much of the stored unit one shown unit holds: 28.35 g for an ounce, 1 while metric units are chosen.
    func size(of unit: MeasureUnit) -> Rational {
        switch (unit, preferences.massUnit) {
        case (.gram, .imperial): Self.gramsPerOunce
        case (.milliliter, .imperial): Self.millilitersPerFluidOunce
        default: 1
        }
    }

    func unitName(_ unit: MeasureUnit) -> String {
        switch (unit, preferences.massUnit) {
        case (.gram, .imperial): tr("common.unit.oz")
        case (.milliliter, .imperial): tr("common.unit.floz")
        default: tr("measure.short.\(unit.rawValue)")
        }
    }

    func measure(_ amount: Rational, _ unit: MeasureUnit) -> String {
        switch (unit, preferences.massUnit) {
        case (.gram, .imperial):
            style.string(amount / Self.gramsPerOunce, places: 1, trimmingZeros: true) + "\u{00A0}" + tr("common.unit.oz")
        case (.milliliter, .imperial):
            style.string(amount / Self.millilitersPerFluidOunce, places: 1, trimmingZeros: true)
                + "\u{00A0}" + tr("common.unit.floz")
        case (.gram, _), (.milliliter, _):
            style.string(amount, places: 1, trimmingZeros: true) + "\u{00A0}" + tr("common.unit.\(unit.rawValue)")
        default:
            fraction(amount) + "\u{00A0}" + tr("measure.short.\(unit.rawValue)")
        }
    }

    /// What the person entered: "200 г", "½ порції".
    func quantity(_ entered: EnteredQuantity) -> String { measure(entered.value * entered.fraction, entered.unit) }

    /// "300 г", or "300 г − 100 г" when some of it was not eaten.
    func portion(_ component: MealComponent) -> String {
        switch component.portion.problem {
        case .missing(.amount)?, .notPositive?: return tr("common.amountUnknown")
        // "2 шт" stays "2 шт" while nobody knows yet what one weighs.
        default: break
        }
        let amounts = [component.portion.entered] + component.portion.deductions.map(\.quantity)
        return amounts.map(quantity).joined(separator: " − ")
    }

    func bodyWeight(_ kilograms: Rational?, unit: Bool = true) -> String {
        guard let kilograms else { return Self.unknown }
        let isMetric = preferences.massUnit == .metric
        let number = style.string(isMetric ? kilograms : kilograms / Self.kilogramsPerPound, places: 1)
        return unit ? number + "\u{00A0}" + tr(isMetric ? "common.unit.kg" : "common.unit.lb") : number
    }

    // MARK: Dates

    func time(_ instant: Date) -> String { calendar.localTime(of: instant).text }

    /// "Київ" for Europe/Kyiv. A zone that belongs to no city, such as GMT or Etc/GMT+3, and one this phone does not know
    /// keep their technical name.
    func zone(_ id: String) -> String {
        id.contains("/") && !id.hasPrefix("Etc/") && TimeZone(identifier: id) != nil ? city(id) : id
    }

    /// What was eaten, or the name of the meal when nothing was, as in "no breakfast today".
    static func name(of meal: MealEntry) -> String { meal.displayName.isEmpty ? tr("meal.\(meal.slot.rawValue)") : meal.displayName }

    /// "Сьогодні", "Вчора" or "Пн, 21 грудня".
    func dayTitle(_ day: LocalDate, today: LocalDate) -> String {
        switch today.days(until: day) {
        case 0: tr("common.today")
        case -1: tr("common.yesterday")
        case 1: tr("common.tomorrow")
        default: dayText(day, weekday: true, year: day.year != today.year).capitalizedFirst
        }
    }

    /// The number of the day stays on one line with its month.
    func dayText(_ day: LocalDate, weekday: Bool = false, year: Bool = false) -> String {
        format(day, (weekday ? "EEE" : "") + "dMMMM" + (year ? "yyyy" : ""))
            .replacing(/(\d) (\p{L})/) { "\($0.1)\u{00A0}\($0.2)" }
    }

    func monthTitle(_ day: LocalDate) -> String { format(day, "LLLLyyyy").capitalizedFirst }
    func weekdayName(_ weekday: Weekday) -> String { format(LocalDate(iso: "2024-01-01")!.adding(days: weekday.rawValue - 1), "EEEE") }
    func weekdayShort(_ weekday: Weekday) -> String { format(LocalDate(iso: "2024-01-01")!.adding(days: weekday.rawValue - 1), "EE") }

    func rangeTitle(_ range: DayRange) -> String {
        range.count == 1 ? dayText(range.start) : dayText(range.start) + " – " + dayText(range.last)
    }

    private func format(_ day: LocalDate, _ template: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Localizer.locale
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: Date(timeIntervalSince1970: Double(day.dayNumber) * 86_400 + 43_200))
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
