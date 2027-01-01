import SwiftUI
import TrackerDomain

/// One goal: what applies now, what it was before, and the ways to change it. Past days keep the goal they had.
struct GoalDetailView: View {
    @Environment(AppModel.self) private var app
    let key: GoalKey
    @State private var state = LoadState<Content>.loading
    @State private var editor: GoalEditorStart?
    @State private var isEnding = false
    @State private var failure: String?

    private struct Content {
        let goals: GoalContent
        /// Both ways of counting the current week or month, as the report engine sees them.
        let target: TargetReport?
    }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { content in
            let text = GoalText(metric: key.metric, display: app.display, productNames: content.goals.productNames)
            let current = content.goals.book.current(key, app)
            LabelList {
                Section {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title(of: current?.target)).font(.headline)
                        if let target = current?.target {
                            HeroNumber(text: text.format.target(target, unit: false), unit: text.unit).accessibilityIdentifier("goal.value")
                            Text(tr("goals.since", app.display.dayText(current!.start(in: app.calendar), year: true))).foregroundStyle(.inkSoft)
                        } else {
                            Text(tr("goals.none")).font(.title2.weight(.bold)).accessibilityIdentifier("goal.value")
                        }
                    }
                    .padding(.bottom, Space.l)
                    .listRowSeparator(.hidden)
                }
                if let target = content.target { sums(target, text) }
                actions(current)
                if let failure { Notice(.problem, failure) }
                history(content.goals, text, current)
                oneOffs(content.goals)
            }
            .navigationTitle(text.name)
        }
        .navigationBarTitleDisplayMode(.inline)
        // Goals end here, and a page opened by a plain link has no bar that offers to take it back.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let offer = app.undoOffer { UndoBanner(offer: offer).padding(.horizontal, Space.l).padding(.vertical, Space.s) }
        }
        .animation(.snappy, value: app.undoOffer)
        .sheet(item: $editor) { GoalEditorSheet(start: $0).labelStyles() }
        .confirmationDialog(tr("goals.endQuestion"), isPresented: $isEnding, titleVisibility: .visible) {
            ForEach(endings, id: \.0) { day, title in
                Button(title, role: .destructive) { Task { await end(from: day) } }
            }
        } message: {
            Text(tr("goals.endEffect"))
        }
        .reloads(for: key, in: app, load)
    }

    /// "На тиждень, не менше": whether the number is a floor or a ceiling. A range says it itself.
    private func title(of target: GoalTarget?) -> String {
        let style = target.flatMap { $0.style == .range ? nil : tr("goals.style.\($0.style.rawValue)").lowercased() }
        return [GoalText.period(key.period, of: key.metric), style].compactMap(\.self).joined(separator: ", ")
    }

    @ViewBuilder private func sums(_ target: TargetReport, _ text: GoalText) -> some View {
        if let rolled = target.rolled {
            Section {
                LabelRow(
                    name: tr("goals.rolled"), value: text.format.target(rolled),
                    detail: MetricFormat.joined(tr("goals.rolledDays", target.rolledDays), GoalText.rolledNote(target, text.format))
                )
                if let explicit = target.explicit { LabelRow(name: GoalText.period(key.period, of: key.metric), value: text.format.target(explicit)) }
            } header: {
                ListTitle(tr("goals.now.\(key.period.rawValue)"))
            } footer: {
                if target.explicit != nil { ListNote(tr("goals.notAdded")) }
            }
        }
    }

    private func actions(_ current: GoalRevision?) -> some View {
        Section {
            Button(GoalText.changeTitle(of: key.metric, isSet: current?.target != nil), systemImage: "pencil") {
                editor = .change(key.metric, key.period)
            }
            .accessibilityIdentifier("goal.change")
            Button(tr("goals.oneOff.\(key.period.rawValue)"), systemImage: "calendar") {
                editor = .oneOff(nil, key.metric, key.period)
            }
            .accessibilityIdentifier("goal.oneOff")
            if current?.target != nil {
                Button(tr("goals.end"), systemImage: "stop.circle", role: .destructive) { isEnding = true }
                    .accessibilityIdentifier("goal.end")
            }
        }
        .rowActionStyle()
    }

    @ViewBuilder private func history(_ goals: GoalContent, _ text: GoalText, _ current: GoalRevision?) -> some View {
        let versions = goals.book.history(of: key.metric, period: key.period, in: app.calendar)
        // A goal that was only ever set for single days has no history of its own.
        if !versions.isEmpty {
            Section {
                ForEach(versions) { revision in
                    let start = revision.start(in: app.calendar)
                    LabelRow(
                        name: tr("goals.from", app.display.dayText(start, year: start.year != app.today.year)),
                        value: text.target(revision.target), detail: detail(revision, isCurrent: revision == current), isStrong: revision == current
                    )
                    .accessibilityIdentifier("goal.version")
                    if start > app.today {
                        TaskButton(tr("goals.cancelChange", app.display.dayText(start))) { await cancel(revision) }
                            .rowActionStyle()
                            .accessibilityIdentifier("goal.cancelChange")
                    }
                }
            } header: {
                ListTitle(tr("goals.history"))
            } footer: {
                ListNote(tr("goals.historyHint"))
            }
        }
    }

    private func detail(_ revision: GoalRevision, isCurrent: Bool) -> String? {
        if isCurrent { return tr("goals.inForce") }
        if revision.start(in: app.calendar) > app.today { return tr("goals.ahead") }
        return switch revision.provenance {
        case .user: nil
        case .onboardingPreset: tr("goals.fromOnboarding")
        case .imported: tr("evidence.imported")
        }
    }

    @ViewBuilder private func oneOffs(_ goals: GoalContent) -> some View {
        let items = goals.overrides.map(\.value).filter { $0.metric == key.metric && $0.period == key.period }.reversed()
        if !items.isEmpty {
            ListSection(tr("goals.oneOffs")) {
                ForEach(Array(items)) { OneOffRow(oneOff: $0, content: goals, showsName: false) }
            }
        }
    }

    // MARK: Changes

    /// A goal can end with the period that is running or with the next one, never in the past.
    private var endings: [(LocalDate, String)] {
        let range = app.calendar.range(key.period, containing: app.today)
        return [(range.start, tr("goals.endNow.\(key.period.rawValue)")), (range.end, tr("goals.endNext.\(key.period.rawValue)"))]
    }

    private func end(from day: LocalDate) async {
        guard let goals = state.value?.goals else { return }
        let subject = GoalText(metric: key.metric, display: app.display, productNames: goals.productNames).journalName
        let revision = GoalRevision(metric: key.metric, period: key.period, target: nil, effectiveFrom: day, createdAt: app.clock.now)
        await save { _ in
            var transaction = DiaryTransaction(action: .removeGoal, subject: subject)
            try transaction.create(revision)
            return transaction
        }
    }

    /// A change that has not started yet leaves no trace in any day, so it can go completely.
    private func cancel(_ revision: GoalRevision) async {
        let calendar = app.calendar
        await save { try revision.cancellation(from: $0, calendar: calendar) }
    }

    private func save(_ plan: @escaping @Sendable (StoreEngine) throws -> DiaryTransaction?) async {
        do {
            try await app.update(plan)
            failure = nil
        } catch {
            failure = UserMessage.text(for: error)
        }
    }

    private func load() async {
        do {
            let goals = try await app.load { try GoalContent.load(from: $0) }
            var target: TargetReport?
            if key.period != .day, let scope = ReportScope(rawValue: key.period.rawValue) {
                target = try await app.report(ReportPage(scope: scope, day: app.today)).report[key.metric.reportMetric]?.target
            }
            state = .loaded(Content(goals: goals, target: target))
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}
