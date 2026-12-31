import Foundation

/// A record type that recognises values which decode but cannot be true.
///
/// Only values that would break or falsify a later calculation are rejected. Odd but harmless ones pass,
/// because refusing them would lose part of someone's own backup.
protocol PlausibilityChecked: DiaryRecord {
    /// First field with an impossible value, named as in the payload.
    var impossibleField: String? { get }
}

extension MealEntry: PlausibilityChecked {
    var impossibleField: String? {
        if !instant.isPlausible { return "instant" }
        if confirmedAt?.isPlausible == false { return "confirmedAt" }
        return components.impossibleField
    }
}

extension FoodItem: PlausibilityChecked {
    var impossibleField: String? { snapshot.impossibleField }
}

extension Recipe: PlausibilityChecked {
    var impossibleField: String? { ingredients.impossibleField }
}

extension Batch: PlausibilityChecked {
    var impossibleField: String? {
        if !createdAt.isPlausible { return "createdAt" }
        let areDiscardsPossible = discards.allSatisfy { $0.fraction.isPositive && $0.instant.isPlausible }
        if !areDiscardsPossible || discards.map(\.fraction).sum() > 1 { return "discards" }
        return ingredients.impossibleField
    }
}

extension DayReview: PlausibilityChecked {
    var impossibleField: String? { id == Self.id(for: date) ? nil : "id" }
}

extension FoodHabit: PlausibilityChecked {
    var impossibleField: String? { id == Self.id(forPhrase: phrase) ? food.impossibleField : "id" }
}

extension WeightEntry: PlausibilityChecked {
    var impossibleField: String? {
        if !instant.isPlausible { return "instant" }
        return kilograms.isPositive && kilograms < 1000 ? nil : "kilograms"
    }
}

extension GoalRevision: PlausibilityChecked {
    var impossibleField: String? {
        if !createdAt.isPlausible { return "createdAt" }
        return target?.isPossible == false ? "target" : nil
    }
}

extension GoalOverride: PlausibilityChecked {
    var impossibleField: String? {
        if id != Self.id(metric: metric, period: period, start: start) { return "id" }
        return target.isPossible ? nil : "target"
    }
}

extension Preferences: PlausibilityChecked {
    var impossibleField: String? {
        if id != Self.recordID { return "id" }
        let measures = [profile.heightCentimeters, profile.weightKilograms, profile.goalWeightKilograms]
        if measures.contains(where: { $0?.isPositive == false }) { return "profile" }
        if let year = profile.birthYear, !(1900..<2200).contains(year) { return "profile" }
        if reminders.snoozeMinutes <= 0 || reminders.overdueAfterMinutes < 0 { return "reminders" }
        // Out of order, no single hour could be changed any more.
        guard reminders.morning < reminders.midday, reminders.midday < reminders.evening else { return "reminders" }
        if upperReferences.contains(where: { !$0.value.isPositive }) { return "upperReferences" }
        switch expenditure {
        case .none: return nil
        case .formula(let value), .manual(let value): return value.isPositive ? nil : "expenditure"
        }
    }
}

// MARK: - Medication

extension MedicationProduct: PlausibilityChecked {
    var impossibleField: String? { label.hasPossibleAmounts ? nil : "label" }
}

extension ScheduleRevision: PlausibilityChecked {
    var impossibleField: String? {
        if id != Self.id(scheduleID: scheduleID, revision: revision) { return "id" }
        if effectiveUntil?.isPlausible == false { return "effectiveUntil" }
        if !pauses.allSatisfy({ $0.start.isPlausible && $0.end?.isPlausible != false }) { return "pauses" }
        // A schedule that cannot be followed as written would remind at the wrong time or not at all.
        return plan.hasPossibleDates && plan.problems.isEmpty ? nil : "plan"
    }
}

extension Occurrence: PlausibilityChecked {
    var impossibleField: String? {
        if id != Self.id(slot, revision: revision) { return "id" }
        if snoozedUntil?.isPlausible == false { return "snoozedUntil" }
        return units.isPositive ? nil : "units"
    }
}

extension DoseEvent: PlausibilityChecked {
    var impossibleField: String? {
        if units?.isNegative == true { return "units" }
        if !recordedAt.isPlausible { return "recordedAt" }
        if let planned, !planned.instant.isPlausible || !planned.units.isPositive { return "planned" }
        return label.hasPossibleAmounts ? nil : "label"
    }
}

extension StockEntry: PlausibilityChecked {
    var impossibleField: String? { isPossible ? nil : "units" }
}

// MARK: - Shared parts

extension [MealComponent] {
    fileprivate var impossibleField: String? {
        for component in self {
            if let field = component.food.impossibleField { return field }
            if component.portion.resolved?.amount.isNegative == true { return "resolved" }
        }
        return nil
    }
}

extension FoodSnapshot {
    fileprivate var impossibleField: String? {
        if !basis.amount.isPositive { return "basis" }
        return nutrients.amounts.values.contains { $0.value.isNegative } ? "nutrients" : nil
    }
}

extension GoalTarget {
    fileprivate var isPossible: Bool { !value.isNegative && upper.map { $0 >= value } != false }
}

extension ProductLabel {
    /// Negative ingredients would lower the nutrient totals.
    fileprivate var hasPossibleAmounts: Bool {
        guard let panel else { return true }
        return panel.lines.allSatisfy { !$0.amount.value.isNegative && $0.restated?.value.isNegative != true }
            && !panel.servingUnits.isNegative
    }
}

extension SchedulePlan {
    fileprivate var hasPossibleDates: Bool {
        let fixed: LocalDate? = switch recurrence {
        case .everyDays(_, let anchor): anchor
        case .once(let date): date
        case .daily, .weekdays, .asNeeded, .everyHours: nil
        }
        return [firstDay, lastDay, fixed].allSatisfy { $0?.isPlausible != false }
    }
}

extension LocalDate {
    /// Dates outside are mistakes, and calendar arithmetic stops working near the years 1 and 9999.
    var isPlausible: Bool { (1900..<2200).contains(year) }
}

extension Date {
    private static let plausible: Range<Date> = {
        func start(of year: Int) -> Date {
            Date(timeIntervalSince1970: Double(LocalDate(year: year, month: 1, day: 1)!.dayNumber) * 86_400)
        }
        return start(of: 1900)..<start(of: 2200)
    }()

    var isPlausible: Bool { Self.plausible.contains(self) }
}
