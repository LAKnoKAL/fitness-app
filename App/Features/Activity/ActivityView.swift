import SwiftUI
import TrackerDomain

/// Energy of one day: what was measured, what was eaten, what moved, and, kept apart, what a formula would say.
struct ActivityView: View {
    @Environment(AppModel.self) private var app
    let day: LocalDate
    @State private var state = LoadState<DayEnergyRecords>.loading
    @State private var isShowingAccess = false

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { records in
            let report = records.report(in: app)
            LabelPage {
                measured(report, records)
                EstimateSection(series: report.modeled)
                if app.health.readsActivity {
                    HealthSection(day: day, refreshed: report.energy.days.first?.refreshedAt) { isShowingAccess = true }
                }
            }
            .refreshable { await app.health.refresh(DayRange(day: day)) }
        }
        .navigationTitle(tr("energy.title"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isShowingAccess) { HealthAccessSheet() }
        .reloads(for: day, in: app, load)
        .readsHealth(for: DayRange(day: day), in: app)
    }

    @ViewBuilder private func measured(_ report: Report, _ records: DayEnergyRecords) -> some View {
        switch app.health.state(on: day) {
        case .notConnected:
            EmptyNote(tr("energy.notConnected"), hint: tr("energy.notConnectedHint")) {
                Button(tr("health.introTitle")) { isShowingAccess = true }
                    .secondaryActionStyle()
                    .accessibilityIdentifier("activity.connect")
            }
        case .problem(.unavailable):
            EmptyNote(tr("health.unavailable"), hint: tr("health.unavailableHint"))
        case .nothingReadable:
            EmptyNote(tr("health.nothing"), hint: tr("health.nothingHint")) { HealthRefreshButton(day: day, title: tr("health.checkAgain")) }
        case .problem(let problem):
            EmptyNote(tr("health.notRead"), hint: problem.text) { HealthRefreshButton(day: day, title: tr("common.retry")) }
        case .reading:
            HStack(spacing: Space.m) {
                ProgressView()
                Text(tr("health.reading")).foregroundStyle(.inkSoft)
            }
        case .ready:
            if let problem = app.health.problem { Notice(.caution, problem.text) }
            if let energy = report.energy.days.first {
                BurnLabel(energy: energy)
                BalanceSection(energy: energy, supplements: records.supplementEnergy)
                MovementSection(report: report)
                WorkoutSection(report: report)
            }
        }
    }

