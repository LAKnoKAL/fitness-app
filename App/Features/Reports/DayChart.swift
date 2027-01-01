import Accessibility
import Charts
import SwiftUI
import TrackerDomain

/// Amounts per day of a period. A whole day is a solid bar and a partly recorded one an outline. A day without
/// records stays empty, because it is not a zero. A known zero is a stub on the base line.
struct DayChart: View {
    struct Series: Identifiable {
        let name: String
        let tint: Color
        let points: [DayPoint]
        var id: String { name }
    }

    let title: String
    let unit: String
    let days: DayRange
    let series: [Series]
    /// Daily target in force on each day. A goal that changed shows as a step.
    var targets: [DayPoint] = []
    var targetName = tr("chart.target")
    /// What an outline means here, when that is not a day logged in part.
    var partialName: String?
    /// Decimal places of the values, for what the chart says aloud.
    var places = 0
    /// Turns stored values into the unit on the axis.
    var scale: (Rational) -> Rational = { $0 }
    let label: (Rational?) -> String

    @Environment(AppModel.self) private var app
    @ScaledMetric(relativeTo: .footnote) private var height: CGFloat = 190

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            chart
                .frame(height: min(height, 260))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(summary)
                .accessibilityChartDescriptor(self)
                .accessibilityIdentifier("chart")
            ChartLegend(items: legend)
        }
    }

    private var chart: some View {
        let bars = bars, targetLines = targetLines
        return Chart {
            // Under the bars, so that the line never takes the top off one that ends at it.
            ForEach(targetLines) { mark(of: $0, from: $0.start, to: $0.end, Theme.ink) }
            ForEach(bars) { bar in
                if bar.value == 0 {
                    RuleMark(xStart: .value(tr("chart.day"), bar.start), xEnd: .value(tr("chart.day"), bar.end), y: .value(unit, 0))
                        .foregroundStyle(bar.tint)
                        .lineStyle(StrokeStyle(lineWidth: 4))
                        .offset(y: -2)
                } else {
                    RectangleMark(
                        xStart: .value(tr("chart.day"), bar.start), xEnd: .value(tr("chart.day"), bar.end),
                        yStart: .value(unit, 0), yEnd: .value(unit, bar.value)
                    )
                    .foregroundStyle(bar.isWhole ? bar.tint : Theme.paper)
                    if !bar.isWhole { outline(of: bar) }
                }
                ForEach(targetLines.filter { crosses($0, bar) }) { line in
                    mark(of: line, from: bar.start, to: bar.end, bar.isWhole ? Theme.paper : Theme.ink)
                }
            }
            RuleMark(y: .value(unit, 0)).foregroundStyle(Theme.ink).lineStyle(StrokeStyle(lineWidth: 1))
        }
        .chartXScale(domain: 0...Double(days.count))
        .chartXAxis {
            // Aligned means centred on the middle of the day. Otherwise the text begins there and stands under the next one.
            AxisMarks(preset: .aligned, values: axisDays.map { position($0) + 0.5 }) { mark in
                AxisValueLabel {
                    if let value = mark.as(Double.self) { dayLabel(days.start.adding(days: Int(value))) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { mark in
                AxisGridLine().foregroundStyle(Theme.hairline)
                AxisValueLabel {
                    if let value = mark.as(Double.self) {
                        Text(axisNumber(value)).font(.footnote).monospacedDigit().foregroundStyle(Theme.inkSoft)
                    }
                }
            }
        }
        .chartYAxisLabel(position: .top, alignment: .trailing) {
            Text(unit).font(.footnote).foregroundStyle(Theme.inkSoft)
        }
    }

    /// Where a bar goes well past the line, the line goes on over it. Close to the end of a bar it would eat its top, and the
    /// bars of a month are so thin that it would cut them in two.
    private func crosses(_ line: TargetLine, _ bar: Bar) -> Bool {
        guard days.count <= 7, line.start < bar.end, line.end > bar.start else { return false }
        let highest = (bars.map(\.value) + targetLines.map(\.value)).max() ?? 0
        return bar.value - line.value > highest * 0.04
    }

    /// A target of one or two days is shorter than a few dashes when the chart shows a month, so it is drawn whole.
    private func mark(of line: TargetLine, from start: Double, to end: Double, _ tint: Color) -> some ChartContent {
        RuleMark(xStart: .value(tr("chart.day"), start), xEnd: .value(tr("chart.day"), end), y: .value(unit, line.value))
            .foregroundStyle(tint)
            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: days.count > 7 && line.end - line.start < 3 ? [] : [6, 4]))
    }

    /// Charts cannot stroke a bar, so its two sides and its end are lines.
    @ChartContentBuilder private func outline(of bar: Bar) -> some ChartContent {
        ForEach([bar.start, bar.end], id: \.self) { side in
            RuleMark(x: .value(tr("chart.day"), side), yStart: .value(unit, 0), yEnd: .value(unit, bar.value))
                .foregroundStyle(bar.tint)
                .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .square))
        }
        RuleMark(xStart: .value(tr("chart.day"), bar.start), xEnd: .value(tr("chart.day"), bar.end), y: .value(unit, bar.value))
            .foregroundStyle(bar.tint)
            .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .square))
    }

    // MARK: Geometry

    private struct Bar: Identifiable {
        let id: String
        let start: Double
        let end: Double
        let value: Double
        let isWhole: Bool
        let tint: Color
    }

    private struct TargetLine: Identifiable {
        let id: String
        let start: Double
        var end: Double
        let value: Double
    }

    private func position(_ day: LocalDate) -> Double { Double(days.start.days(until: day)) }

    /// Every series has its own place in the day, so two of them are told apart by position as well as by colour.
    private var bars: [Bar] {
        let share = days.count > 7 ? 0.76 : 0.52
        let width = share / Double(series.count)
        let gap = series.count > 1 ? 0.03 : 0
        return series.enumerated().flatMap { index, series in
            series.points.compactMap { point -> Bar? in
                guard let value = point.value else { return nil }
                let start = position(point.date) + (1 - share) / 2 + width * Double(index)
                return Bar(
                    id: series.name + point.date.iso, start: start + gap / 2, end: start + width - gap / 2,
                    value: scale(value).doubleValue, isWhole: point.coverage == .usable, tint: series.tint
                )
            }
        }
    }

    private var targetLines: [TargetLine] {
        var lines: [TargetLine] = []
        for point in targets {
            guard let target = point.target else { continue }
            let start = position(point.date)
            for (end, value) in [("low", target.value), ("high", target.upper)] {
                guard let value = value.map({ scale($0).doubleValue }) else { continue }
                if let last = lines.lastIndex(where: { $0.id.hasPrefix(end) && $0.end == start && $0.value == value }) {
                    lines[last].end = start + 1
                } else {
                    lines.append(TargetLine(id: end + point.date.iso, start: start, end: start + 1, value: value))
                }
            }
        }
        return lines
    }

    // MARK: Axes

    /// Every day of a week, and the first day of every seven in a month.
    private var axisDays: [LocalDate] {
        days.count <= 7 ? days.days : days.days.filter { ($0.day - 1) % 7 == 0 }
    }

    private func dayLabel(_ day: LocalDate) -> some View {
        VStack(spacing: 0) {
            if days.count <= 7 { Text(app.display.weekdayShort(day.weekday)) }
            Text(String(day.day)).monospacedDigit()
        }
        .font(.footnote)
        .foregroundStyle(Theme.inkSoft)
    }

    /// Axis values are round numbers in the unit shown, not amounts from the diary.
    private func axisNumber(_ value: Double) -> String {
        app.display.number(Rational(Int((value * 100).rounded()), 100), places: 2, trimmingZeros: true)
    }

    private var legend: [ChartLegend.Item] {
        var items = series.map { ChartLegend.Item(name: $0.name, shape: .bar, tint: $0.tint) }
        if series.contains(where: { $0.points.contains { $0.value != nil && $0.coverage != .usable } }) {
            items.append(ChartLegend.Item(
                name: partialName ?? tr("chart.partialShort"), shape: .outline, tint: series.count == 1 ? series[0].tint : Theme.ink
            ))
        }
        if !targetLines.isEmpty { items.append(ChartLegend.Item(name: targetName, shape: .dashes, tint: Theme.ink)) }
        return items
    }
}

