import SwiftUI
import TrackerDomain

/// Body weight as a trend. Single measurements swing with water and food, so the mean of seven days leads.
struct WeightView: View {
    @Environment(AppModel.self) private var app
    @State private var state = LoadState<WeightContent>.loading
    @State private var period = WeightPeriod.month
    @State private var showsAllEntries = false
    @State private var corrected: Versioned<WeightEntry>?
    @State private var failure: String?

    /// Enough for two weeks of daily weighing. The switch for Apple Health stays within reach below them.
    private static let newestEntries = 14

    private struct Subject: Hashable { let readsHealth: Bool, refreshed: Date? }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { content in
            LabelList {
                if content.items.isEmpty {
                    NoWeights(period: $period).listRowSeparator(.hidden)
                } else {
                    WeightSummary(content: content, period: $period).listRowSeparator(.hidden)
                    if let outlook = content.trend.outlook(endingOn: app.today) { OutlookSection(outlook: outlook) }
                    if let failure { Notice(.problem, failure) }
                    entries(content)
                }
                HealthWeightSection(period: period)
            }
        }
        .navigationTitle(tr("weight.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(tr("weight.add")) { app.router.present(.weightEntry) }
                .accessibilityLabel(tr("weight.log"))
                .accessibilityIdentifier("weight.log")
        }
        .sheet(item: $corrected) { WeightEntrySheet(correcting: $0, unit: app.preferences.massUnit).labelStyles() }
        .reloads(for: Subject(readsHealth: app.health.readsWeight, refreshed: app.health.snapshot?.lastRefresh), in: app, load)
        .readsHealth(for: app.health.readsWeight ? period.rangeToRead(endingOn: app.today) : nil, in: app)
    }

    private func entries(_ content: WeightContent) -> some View {
        let repeated = Set(content.trend.days.filter { $0.measurements > 1 }.map(\.date)), counted = Set(content.trend.days.map(\.entryID))
        return ListSection(tr("weight.entries"), note: tr(app.health.readsWeight ? "weight.entriesHintHealth" : "weight.entriesHint")) {
            ForEach(showsAllEntries ? content.items : Array(content.items.prefix(Self.newestEntries))) { item in
                let day = app.calendar.localDate(of: item.entry.instant)
                // Only a scale knows the hour, and it only tells two measurements of one day apart.
                let hour = item.entry.source == .health && repeated.contains(day) ? app.display.time(item.entry.instant) : nil
                let row = LabelRow(
                    name: app.display.dayTitle(day, today: app.today), value: app.display.bodyWeight(item.entry.kilograms),
                    detail: [
                        hour, tr("weight.source.\(item.entry.source.rawValue)"), counted.contains(item.id) ? nil : tr("weight.notCounted"),
                    ].compactMap(\.self).joined(separator: ", "),
                    opens: item.stored != nil, keepsArrowSpace: content.items.contains { $0.stored != nil }
                )
                Group {
                    if let stored = item.stored { Button { corrected = stored } label: { row }.buttonStyle(.plain) } else { row }
                }
                .accessibilityIdentifier("weight.entry.\(item.entry.source.rawValue)")
                .swipeActions {
                    if let stored = item.stored {
                        Button(tr("weight.delete")) { Task { await delete(stored) } }.tint(Theme.clay)
                    }
                }
            }
            if !showsAllEntries, content.items.count > Self.newestEntries {
                Button(tr("weight.showAll", app.display.count(content.items.count))) { showsAllEntries = true }
                    .rowActionStyle()
                    .accessibilityIdentifier("weight.showAll")
            }
        }
    }

    private func delete(_ entry: Versioned<WeightEntry>) async {
        let subject = app.display.bodyWeight(entry.value.kilograms)
        do {
            try await app.update { _ in
                var transaction = DiaryTransaction(action: .deleteWeight, subject: subject)
                try transaction.delete(entry)
                return transaction
            }
            failure = nil
        } catch {
            failure = UserMessage.text(for: error)
        }
    }

    private func load() async {
        let health = app.health.weights, today = app.today, calendar = app.calendar
        do {
            state = .loaded(try await app.load {
                try WeightContent.load(health: health, today: today, calendar: calendar, from: $0)
            })
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

/// Nothing to show. With weights from Health that is true for the chosen period only, so the way to older ones stays.
private struct NoWeights: View {
    @Environment(AppModel.self) private var app
    @Binding var period: WeightPeriod

    var body: some View {
        let unread = app.health.unreadWeights(in: period.rangeToRead(endingOn: app.today))
        VStack(alignment: .leading, spacing: Space.l) {
            if let unread, app.health.problem == nil {
                HStack(spacing: Space.m) {
                    ProgressView()
                    Text(unread).foregroundStyle(.inkSoft)
                }
            } else {
                EmptyNote(unread ?? tr(app.health.readsWeight ? "weight.periodEmpty" : "weight.empty"), hint: tr("weight.emptyHint")) {
                    Button(tr("weight.log")) { app.router.present(.weightEntry) }.secondaryActionStyle()
                }
            }
            if app.health.readsWeight { PeriodButtons(period: $period) }
        }
        .padding(.vertical, Space.m)
    }
}

/// How far back the chart looks and Health is read.
private struct PeriodButtons: View {
    @Binding var period: WeightPeriod

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s) { buttons }
            VStack(alignment: .leading, spacing: Space.s) { buttons }
        }
    }