    private func load() async {
        do {
            state = .loaded(try await DayEnergyRecords.load(day, in: app))
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

/// The burn and the two parts that add up to it.
private struct BurnLabel: View {
    @Environment(AppModel.self) private var app
    let energy: DayEnergy
    @ScaledMetric(relativeTo: .body) private var swatch = Space.m

    var body: some View {
        let words = EnergyWords(energy: energy, display: app.display)
        VStack(alignment: .leading, spacing: 0) {
            Text(app.display.dayText(energy.date, weekday: true)).foregroundStyle(.inkSoft)
            if words.burn == nil {
                Text(tr("energy.burnUnknown")).font(.title2.weight(.bold)).padding(.vertical, Space.s).accessibilityAddTraits(.isHeader)
            } else {
                Text(words.burnTitle).font(.headline).padding(.top, Space.xs)
                HeroNumber(text: words.burnValue, unit: app.display.energyUnit).accessibilityIdentifier("activity.burn")
                if let gap = words.gap {
                    FootNote(tr("energy.gapMeaning", gap)).padding(.bottom, Space.s).accessibilityIdentifier("activity.gap")
                }
            }
            // Without a burn there is no bar, and nothing for the squares to explain.
            let hasBar = words.burn != nil
            if hasBar { BurnBar(energy: energy, weight: .budget) } else { Rule(weight: .heavy) }
            part(tr("energy.resting"), energy.resting, tint: hasBar ? Theme.ink : nil, id: "activity.resting")
            Rule()
            part(tr("energy.active"), energy.active, tint: hasBar ? Theme.clay : nil, id: "activity.active")
            Rule()
            FootNote(tr("energy.budgetUntouched")).padding(.top, Space.s)
        }
    }

    private func part(_ name: String, _ reading: MetricReading, tint: Color?, id: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            if let tint { Rectangle().fill(tint).frame(width: swatch, height: swatch).accessibilityHidden(true) }
            LabelRow(
                name: name, value: reading.value.map { app.display.energy($0) } ?? tr("activity.noData"), isMissing: reading.value == nil
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

/// Eaten against burned, and in plain words what is still missing for a final figure.
private struct BalanceSection: View {
    @Environment(AppModel.self) private var app
    let energy: DayEnergy
    let supplements: Rational?

    var body: some View {
        let words = EnergyWords(energy: energy, display: app.display)
        VStack(alignment: .leading, spacing: 0) {
            Rule(weight: .heavy)
            LabelRow(
                name: words.balanceTitle, value: words.balanceValue, detail: words.balanceMeaning, isStrong: true,
                isMissing: words.balance == nil
            )
            .accessibilityIdentifier("activity.balance")
            Rule()
            Button { app.router.push(.contributors(.energy, DayRange(day: energy.date))) } label: {
                LabelRow(
                    name: tr("energy.eaten"), value: energy.intake.map { app.display.energy($0) } ?? tr("energy.unknown"),
                    detail: supplements.map { tr("energy.withSupplements", app.display.energy($0)) }, opens: true,
                    isMissing: energy.intake == nil
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("activity.eaten")
            if !energy.issues.isEmpty {
                Rule()
                VStack(alignment: .leading, spacing: Space.s) {
                    if let time = words.ateSince {
                        Text(tr("energy.issue.ateSince", time)).font(.subheadline).foregroundStyle(.inkSoft)
                            .accessibilityIdentifier("activity.issue.ateSince")
                    }
                    ForEach(energy.issues, id: \.self) { issue in IssueNote(issue: issue, day: energy.date) }
                }
                .padding(.top, Space.m)
            }
        }
    }
}

/// One reason why the day has no final balance, with the step that helps when there is one.
private struct IssueNote: View {
    @Environment(AppModel.self) private var app
    let issue: EnergyIssue
    let day: LocalDate

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(tr("energy.issue.\(issue.rawValue)")).font(.subheadline).foregroundStyle(.inkSoft)
            switch issue {
            case .unresolvedFood:
                step(tr("energy.showFood")) { app.router.push(.contributors(.energy, DayRange(day: day))) }
            // While the day runs, nobody expects it to be complete.
            case .intakeIncomplete where day < app.today:
                step(tr("energy.openDay")) {
                    app.selectedDay = day
                    app.router.show(.today)
                }
            default: EmptyView()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("activity.issue.\(issue.rawValue)")
    }

    private func step(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).font(.subheadline).rowActionStyle()
    }
}

private struct MovementSection: View {
    @Environment(AppModel.self) private var app
    let report: Report

    var body: some View {
        LabelSection(tr("activity.movement")) {
            LabelRow(
                name: tr("activity.steps"), value: MovementText.steps(report, app.display), target: target,
                isMissing: report[.steps]?.figure.actual == nil
            )
            .accessibilityIdentifier("activity.steps")
            Rule()
            let exercise = report[.exerciseMinutes]?.figure.actual
            LabelRow(
                name: tr("activity.exercise"), value: exercise.map { MovementText.minutes($0, app.display) } ?? tr("activity.noData"),
                isMissing: exercise == nil
            )
        }
    }

    private var target: String? {
        report[.steps]?.target.map { "/ " + MetricFormat(metric: .steps, display: app.display).target($0.full.target) }
    }
}

/// Workouts with their own calories, which are never added to the burn.
private struct WorkoutSection: View {
    @Environment(AppModel.self) private var app
    let report: Report

    var body: some View {
        let minutes = Dictionary(
            report.contributors(to: .trainingMinutes).map { ($0.source, $0.value) }, uniquingKeysWith: { first, _ in first }
        )
        LabelSection(tr("activity.workouts")) {
            if report.workouts.isEmpty {
                // Zero is known only when Health has shown any workout at all. Otherwise reading them may be off.
                Text(tr(report[.trainingSessions]?.figure.actual == nil ? "activity.workoutsUnknown" : "activity.noWorkouts"))
                    .foregroundStyle(.inkSoft)
                    .padding(.vertical, Space.s)
                    .accessibilityIdentifier("activity.noWorkouts")
            }
            ForEach(report.workouts) { workout in
                if workout.id != report.workouts.first?.id { Rule() }
                row(workout, minutes: minutes[.workout(workout.id)] ?? nil).accessibilityIdentifier("activity.workout")
            }
            if report.workouts.contains(where: beganHere) { FootNote(tr("activity.workoutsInside")) }
        }
    }

    /// Calories and distance are known for a workout as a whole, so they stand on the day it began. The next day has only
    /// its share of the minutes.
    @ViewBuilder private func row(_ workout: HealthWorkout, minutes: Rational?) -> some View {
        if beganHere(workout) {
            LabelRow(
                name: MovementText.name(of: workout),
                value: workout.kilocalories.map { app.display.energy($0) } ?? tr("activity.noData"),
                detail: MovementText.detail(
                    of: workout, minutes: minutes, goesOn: workout.end > app.calendar.interval(of: report.range).upperBound, app.display
                ),
                isMissing: workout.kilocalories == nil
            )
        } else {
            LabelRow(
                name: MovementText.name(of: workout),
                value: minutes.map { MovementText.minutes($0, app.display) } ?? tr("activity.noData"),
                detail: tr(
                    "activity.beganOn", app.display.dayText(app.calendar.localDate(of: workout.start)), app.display.time(workout.start)
                ),
                isMissing: minutes == nil
            )
        }
    }

    private func beganHere(_ workout: HealthWorkout) -> Bool { report.range.contains(app.calendar.localDate(of: workout.start)) }
}

/// What a formula or the person's own number says. A block of its own: nothing here touches the measured values.
private struct EstimateSection: View {
    @Environment(AppModel.self) private var app
    let series: ModeledSeries

    var body: some View {
        if app.preferences.expenditure != .none {
            LabelSection(tr("energy.estimate")) {
                if let kilocalories = series.points.first?.value {
                    LabelRow(
                        name: ExpenditureText.source(of: app.preferences.expenditure, app.display),
                        value: tr("energy.perDay", app.display.energy(kilocalories))
                    )
                    .accessibilityIdentifier("activity.estimate")
                    FootNote(tr("energy.estimateHint"))
                } else {
                    ForEach(ExpenditureText.reasons(series.reasons), id: \.self) { Text($0).foregroundStyle(.inkSoft) }
                    Button(tr("energy.openSettings")) { app.router.present(.settings) }.rowActionStyle()
                }
            }
        }
    }
}

/// When Health was read, how far back it is open, and how to read it again.
private struct HealthSection: View {
    @Environment(AppModel.self) private var app
    let day: LocalDate
    let refreshed: Date?
    let onShowAccess: () -> Void

    var body: some View {
        LabelSection(tr("health.title")) {
            if let refreshed {
                LabelRow(name: tr("health.refreshed"), value: app.moment(refreshed)).accessibilityIdentifier("activity.refreshed")
                Rule()
            }
            if let limit {
                LabelRow(name: tr("health.history"), value: tr("health.historyFrom", app.display.dayText(limit, year: limit.year != app.today.year)))
                Rule()
            }
            Button(action: onShowAccess) { LabelRow(name: tr("health.whatIsRead"), value: "", opens: true) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("activity.access")
            Rule()
            if case .ready = app.health.state(on: day) { HealthRefreshButton(day: day, title: tr("health.refresh")).padding(.top, Space.m) }
        }
    }

    /// First day on which everything that makes up the burn is open to the diary.
    private var limit: LocalDate? {
        let dates = app.health.snapshot?.readableFrom.filter { $0.key == .activeEnergy || $0.key == .restingEnergy }.values
        return dates?.max().map(app.calendar.localDate(of:))
    }
}

/// Reads the day again, right away and on purpose.
struct HealthRefreshButton: View {
    @Environment(AppModel.self) private var app
    let day: LocalDate
    let title: String

    var body: some View {
        Button(app.health.isReading ? tr("health.refreshing") : title) {
            Task { await app.health.refresh(DayRange(day: day)) }
        }
        .secondaryActionStyle()
        .disabled(app.health.isReading)
        .accessibilityIdentifier("health.refresh")
    }
}
