import Foundation
import TrackerDomain

extension GoalMetric {
    /// The line of a report this goal is held against.
    var reportMetric: ReportMetric {
        switch self {
        case .nutrient(let id): .nutrient(id)
        case .activeEnergy: .activeEnergy
        case .steps: .steps
        case .trainingSessions: .trainingSessions
        case .trainingMinutes: .trainingMinutes
        case .totalBurnReference: .totalBurn
        case .weight: .weight
        case .adherence(let product): .adherence(product)
        }
    }
}

/// Goals in words, and typed numbers in the unit the diary stores.
struct GoalText {
    let metric: GoalMetric
    let display: Display
    var productNames: [UUID: String] = [:]

    var format: MetricFormat { MetricFormat(metric: metric.reportMetric, display: display, productNames: productNames) }

    var name: String {
        switch metric {
        case .totalBurnReference: tr("goals.burnReference")
        case .adherence(nil): tr("goals.allDoses")
        default: format.name
        }
    }

    /// Goes into the change journal, which must not reveal the name of a medicine.
    var journalName: String {
        if case .adherence = metric { return tr("goals.allDoses") }
        return name
    }

    /// "На день". A weight is no amount per day: its goal always applies, or belongs to the end of a period.
    static func period(_ period: ReportPeriod, of metric: GoalMetric) -> String {
        tr(metric == .weight ? "goals.weight.\(period.rawValue)" : "goals.per.\(period.rawValue)")
    }

    /// The burn has a reference to compare with, and that is no goal.
    static func changeTitle(of metric: GoalMetric, isSet: Bool) -> String {
        guard metric != .totalBurnReference else { return tr(isSet ? "goals.changeReference" : "goals.setReference") }
        return tr(isSet ? "goals.change" : "goals.set")
    }

    /// "не більше 2 200 ккал", or "без цілі" where a goal ended.
    func target(_ target: GoalTarget?) -> String { target.map { Self.target($0, format) } ?? tr("goals.none") }

    static func target(_ target: GoalTarget, _ format: MetricFormat) -> String {
        target.style == .range ? format.target(target) : tr("goals.target.\(target.style.rawValue)", format.target(target))
    }

    /// "на 4 000 більше, ніж ціль на весь період": how far the daily goals added up are from the one that applies. As a number of
    /// its own it would read as what is missing.
    static func rolledNote(_ target: TargetReport, _ format: MetricFormat) -> String? {
        guard let difference = target.explicitDifference, !format.isNegligible(difference) else { return nil }
        return tr(difference.isNegative ? "goals.rolledMore" : "goals.rolledLess", format.value(difference.magnitude))
    }

    // MARK: Typed values

    /// Unit next to the field.
    var unit: String {
        switch metric {
        case .steps: tr("report.axis.steps")
        case .trainingSessions: tr("report.axis.sessions")
        default: format.unit(for: nil)
        }
    }

    func typed(_ stored: Rational?) -> Rational? {
        guard let stored else { return nil }
        if format.isEnergy { return display.energyValue(stored) }
        switch metric {
        case .weight: return stored / display.preferences.massUnit.kilogramsPerUnit
        case .adherence: return stored * 100
        default: return stored
        }
    }

    func stored(_ typed: Rational?) -> Rational? {
        guard let typed, typed.isPositive else { return nil }
        if format.isEnergy {
            return UnitConverter.convert(typed, from: display.preferences.energyUnit == .kcal ? .kcal : .kJ, for: .energy).value
        }
        switch metric {
        case .weight: return typed * display.preferences.massUnit.kilogramsPerUnit
        case .adherence: return typed > 100 ? nil : typed / 100
        default: return typed
        }
    }
}

/// Goals with everything their screens need, read off the main actor.
nonisolated struct GoalContent: Sendable {
    let revisions: [GoalRevision]
    let overrides: [Versioned<GoalOverride>]
    let book: GoalBook
    let productNames: [UUID: String]

    static func load(from store: StoreEngine) throws -> GoalContent {
        let products = try store.fetch(MedicationProduct.self).map(\.value), revisions = try store.fetch(GoalRevision.self).map(\.value)
        let overrides = try store.fetch(GoalOverride.self).sorted { $0.value.start < $1.value.start }
        return GoalContent(
            revisions: revisions, overrides: overrides, book: GoalBook(revisions: revisions, overrides: overrides.map(\.value)),
            productNames: Dictionary(products.map { ($0.id, $0.label.name) }, uniquingKeysWith: { first, _ in first })
        )
    }
}

/// One goal: what it measures and for which period.
struct GoalKey: Hashable, Identifiable {
    let metric: GoalMetric
    let period: ReportPeriod
    var id: Self { self }
}
