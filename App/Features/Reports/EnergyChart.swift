import Charts
import SwiftUI
import TrackerDomain

/// Eaten and burned per day, with the daily target.
struct EnergyChart: View {
    @Environment(AppModel.self) private var app
    let report: Report
    var showsBurn = true

    var body: some View {
        if let eaten = report[.energyIntake] {
            let format = MetricFormat(metric: .energyIntake, display: app.display)
            DayChart(
                title: tr("chart.energyTitle", app.display.period(report.range)), unit: app.display.energyUnit, days: report.range,
                series: [DayChart.Series(name: tr("today.eaten"), tint: Theme.ink, points: eaten.series)] + burned,
                targets: eaten.series, scale: app.display.energyValue, label: { format.value($0) }
            )
        }
    }

    private var burned: [DayChart.Series] {
        let points = report.burnPoints
        guard showsBurn, points.contains(where: { $0.value != nil }) else { return [] }
        return [DayChart.Series(name: tr("report.metric.total_burn"), tint: Theme.clay, points: points)]
    }
}

extension Report {
    /// What was burned on each day, to be drawn. A day that is known only in part keeps an outline of what was recorded, also
    /// when it lacks so few hours that it counts in the mean.
    var burnPoints: [DayPoint] {
        energy.days.map { day in
            DayPoint(date: day.date, value: day.burn ?? day.burnSoFar, coverage: day.burn == nil || day.gap != nil ? .partial : .usable)
        }
    }
}
