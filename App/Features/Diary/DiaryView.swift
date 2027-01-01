import SwiftUI
import TrackerDomain

/// Month calendar with the chosen day below it.
struct DiaryView: View {
    @Environment(AppModel.self) private var app
    @State private var state = LoadState<Content>.loading
    @State private var month: LocalDate?

    struct Content: Sendable {
        let month: DayRange
        let days: IntakeLedger
        let week: IntakeLedger
        let selected: DayIntake
        /// Typed in that day.
        let weights: [WeightEntry]
        let latestChange: OperationEntry?
    }

    private struct Subject: Hashable { let month: LocalDate, day: LocalDate }
    private var shownMonth: LocalDate { month ?? app.selectedDay.startOfMonth }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { content in
            LabelPage {
                MonthGrid(content: content) { month = shownMonth.adding(months: $0) }
                DayTotals(content: content)
                MealSections(intake: content.selected)
                DayNote(day: content.selected.date, isEditable: false)
                BodySection(day: content.selected.date, weights: content.weights)
                DiaryLinks()
                if let change = content.latestChange { LatestChange(change: change) }
            }
        }
        .navigationTitle(tr("tab.diary"))
        .navigationBarTitleDisplayMode(.inline)
        .reloads(for: Subject(month: shownMonth, day: app.selectedDay), in: app, load)
        .readsHealth(for: DayRange(day: app.selectedDay), in: app)
        .onChange(of: app.selectedDay) { _, day in month = day.startOfMonth }
    }

    private func load() async {
        let day = app.selectedDay, monthStart = shownMonth, calendar = app.calendar, now = app.clock.now
        do {
            state = .loaded(try await app.load { store in
                let monthRange = calendar.month(containing: monthStart)
                let weekRange = calendar.week(containing: day)
                func ledger(_ range: DayRange) throws -> IntakeLedger { try .load(range, calendar: calendar, now: now, from: store) }
                return Content(
                    month: monthRange, days: try ledger(monthRange), week: try ledger(weekRange),
                    selected: try ledger(DayRange(day: day)).days[0],
                    weights: try store.fetch(WeightEntry.self, RecordQuery(instants: calendar.interval(of: DayRange(day: day)))).map(\.value),
                    latestChange: try store.latestUndoable()
                )
            })
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

private struct MonthGrid: View {
    @Environment(AppModel.self) private var app
    let content: DiaryView.Content
    let onStep: (Int) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: Space.xs), count: 7)

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: 0) {
                Text(app.display.monthTitle(content.month.start)).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                step(-1, symbol: "chevron.left", label: tr("diary.previousMonth"))
                step(1, symbol: "chevron.right", label: tr("diary.nextMonth"))
            }
            LazyVGrid(columns: columns, spacing: Space.xs) {
                ForEach(0..<7, id: \.self) { offset in
                    let index = (app.calendar.weekStart.rawValue - 1 + offset) % 7 + 1
                    Text(app.display.weekdayShort(Weekday(rawValue: index)!))
                        .font(.footnote).foregroundStyle(.inkSoft).accessibilityHidden(true)
                }
                ForEach(0..<leadingBlanks, id: \.self) { _ in Color.clear.frame(height: 44) }
                ForEach(content.days.days) { day in DayCell(day: day) }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            Text(tr("diary.legend")).font(.footnote).foregroundStyle(.inkSoft)
        }
    }

    private var leadingBlanks: Int { content.month.start.weekday.distance(after: app.calendar.weekStart) }

    private func step(_ months: Int, symbol: String, label: String) -> some View {
        Button { onStep(months) } label: {
            Image(systemName: symbol).fontWeight(.semibold).frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
        .accessibilityLabel(label)
    }
}

private struct DayCell: View {
    @Environment(AppModel.self) private var app
    let day: DayIntake

    private var isSelected: Bool { day.date == app.selectedDay }

    var body: some View {
        let isToday = day.date == app.today
        Button { app.selectedDay = day.date } label: {
            VStack(spacing: Space.xs) {
                Text(String(day.date.day))
                    .fontWeight(isToday || isSelected ? .bold : .regular)
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Theme.paper : isToday ? Theme.accent : day.date > app.today ? Theme.inkSoft : Theme.ink)
                mark.frame(width: 20, height: Space.xs)
            }
            .padding(.vertical, Space.xs)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(isSelected ? Theme.ink : .clear, in: .rect(cornerRadius: Radius.control))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // Seven columns leave no room for the largest type. A long press shows the day big instead.
        .accessibilityShowsLargeContentViewer { Text(app.display.dayText(day.date, weekday: true)) }
        .accessibilityLabel(app.display.dayText(day.date, weekday: true) + ", " + status)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// A full line is a complete day, half a line a partial one, dots are a plan.
    @ViewBuilder private var mark: some View {
        let tint = isSelected ? Theme.paper : Theme.ink
        if day.isComplete {
            Rectangle().fill(tint)
        } else if !day.consumed.isEmpty {
            Rectangle().fill(tint).frame(width: 10).frame(maxWidth: .infinity, alignment: .leading)
        } else if !day.planned.isEmpty {
            HStack(spacing: Space.xs) { ForEach(0..<3, id: \.self) { _ in Rectangle().fill(tint).frame(width: Space.xs) } }
        } else {
            Color.clear
        }
    }

    private var status: String {
        let eaten = app.display.total(.energy, day.eaten[.energy])
        if day.isComplete { return tr("diary.status.complete", eaten) }
        if !day.consumed.isEmpty { return tr("diary.status.partial", eaten) }
        if !day.planned.isEmpty { return tr("diary.status.planned") }
        return tr("diary.status.empty")
    }
}

/// The chosen day, and the same entries added up for the week and month around it.
private struct DayTotals: View {
    @Environment(AppModel.self) private var app
    let content: DiaryView.Content

