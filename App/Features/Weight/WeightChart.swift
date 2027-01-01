import Charts
import SwiftUI
import TrackerDomain

/// Geometry of the weight chart. The only place where weights become `Double`, and nothing is calculated from it.
struct WeightPlot {
    struct Point: Identifiable {
        let day: LocalDate
        let kilograms: Rational
        let height: Double
        var id: Int { day.dayNumber }
    }

    /// Days in a row that all have a mean. Between two runs the line is interrupted, because nothing is known there.
    struct Run: Identifiable {
        var points: [Point]
        var id: Int { points[0].id }
    }

    let range: DayRange
    let entries: [Point]
    let trend: [Run]
    let goal: GoalTarget?
    /// Both ends of a range, otherwise one line. Without an end that is so far away that showing it would flatten everything else.
    let goalHeights: [Double]
    let scale: ClosedRange<Double>
    let ticks: [Double]

    init(_ content: WeightContent, over range: DayRange, unit: MassDisplayUnit) {
        func height(_ kilograms: Rational) -> Double { (kilograms / unit.kilogramsPerUnit).doubleValue }
        self.range = range
        goal = content.goal
        entries = content.trend.days(in: range).map {
            Point(day: $0.date, kilograms: $0.kilograms, height: height($0.kilograms))
        }
        trend = range.days.reduce(into: [Run]()) { runs, day in
            guard let mean = content.trend.window(endingOn: day).mean else { return }
            let point = Point(day: day, kilograms: mean, height: height(mean))
            if runs.last?.points.last?.day == day.adding(days: -1) {
                runs[runs.count - 1].points.append(point)
            } else {
                runs.append(Run(points: [point]))
            }
        }
        let heights = entries.map(\.height) + trend.flatMap(\.points).map(\.height)
        var low = heights.min() ?? 0, high = heights.max() ?? 1
        let ends = content.goal.map { Set([$0.value, $0.upper ?? $0.value]).sorted().map(height) } ?? []
        let reach = max((high - low) * 4, 5)
        goalHeights = ends.filter { $0 >= low - reach && $0 <= high + reach }
        (low, high) = (min(low, goalHeights.first ?? low), max(high, goalHeights.last ?? high))
        let step = [0.5, 1, 2, 5, 10, 20].first { (high - low) / $0 <= 5 } ?? 50
        let first = (low / step - 0.25).rounded(.down) * step, last = (high / step + 0.25).rounded(.up) * step
        scale = first...last
        ticks = Array(stride(from: first, through: last, by: step))
    }

    /// Weeks for a month, months for a quarter, seasons for a year.
    var dayTicks: [LocalDate] {
        if range.count <= 31 { return stride(from: 0, to: range.count, by: 7).map { range.last.adding(days: -$0) }.reversed() }
        let months = range.days.filter { $0.day == 1 }
        return range.count <= 100 ? months : months.filter { $0.month % 3 == 0 }
    }

    func trend(on day: LocalDate) -> Rational? { trend.flatMap(\.points).first { $0.day == day }?.kilograms }
}

/// Every measured day as a dot, the seven-day mean as a line, the goal as a dashed one.
struct WeightChart: View {
    @Environment(AppModel.self) private var app
    let plot: WeightPlot
    @State private var touched: Int?
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 220
    /// Half of the first date stands before its day.
    @ScaledMetric(relativeTo: .footnote) private var startPadding = Space.xl
    @ScaledMetric(relativeTo: .footnote) private var mark = Space.s

