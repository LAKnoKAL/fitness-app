import SwiftUI
import TrackerDomain

/// Goals by period, with one-off targets and what has ended.
struct GoalsView: View {
    @Environment(AppModel.self) private var app
    @State private var state = LoadState<GoalContent>.loading
    @State private var editor: GoalEditorStart?

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { content in
            LabelList {
                if content.revisions.isEmpty && content.overrides.isEmpty {
                    EmptyNote(tr("goals.empty"), hint: tr("goals.emptyHint")).listRowSeparator(.hidden)
                }
                ForEach(ReportPeriod.allCases, id: \.self) { period in
                    section(tr("goals.per.\(period.rawValue)"), goals(in: content).filter { $0.period == period && $0.metric != .weight }, content)
                }
                // Weight is not an amount per day, so its goals stand together, each with the time it is for.
                section(tr("weight.title"), goals(in: content).filter { $0.metric == .weight }, content, namesPeriods: true)
                oneOffs(content)
                ended(content)
                Section {
                    Button(tr("goals.add"), systemImage: "plus") { editor = .new }.accessibilityIdentifier("goals.add")
                    Button(tr("goals.addOneOff"), systemImage: "calendar") { editor = .oneOff(nil) }
                        .accessibilityIdentifier("goals.addOneOff")
                } header: {
                    ListTitle(tr("goals.new"))
                } footer: {
                    ListNote(tr("goals.hint"))
                }
                .rowActionStyle()
            }
        }
        .navigationTitle(tr("goals.title"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editor) { GoalEditorSheet(start: $0).labelStyles() }
        .reloads(for: 0, in: app, load)
    }

    @ViewBuilder private func section(
        _ title: String, _ keys: [GoalKey], _ content: GoalContent, namesPeriods: Bool = false
    ) -> some View {
        if !keys.isEmpty {
            ListSection(title) { ForEach(keys) { GoalRow(key: $0, content: content, namesPeriod: namesPeriods) } }
        }
    }

    /// Goals in force now or starting later.
    private func goals(in content: GoalContent) -> [GoalKey] {
        keys(in: content).filter { key in
            content.book.history(of: key.metric, period: key.period, in: app.calendar).contains {
                $0.target != nil && ($0.start(in: app.calendar) > app.today || $0 == content.book.current(key, app))
            }
        }
    }

    /// Everything that has or had a target. One-offs without a usual goal belong here once they are over, so that they
    /// can still be found.
    private func keys(in content: GoalContent) -> [GoalKey] {
        let usual = content.revisions.map { GoalKey(metric: $0.metric, period: $0.period) }
        let over = content.overrides.map(\.value).filter { !isAhead($0) }.map { GoalKey(metric: $0.metric, period: $0.period) }
        return Set(usual + over).sorted {
            ($0.metric.order, $0.metric.description, $0.period.order) < ($1.metric.order, $1.metric.description, $1.period.order)
        }
    }

    private func isAhead(_ oneOff: GoalOverride) -> Bool { app.calendar.range(oneOff.period, setFor: oneOff.start).end > app.today }

    @ViewBuilder private func oneOffs(_ content: GoalContent) -> some View {
        let ahead = content.overrides.filter { isAhead($0.value) }
        if !ahead.isEmpty {
            ListSection(tr("goals.oneOffs")) {
                ForEach(ahead) { item in
                    Button { editor = .oneOff(item.value) } label: { OneOffRow(oneOff: item.value, content: content) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("goals.oneOff")
                }
            }
        }
    }

    private func ended(_ content: GoalContent) -> some View {
        let active = Set(goals(in: content))
        return section(tr("goals.ended"), keys(in: content).filter { !active.contains($0) }, content, namesPeriods: true)
    }

    private func load() async {
        do {
            state = .loaded(try await app.load { try GoalContent.load(from: $0) })
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

extension GoalBook {
    /// The version that applies to today's day, week or month.
    func current(_ key: GoalKey, _ app: AppModel) -> GoalRevision? {
        revision(for: key.metric, period: key.period, on: app.calendar.range(key.period, containing: app.today).start)
    }
}

private extension ReportPeriod {
    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

private extension GoalMetric {
    /// Food first in label order, then movement, weight and doses.
    var order: Int {
        switch self {
        case .nutrient(let id): NutrientID.allKnown.firstIndex(of: id) ?? 100
        case .activeEnergy: 200
        case .totalBurnReference: 201
        case .steps: 202
        case .trainingSessions: 203
        case .trainingMinutes: 204
        case .weight: 300
        case .adherence(let product): product == nil ? 400 : 401
        }
    }
}

/// Goal in force, and under it whatever will change or does not add up.
private struct GoalRow: View {
    @Environment(AppModel.self) private var app
    let key: GoalKey
    let content: GoalContent
    /// Where the heading does not say it, two goals for one thing would look the same.
    let namesPeriod: Bool

    var body: some View {
        let text = GoalText(metric: key.metric, display: app.display, productNames: content.productNames)
        let period = namesPeriod && key != GoalKey(metric: .weight, period: .day) ? GoalText.period(key.period, of: key.metric).lowercased() : nil
        let name = [text.name, period].compactMap(\.self).joined(separator: ", ")
        PageLink {
            GoalDetailView(key: key)
        } label: {
            VStack(alignment: .leading, spacing: Space.xs) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Text(name)
                        Spacer(minLength: Space.m)
                        value(text)
                    }
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(name)
                        value(text)
                    }
                }
                ForEach(notes(text), id: \.self) { Text($0).font(.footnote).foregroundStyle(.inkSoft) }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, Space.m)
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier("goal.\(key.metric.description).\(key.period.rawValue)")
    }

    private func value(_ text: GoalText) -> some View {
        Text(text.target(content.book.current(key, app)?.target)).fontWeight(.semibold).monospacedDigit()
    }

    private func notes(_ text: GoalText) -> [String] {
        let versions = content.book.history(of: key.metric, period: key.period, in: app.calendar)
        var notes = versions.filter { $0.start(in: app.calendar) > app.today }.reversed().map {
            tr("goals.fromValue", app.display.dayText($0.start(in: app.calendar)), text.target($0.target).lowercasedFirst)
        }
        let range = app.calendar.range(key.period, containing: app.today)
        if key.period != .day, let rolled = content.book.periodTarget(key.metric, period: key.period, range: range).rolled {
            notes.append(tr("goals.rolledValue", text.format.target(rolled)))
        }
        return notes
    }
}

/// Target for one day, week or month.
struct OneOffRow: View {
    @Environment(AppModel.self) private var app
    let oneOff: GoalOverride
    let content: GoalContent
    var showsName = true

    var body: some View {
        let text = GoalText(metric: oneOff.metric, display: app.display, productNames: content.productNames)
        let period = app.display.period(app.calendar.range(oneOff.period, setFor: oneOff.start))
        LabelRow(
            name: period, value: text.target(oneOff.target),
            detail: [showsName ? text.name : nil, oneOff.note].compactMap(\.self).joined(separator: ". "), opens: showsName
        )
    }
}
