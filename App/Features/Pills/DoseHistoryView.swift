import SwiftUI
import TrackerDomain

/// Every answer by planned day, with plain counts above. No score and no streak.
struct DoseHistoryView: View {
    @Environment(AppModel.self) private var app
    /// `nil` shows all products.
    let productID: UUID?
    /// Day the list opens at, also when it is older than the usual periods.
    var startsAt: LocalDate?
    @State private var state = LoadState<DoseHistory>.loading
    /// Chosen by the person. Until then the shortest period that reaches the day the list opens at.
    @State private var chosenDays: Int?
    @State private var hasOpened = false

    private struct Subject: Hashable { let product: UUID?, days: Int }

    /// Doses go by the clock of the phone, here as on the Pills tab.
    private var today: LocalDate { app.reminders.today }
    /// One day further back: a report knows when a dose was taken, and one taken after midnight stands under the day before.
    private var daysToStart: Int { startsAt.map { $0.days(until: today) + 2 } ?? 0 }
    private var periods: [Int] { [7, 30, 90] + (daysToStart > 90 ? [daysToStart] : []) }
    private var days: Int { chosenDays ?? periods.first { $0 >= daysToStart } ?? 7 }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { history in
            ScrollViewReader { scroll in
                LabelList {
                    Section {
                        ChoiceRow(
                            options: periods, selection: Binding(get: { days }, set: { chosenDays = $0 }),
                            title: { tr("dose.history.days", $0) }, id: { "history.days.\($0)" }
                        )
                        .listRowSeparator(.hidden)
                    }
                    CountsSection(history: history, isSingle: productID != nil)
                    if history.sections.isEmpty {
                        EmptyNote(tr("dose.history.empty"), hint: tr("dose.history.emptyHint")).listRowSeparator(.hidden).padding(.top, Space.l)
                    }
                    ForEach(history.sections) { day in
                        ListSection(app.display.nearDay(day.date, today: today).capitalizedFirst) {
                            ForEach(day.items) { item in HistoryRow(item: item, showsName: productID == nil) }
                        }
                    }
                }
                .task { await open(at: startsAt, in: history, scroll) }
            }
        }
        .navigationTitle(tr("pills.history"))
        .navigationBarTitleDisplayMode(.inline)
        .reloads(for: Subject(product: productID, days: days), in: app, load)
    }

    /// Once, when the screen appears. For a day without any dose it is the one before it, or the oldest there is.
    private func open(at day: LocalDate?, in history: DoseHistory, _ scroll: ScrollViewProxy) async {
        let section = history.sections.first { section in day.map { section.date <= $0 } == true } ?? history.sections.last
        guard day != nil, !hasOpened, let first = section?.items.first else { return }
        hasOpened = true
        // The list has to know its rows first.
        try? await Task.sleep(for: .milliseconds(50))
        scroll.scrollTo(first.id, anchor: .top)
    }

    private func load() async {
        let productID = productID, clock = app.clock, calendar = app.reminders.calendar
        let patience = app.preferences.reminders.overdueAfterMinutes
        let range = DayRange(start: today.adding(days: 1 - days), end: today.adding(days: 1))
        do {
            state = .loaded(try await app.load {
                try DoseHistory.load(range, productID: productID, now: clock.now, overdueAfterMinutes: patience, calendar: calendar, from: $0)
            })
        } catch {
            state = .failed(PillMessage.text(for: error))
        }
    }
}