    private var buttons: some View {
        ForEach(WeightPeriod.allCases) { option in
            Button(tr("weight.period.\(option.rawValue)")) { period = option }
                .buttonStyle(ChoiceButtonStyle(isChosen: option == period))
                .accessibilityAddTraits(option == period ? .isSelected : [])
                .accessibilityIdentifier("weight.period.\(option.rawValue)")
        }
    }
}

/// What the last two weeks would lead to. Closed until somebody asks, and apart from everything that was measured.
private struct OutlookSection: View {
    @Environment(AppModel.self) private var app
    let outlook: WeightOutlook

    var body: some View {
        Section {
            DisclosureGroup(tr("weight.outlook")) {
                LabelRow(name: tr("weight.outlookMean", WeightOutlook.weeks), value: range)
                    .accessibilityIdentifier("weight.outlookRange")
                FootNote(tr("weight.outlookHint")).fontWeight(.regular).padding(.bottom, Space.m)
            }
            .labelDisclosure()
        }
    }

    private var range: String {
        app.display.bodyWeight(outlook.kilograms.lowerBound, unit: false) + "–" + app.display.bodyWeight(outlook.kilograms.upperBound)
    }
}

/// The trend in one number, what changed since the week before, and the picture of it.
private struct WeightSummary: View {
    @Environment(AppModel.self) private var app
    let content: WeightContent
    @Binding var period: WeightPeriod

    var body: some View {
        let window = content.trend.window(endingOn: app.today), plot = WeightPlot(
            content, over: period.range(endingOn: app.today), unit: app.preferences.massUnit
        )
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: 0) {
                Text(window.mean == nil ? tr("weight.latest", latestDay) : tr("weight.trend")).font(.headline)
                HeroNumber(
                    text: app.display.bodyWeight(window.mean ?? content.items.first?.entry.kilograms, unit: false),
                    unit: app.preferences.massUnit.weightName
                )
                .accessibilityIdentifier("weight.trend")
                Rule(weight: .heavy)
                VStack(alignment: .leading, spacing: Space.xs) {
                    ForEach(notes(window), id: \.self) { Text($0) }
                }
                .padding(.top, Space.s)
            }
            VStack(alignment: .leading, spacing: Space.m) {
                PeriodButtons(period: $period)
                if plot.entries.isEmpty {
                    Text(app.health.unreadWeights(in: period.range(endingOn: app.today)) ?? tr("weight.periodEmpty")).foregroundStyle(.inkSoft)
                } else {
                    WeightChart(plot: plot)
                }
            }
        }
        .padding(.vertical, Space.s)
    }

    private var latestDay: String {
        content.items.first.map { app.display.dayTitle(app.calendar.localDate(of: $0.entry.instant), today: app.today).lowercased() } ?? ""
    }

    /// Days behind the number first, then the comparison with the week before.
    private func notes(_ window: WeightWindow) -> [String] {
        guard window.mean != nil else {
            return [app.health.unreadWeights(in: window.range) ?? tr("weight.trendMissing", window.observedDays)]
        }
        let days = tr("weight.observed", app.display.period(window.range), window.observedDays)
        guard let change = content.trend.recentChange(endingOn: app.today) else { return [days, tr("weight.change.unknown")] }
        let text = change.direction == .steady
            ? tr("weight.change.steady")
            : tr("weight.change.\(change.direction.rawValue)", app.display.bodyWeight(change.kilograms.magnitude))
        return [text, days] + (change.isNoticeable ? [tr("weight.noticeable")] : [])
    }
}

/// Weight from Health is a choice of its own, off until somebody turns it on.
private struct HealthWeightSection: View {
    @Environment(AppModel.self) private var app
    let period: WeightPeriod
    /// What was just tapped, until the question of iOS is answered.
    @State private var pending: Bool?
    @State private var failure: String?

    private var foundNothing: Bool {
        app.health.readsWeight && app.health.weights.isEmpty && app.health.unreadWeights(in: period.rangeToRead(endingOn: app.today)) == nil
    }

    var body: some View {
        if app.health.isAvailable {
            Section {
                Toggle(tr("weight.readHealth"), isOn: Binding(get: { pending ?? app.health.readsWeight }, set: change))
                    .disabled(pending != nil)
                    .accessibilityIdentifier("weight.health")
                if let failure { Notice(.problem, failure) }
                if app.health.readsWeight { status }
            } header: {
                ListTitle(tr("health.title"))
            } footer: {
                ListNote(tr("weight.healthHint"))
            }
        }
    }

    /// When the last read worked, why the newest one did not, and the way to read again.
    @ViewBuilder private var status: some View {
        if foundNothing { Text(tr("weight.healthNothing")).font(.subheadline).foregroundStyle(.inkSoft).padding(.vertical, Space.s) }
        if let refreshed = app.health.snapshot?.lastRefresh {
            LabelRow(name: tr("health.refreshed"), value: app.moment(refreshed)).accessibilityIdentifier("weight.refreshed")
        }
        if let problem = app.health.problem {
            Notice(.caution, problem.text, actionTitle: tr("common.retry"), action: refresh).padding(.vertical, Space.s)
        } else {
            Button(tr(app.health.isReading ? "health.refreshing" : "health.refresh"), action: refresh)
                .rowActionStyle()
                .disabled(app.health.isReading)
                .accessibilityIdentifier("weight.refresh")
        }
    }

    private func refresh() { Task { await app.health.refresh(period.rangeToRead(endingOn: app.today)) } }

    private func change(_ reads: Bool) {
        pending = reads
        Task {
            defer { pending = nil }
            do {
                try await app.health.setReadsWeight(reads, in: app)
                failure = nil
            } catch {
                failure = HealthModel.Problem(error).text
            }
        }
    }
}