// MARK: - The chart in words

extension DayChart: @preconcurrency AXChartDescriptorRepresentable {
    /// The highest and the lowest day, which is what the picture shows at a glance.
    private var summary: String {
        guard let first = series.first else { return "" }
        let known = first.points.filter { $0.value != nil && $0.describesDay }
        guard let highest = known.max(by: { $0.value! < $1.value! }), let lowest = known.min(by: { $0.value! < $1.value! }) else {
            return tr("chart.empty")
        }
        func text(_ point: DayPoint) -> String { app.display.dayText(point.date, weekday: true) + ", " + label(point.value) }
        guard known.count > 1 else { return text(highest) }
        return tr("chart.summary", text(highest), text(lowest))
    }

    func makeChartDescriptor() -> AXChartDescriptor {
        let names = days.days.map { app.display.dayText($0, weekday: true) }
        let values = series.flatMap(\.points).compactMap(\.value).map { scale($0).doubleValue }
        let range = min(values.min() ?? 0, 0)...max(values.max() ?? 1, 1)
        let style = app.preferences.numberStyle
        return AXChartDescriptor(
            title: title, summary: summary,
            xAxis: AXCategoricalDataAxisDescriptor(title: tr("chart.day"), categoryOrder: names),
            // Accessibility may ask from any thread.
            yAxis: AXNumericDataAxisDescriptor(title: unit, range: range, gridlinePositions: []) { @Sendable [unit, places] value in
                guard let number = Rational(measured: value) else { return unit }
                return style.string(number, places: places, trimmingZeros: true) + " " + unit
            },
            series: series.map { series in
                AXDataSeriesDescriptor(name: series.name, isContinuous: false, dataPoints: series.points.map { point in
                    AXDataPoint(
                        x: app.display.dayText(point.date, weekday: true), y: point.value.map { scale($0).doubleValue },
                        label: point.value == nil ? tr("report.noData") : point.coverage == .usable ? nil : partialName ?? tr("chart.partial")
                    )
                })
            }
        )
    }
}

/// Names of the marks, each next to the mark itself.
struct ChartLegend: View {
    struct Item: Identifiable {
        enum Shape { case bar, outline, dashes, line, dot }
        let name: String
        let shape: Shape
        let tint: Color
        var id: String { name }
    }

    let items: [Item]

    var body: some View {
        FlowLayout(spacing: Space.m) { content }
            .font(.footnote)
            .foregroundStyle(.inkSoft)
            .accessibilityHidden(true)
    }

    private var content: some View {
        ForEach(items) { item in
            HStack(spacing: Space.s) {
                mark(item).frame(width: Space.l, height: Space.m)
                Text(item.name.capitalizedFirst).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func mark(_ item: Item) -> some View {
        switch item.shape {
        case .bar: Rectangle().fill(item.tint)
        case .outline: Rectangle().strokeBorder(item.tint, lineWidth: 1.5)
        case .dashes: HStack(spacing: Space.xs) { ForEach(0..<2, id: \.self) { _ in Rectangle().fill(item.tint).frame(height: 1.5) } }
        case .line: Rectangle().fill(item.tint).frame(height: 2)
        case .dot: Circle().strokeBorder(item.tint, lineWidth: 1.5).frame(width: Space.s, height: Space.s)
        }
    }
}