/// Doses of a period with the counts of the domain.
nonisolated struct DoseHistory: Sendable {
    enum Item: Sendable, Identifiable {
        /// `unplanned` names an intake that no plan asked for.
        case dose(DoseEvent, unplanned: UnplannedKind?)
        /// Came due and nobody said what happened.
        case unanswered(Occurrence, label: ProductLabel, state: DoseState)

        var id: UUID {
            switch self {
            case .dose(let dose, _): dose.id
            case .unanswered(let occurrence, _, _): occurrence.id
            }
        }
        /// Planned moment, or the actual one for a dose that was not planned.
        var instant: Date {
            switch self {
            case .dose(let dose, _): dose.planned?.instant ?? dose.instant
            case .unanswered(let occurrence, _, _): occurrence.instant
            }
        }
        var name: String {
            switch self {
            case .dose(let dose, _): dose.label.name
            case .unanswered(_, let label, _): label.name
            }
        }
    }

    struct Day: Sendable, Identifiable {
        let date: LocalDate
        let items: [Item]
        var id: LocalDate { date }
    }

    let range: DayRange
    let sections: [Day]
    let counts: AdherenceCounts
    let medication: AdherenceCounts
    let supplements: AdherenceCounts
    /// One entry per product and unit, with the label the doses were recorded with.
    let offSchedule: [AdherenceReport.OffScheduleUnits]

    static func load(
        _ range: DayRange, productID: UUID?, now: Date, overdueAfterMinutes: Int, calendar: ReportingCalendar, from store: StoreEngine
    ) throws -> DoseHistory {
        let products = try store.fetch(MedicationProduct.self).map(\.value).filter { productID == nil || $0.id == productID }
        let labels = Dictionary(products.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        let ledger = try DoseLedger.load(range, calendar: calendar, from: store)
        let report = AdherenceReport(ledger: ledger, range: range, cutoff: now, calendar: calendar)
        let schedules = try store.fetch(ScheduleRevision.self).map(\.value)

        var days: [LocalDate: [Item]] = [:]
        for dose in ledger.doses where labels[dose.productID] != nil {
            let date = dose.planned?.slot.date ?? calendar.localDate(of: dose.instant)
            // The dose of tomorrow, answered tonight, has no other place yet.
            guard range.contains(date) || date >= range.end else { continue }
            days[date, default: []].append(.dose(dose, unplanned: dose.planned == nil
                ? UnplannedKind(of: dose.productID, enteredAt: dose.recordedAt, schedules: schedules) : nil))
        }
        for entry in ledger.unanswered(on: range, by: now) where entry.dose == nil {
            guard let label = labels[entry.occurrence.productID] else { continue }
            days[entry.occurrence.slot.date, default: []].append(.unanswered(
                entry.occurrence, label: label, state: entry.state(at: now, overdueAfterMinutes: overdueAfterMinutes)
            ))
        }
        return DoseHistory(
            range: range,
            sections: days.sorted { $0.key > $1.key }.map { date, items in
                // Doses of one part of the day stand in the same order every day.
                Day(date: date, items: items.sorted { ($0.instant, $0.name, $0.id.uuidString) < ($1.instant, $1.name, $1.id.uuidString) })
            },
            counts: productID.map { report.products[$0]?.counts ?? AdherenceCounts() } ?? report.combined,
            medication: report.counts(for: .medication, among: products),
            supplements: report.counts(for: .supplement, among: products),
            offSchedule: products.flatMap { report.products[$0.id]?.offSchedule ?? [] }
        )
    }
}

/// Counts with their denominator. A period in which nothing was due says so instead of showing zero.
private struct CountsSection: View {
    @Environment(AppModel.self) private var app
    let history: DoseHistory
    let isSingle: Bool

    var body: some View {
        let counts = history.counts
        ListSection(app.display.period(history.range), value: counts.eligible > 0 ? tr("dose.history.planned", counts.eligible) : nil,
                    note: tr("dose.history.note")) {
            if counts.eligible == 0 {
                Text(tr("dose.history.nothingDue")).foregroundStyle(.inkSoft).padding(.vertical, Space.m)
            } else {
                row("taken", counts.taken)
                row("partial", counts.partial)
                row("skipped", counts.skipped)
                row("unlogged", counts.unlogged)
                if !isSingle, history.medication.eligible > 0, history.supplements.eligible > 0 {
                    share("medication", history.medication)
                    share("supplement", history.supplements)
                }
            }
            ForEach(history.offSchedule, id: \.self) { item in
                LabelRow(
                    name: tr("dose.history.offSchedule"), value: app.display.units(item.units, of: item.label),
                    detail: isSingle ? nil : item.label.name
                )
            }
        }
    }

    private func row(_ kind: String, _ count: Int) -> some View {
        LabelRow(name: tr("dose.count.\(kind)"), value: app.display.count(count))
            .accessibilityIdentifier("history.\(kind)")
    }

    private func share(_ category: String, _ counts: AdherenceCounts) -> some View {
        LabelRow(name: tr("dose.history.takenOf.\(category)"), value: tr("dose.history.of", counts.taken, counts.eligible))
    }
}

private struct HistoryRow: View {
    @Environment(AppModel.self) private var app
    let item: DoseHistory.Item
    let showsName: Bool

    var body: some View {
        Button { app.router.present(.dose(item.id)) } label: {
            switch item {
            case .dose(let dose, let unplanned):
                row(
                    dose.label, app.display.hour(planned: dose, phone: app.reminders.deviceZone) ?? unplanned.map { tr("dose.unplanned.\($0.rawValue)") },
                    units: dose.status.isIntake ? app.display.units(dose.units, of: dose.label) : "",
                    [app.display.state(of: dose, today: app.reminders.today, phone: app.reminders.deviceZone), dose.reason, dose.note]
                )
            case .unanswered(let occurrence, let label, let state):
                row(
                    label, app.display.hour(of: occurrence, phone: app.reminders.deviceZone), units: app.display.units(occurrence.units, of: label),
                    [tr("dose.state.\(state.rawValue)")], needsLook: state != .due
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("history.row")
    }

    /// The product leads the list of all of them. In the list of one product, the part of the day does.
    private func row(_ label: ProductLabel, _ when: String?, units: String, _ facts: [String?], needsLook: Bool = false) -> some View {
        let facts = (showsName ? [when] : []) + facts
        return DoseRow(
            name: showsName ? label.name : when ?? label.name, amount: units,
            detail: facts.compactMap(\.self).joined(separator: "\u{00A0}· ").capitalizedFirst, needsLook: needsLook
        )
    }
}
