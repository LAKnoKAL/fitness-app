import Foundation
import TrackerDomain

/// Column headers and fixed words of the tables, in the language of the app.
struct ExportWords {
    private let display: Display
    private let productNames: [UUID: String]
    private let workouts: [String: String]

    init(display: Display, content: ExportContent) {
        self.display = display
        productNames = content.productNames
        workouts = Dictionary(
            content.workouts.map { (String($0.activityCode), MovementText.name(of: $0)) }, uniquingKeysWith: { first, _ in first }
        )
    }

    func labels(for table: CSVTable) -> [String: String] {
        var labels = Dictionary(uniqueKeysWithValues: table.columns.map { ($0, tr("transfer.column.\($0)")) })
        for case .code(let group, let word) in table.rows.joined() where labels[group + "." + word] == nil {
            labels[group + "." + word] = text(group, word)
        }
        return labels
    }

    private func text(_ group: String, _ word: String) -> String {
        switch group {
        case "meal": tr("meal.\(word)")
        case "state": tr("meal.state.\(word)")
        case "unit": tr("measure.short.\(word)")
        case "source": tr("source.\(word)")
        case "evidence": tr("evidence.\(word)")
        case "period": tr("goals.per.\(word)")
        case "style": word == "none" ? tr("goals.none") : tr("goals.style.\(word)")
        case "metric":
            GoalMetric(word).map { GoalText(metric: $0, display: display, productNames: productNames).name } ?? word
        case "goal_unit": goalUnit(word)
        case "nutrient": display.name(NutrientID(rawValue: word))
        case "nutrient_unit": tr("common.unit.\(word)")
        case "workout": workouts[word] ?? word
        case "dose_unit": tr("dose.unit.\(word)")
        case "dose_part": tr("dose.slot.\(word)")
        // Somebody said later that they do not remember.
        case "dose_state": tr("dose.state." + (word == DoseEvent.Status.closedUnlogged.rawValue ? "unknown" : word))
        default: tr("transfer.\(group).\(word)")
        }
    }

    private func goalUnit(_ word: String) -> String {
        switch word {
        case "steps": tr("report.axis.steps")
        case "sessions": tr("report.axis.sessions")
        case "minutes": tr("report.minutes")
        case "share": tr("transfer.share")
        default: tr("common.unit.\(word)")
        }
    }
}
