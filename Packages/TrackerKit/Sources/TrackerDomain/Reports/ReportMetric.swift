import Foundation

public enum ReportScope: String, Sendable, Hashable, Codable, CaseIterable {
    case day, week, month
    /// The seven days that end on the chosen day. Label it "last 7 days", never "week": targets set for a
    /// calendar week do not apply to it.
    case last7Days

    /// Calendar period whose own targets apply, if any.
    public var period: ReportPeriod? {
        switch self {
        case .day: .day
        case .week: .week
        case .month: .month
        case .last7Days: nil
        }
    }
}

/// Everything a report can show.
public enum ReportMetric: Sendable, Hashable, Identifiable {
    /// Eaten and taken amount. `.nutrient(.energy)` is calorie intake.
    case nutrient(NutrientID)
    case activeEnergy, restingEnergy
    /// Resting plus active energy, for days where both are usable.
    case totalBurn
    /// Intake minus burn, for complete days only.
    case balance
    case steps, exerciseMinutes
    /// Workouts by the day they started.
    case trainingSessions
    /// Workout time, split at midnight.
    case trainingMinutes
    case weight
    /// Share of due doses taken, for one product or for all together.
    case adherence(UUID?)

    public static let energyIntake = ReportMetric.nutrient(.energy)

    /// Stable text for export columns and localisation keys. Matches `GoalMetric` where both exist.
    public var id: String {
        switch self {
        case .nutrient(let id): GoalMetric.nutrient(id).description
        case .activeEnergy: GoalMetric.activeEnergy.description
        case .restingEnergy: "resting_energy"
        case .totalBurn: "total_burn"
        case .balance: "balance"
        case .steps: GoalMetric.steps.description
        case .exerciseMinutes: "exercise_minutes"
        case .trainingSessions: GoalMetric.trainingSessions.description
        case .trainingMinutes: GoalMetric.trainingMinutes.description
        case .weight: GoalMetric.weight.description
        case .adherence(let product): GoalMetric.adherence(product).description
        }
    }

    /// The goal this metric is held against.
    public var goalMetric: GoalMetric? {
        switch self {
        case .nutrient(let id): .nutrient(id)
        case .activeEnergy: .activeEnergy
        case .steps: .steps
        case .trainingSessions: .trainingSessions
        case .trainingMinutes: .trainingMinutes
        case .totalBurn: .totalBurnReference
        case .weight: .weight
        case .adherence(let product): .adherence(product)
        case .restingEnergy, .balance, .exerciseMinutes: nil
        }
    }
}