    private var unit: MassDisplayUnit { app.preferences.massUnit }
    private var touchedEntry: WeightPlot.Point? {
        touched.flatMap { day in plot.entries.min { abs($0.id - day) < abs($1.id - day) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if let touchedEntry { reading(touchedEntry) } else { legend }
            chart
        }
    }

    private var chart: some View {
        Chart {
            // The marks are silent: on their own they would be read as day numbers without units.
            ForEach(plot.goalHeights, id: \.self) { goal in
                RuleMark(y: .value(tr("weight.goal"), goal))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .foregroundStyle(Theme.inkSoft)
                    .accessibilityHidden(true)
            }
            if let touchedEntry {
                RuleMark(x: .value(tr("weight.day"), touchedEntry.id)).foregroundStyle(Theme.inkSoft).lineStyle(StrokeStyle(lineWidth: 1))
                    .accessibilityHidden(true)
            }
            ForEach(plot.trend) { run in
                ForEach(run.points) { point in
                    LineMark(
                        x: .value(tr("weight.day"), point.id), y: .value(tr("weight.trend"), point.height),
                        series: .value(tr("weight.trend"), run.id)
                    )
                }
            }
            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            .foregroundStyle(Theme.ink)
            .accessibilityHidden(true)
            ForEach(plot.entries) { point in
                PointMark(x: .value(tr("weight.day"), point.id), y: .value(tr("weight.title"), point.height))
                    .symbolSize(plot.range.count <= 31 ? 50 : 20)
                    .foregroundStyle(Theme.inkSoft)
                    .accessibilityHidden(true)
            }
        }
        .chartXScale(domain: plot.range.start.dayNumber...plot.range.last.dayNumber, range: .plotDimension(startPadding: startPadding, endPadding: Space.s))
        .chartYScale(domain: plot.scale)
        .chartXAxis {
            AxisMarks(preset: .aligned, values: plot.dayTicks.map(\.dayNumber)) { value in
                AxisTick(length: Space.xs, stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Theme.hairline)
                AxisValueLabel(collisionResolution: .greedy, verticalSpacing: Space.s) {
                    if let day = value.as(Int.self) { axisText(shortDate(LocalDate(dayNumber: day))) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: plot.ticks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Theme.hairline)
                AxisValueLabel {
                    if let height = value.as(Double.self) { axisText(weightText(height)) }
                }
            }
        }
        .chartXSelection(value: $touched)
        .frame(height: min(height, 320))
        // The descriptor gives dates and weights, and every entry is in the list below.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("weight.chart"))
        .accessibilityValue(summary)
        .accessibilityChartDescriptor(self)
        .accessibilityIdentifier("weight.chart")
    }

    private func axisText(_ text: String) -> some View {
        Text(text).font(.footnote).monospacedDigit().foregroundStyle(.inkSoft)
    }

    private var legend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.l) { legendItems }
            VStack(alignment: .leading, spacing: Space.xs) { legendItems }
        }
        .font(.footnote)
        .foregroundStyle(.inkSoft)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var legendItems: some View {
        HStack(spacing: Space.s) {
            Circle().fill(Theme.inkSoft).frame(width: mark, height: mark)
            Text(tr("weight.legend.entry").capitalizedFirst)
        }
        if !plot.trend.isEmpty {
            HStack(spacing: Space.s) {
                Rectangle().fill(Theme.ink).frame(width: 2 * mark, height: Rule.Weight.light.rawValue)
                Text(tr("weight.legend.trend").capitalizedFirst)
            }
        }
        if let goalText {
            HStack(spacing: Space.s) {
                HStack(spacing: Space.xs) {
                    ForEach(0..<2, id: \.self) { _ in Rectangle().fill(Theme.inkSoft).frame(width: mark, height: 1.5) }
                }
                Text(tr(plot.goalHeights.isEmpty ? "weight.legend.goalOutside" : "weight.legend.goal", goalText).capitalizedFirst)
            }
        }
    }

    private var goalText: String? { plot.goal.map { MetricFormat(metric: .weight, display: app.display).target($0) } }

    /// Takes the place of the legend while a finger is on the chart.
    private func reading(_ entry: WeightPlot.Point) -> some View {
        let mean = plot.trend(on: entry.day).map { tr("weight.meanValue", app.display.bodyWeight($0)) }
        return (Text(app.display.dayText(entry.day) + ": ") + Text(app.display.bodyWeight(entry.kilograms)).fontWeight(.semibold)
            + Text(mean.map { ", " + $0 } ?? ""))
            .font(.footnote)
            .monospacedDigit()
    }

    private var summary: String {
        let weights = plot.entries.map(\.kilograms)
        guard let lowest = weights.min(), let highest = weights.max() else { return tr("weight.periodEmpty") }
        return ([
            tr(
                "weight.chartSummary", app.display.period(plot.range, year: plot.range.count > 100), app.display.bodyWeight(lowest),
                app.display.bodyWeight(highest)
            ),
        ] + (goalText.map { [tr("weight.legend.goal", $0)] } ?? [])).joined(separator: ", ")
    }

    private func shortDate(_ day: LocalDate) -> String {
        let style = Date.FormatStyle(locale: Localizer.locale, timeZone: app.calendar.zone)
        let instant = app.calendar.instant(on: day, at: .noon)
        return instant.formatted(plot.range.count > 100 ? style.month(.abbreviated) : style.day().month(.abbreviated))
    }

    private func weightText(_ height: Double) -> String {
        Self.weightText(height, app.preferences.numberStyle, unit: unit.weightName)
    }

    nonisolated private static func weightText(_ height: Double, _ style: NumberStyle, unit: String) -> String {
        style.string(Rational(measured: height) ?? 0, places: 1, trimmingZeros: true) + "\u{00A0}" + unit
    }
}

extension WeightChart: AXChartDescriptorRepresentable {
    func makeChartDescriptor() -> AXChartDescriptor {
        func series(_ name: String, _ points: [WeightPlot.Point], isContinuous: Bool) -> AXDataSeriesDescriptor {
            AXDataSeriesDescriptor(
                name: name, isContinuous: isContinuous, dataPoints: points.map { AXDataPoint(x: Double($0.id), y: $0.height) }
            )
        }
        // VoiceOver may ask for these texts on any thread, so they need nothing from the screen.
        let days = Dictionary(uniqueKeysWithValues: plot.range.days.map { ($0.dayNumber, app.display.dayText($0)) })
        let style = app.preferences.numberStyle, unit = unit.weightName
        return AXChartDescriptor(
            title: tr("weight.chart"), summary: summary,
            xAxis: AXNumericDataAxisDescriptor(
                title: tr("weight.day"), range: Double(plot.range.start.dayNumber)...Double(plot.range.last.dayNumber), gridlinePositions: []
            ) { @Sendable in days[Int($0.rounded())] ?? "" },
            yAxis: AXNumericDataAxisDescriptor(title: unit, range: plot.scale, gridlinePositions: plot.ticks) { @Sendable in
                Self.weightText($0, style, unit: unit)
            },
            series: [
                series(tr("weight.legend.entry"), plot.entries, isContinuous: false),
                series(tr("weight.legend.trend"), plot.trend.flatMap(\.points), isContinuous: true),
            ]
        )
    }
}