    var body: some View {
        LabelSection(tr("today.eaten")) {
            row(
                tr("diary.day"), content.selected.eaten[.energy], DayRange(day: content.selected.date),
                detail: app.display.dayTitle(content.selected.date, today: app.today), id: "diary.day.tile"
            )
            Rule()
            row(tr("diary.week"), content.week, id: "diary.week.tile")
            Rule()
            row(tr("diary.month"), content.days, id: "diary.month.tile")
        }
    }

    /// Says how many of the days are complete, because the sum also holds those that are not.
    private func row(_ title: String, _ days: IntakeLedger, id: String) -> some View {
        row(
            title, days.eaten[.energy], days.range,
            detail: app.display.period(days.range) + ". " + tr("contributors.completeDays", days.completeDays.count, days.range.count), id: id
        )
    }

    private func row(_ title: String, _ total: NutrientTotal, _ range: DayRange, detail: String, id: String) -> some View {
        Button { app.router.push(.contributors(.energy, range)) } label: {
            LabelRow(name: title, value: app.display.total(.energy, total), detail: detail, opens: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

/// Workouts from Apple Health and the weight of the chosen day. Without either there is no section.
private struct BodySection: View {
    @Environment(AppModel.self) private var app
    let day: LocalDate
    let weights: [WeightEntry]

    var body: some View {
        let workouts = (app.health.activity?.workouts ?? []).filter { app.calendar.localDate(of: $0.start) == day }
            .sorted { $0.start < $1.start }
        // The one that counts in the trend.
        let weighings = weights + app.health.weights.filter { app.calendar.localDate(of: $0.instant) == day }
        let counted = WeightTrend(entries: weighings, calendar: app.calendar).days.first?.entryID
        let weight = weighings.first { $0.id == counted }
        if !workouts.isEmpty || weight != nil {
            LabelSection(tr("diary.body")) {
                ForEach(workouts) { workout in
                    if workout.id != workouts.first?.id { Rule() }
                    row(
                        MovementText.name(of: workout), workout.kilocalories.map { app.display.energy($0) } ?? "",
                        app.display.time(workout.start) + "–" + app.display.time(workout.end), opens: .activity(day), id: "diary.workout"
                    )
                }
                if let weight {
                    if !workouts.isEmpty { Rule() }
                    // Nobody is asked for the hour of a typed weight.
                    let detail = weight.source == .health ? app.display.time(weight.instant) : tr("weight.source.\(weight.source.rawValue)")
                    row(tr("weight.title"), app.display.bodyWeight(weight.kilograms), detail, opens: .weight, id: "diary.weighing")
                }
            }
        }
    }

    private func row(_ name: String, _ value: String, _ detail: String, opens route: Route, id: String) -> some View {
        Button { app.router.push(route) } label: { LabelRow(name: name, value: value, detail: detail, opens: true) }
            .buttonStyle(.plain)
            .accessibilityIdentifier(id)
    }
}

/// The rest of what belongs to the diary.
private struct DiaryLinks: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            Rule()
            link(tr("library.title"), .foodLibrary, id: "diary.library")
            link(tr("weight.title"), .weight, id: "diary.weight")
            link(tr("goals.title"), .goals, id: "diary.goals")
        }
    }

    private func link(_ title: String, _ route: Route, id: String) -> some View {
        Button { app.router.push(route) } label: { LabelRow(name: title, value: "", opens: true) }
            .buttonStyle(.plain)
            .accessibilityIdentifier(id)
            .overlay(alignment: .bottom) { Rule() }
    }
}

/// Undo that is still there after a relaunch.
private struct LatestChange: View {
    @Environment(AppModel.self) private var app
    let change: OperationEntry
    @State private var failure: String?

    var body: some View {
        LabelSection(tr("diary.lastChange")) {
            SplitRow(alignment: .center) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(tr("operation.\(change.action.rawValue)"))
                    if let subject = change.subject {
                        Text(subject).font(.footnote).foregroundStyle(.inkSoft).lineLimit(2)
                    }
                }
            } trailing: {
                TaskButton(tr("common.undo")) {
                    do { try await app.undo(change.id) } catch { failure = UserMessage.text(for: error) }
                }
                .compactActionStyle()
                .accessibilityIdentifier("diary.undo")
            }
            if let failure { Notice(.problem, failure).padding(.top, Space.s) }
        }
    }
}
