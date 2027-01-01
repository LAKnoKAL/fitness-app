import SwiftUI
import TrackerDomain

/// One dose: a planned one, one taken as needed, or one that is already recorded and may need a correction.
/// Whose identifier is given decides which. Nothing is recorded until the button at the bottom is tapped.
struct DoseSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    private let id: UUID
    @State private var state = LoadState<DoseSubject>.loading
    /// The button on the alert that opened this sheet.
    @State private var action: ReminderAction?
    /// Keeps the answered dose from turning into its record while the sheet slides away.
    @State private var isDone = false

    /// The identifier of a planned dose, a product or a recorded dose.
    init(occurrenceID: UUID) { id = occurrenceID }

    var body: some View {
        NavigationStack {
            LoadView(state: state, retry: { Task { await load() } }) { subject in
                if let closed = subject.closed {
                    ClosedDose(subject: subject, closed: closed)
                } else {
                    DoseForm(subject: subject, action: action, time: time(of: subject)) {
                        isDone = true
                        dismiss()
                    }
                    .id(subject.version)
                }
            }
            .navigationTitle(state.value?.label.name ?? tr("dose.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("common.close")) { dismiss() }.accessibilityIdentifier("dose.close")
                }
            }
        }
        .reloads(for: id, in: app, load)
    }

    private func time(of subject: DoseSubject) -> IntakeTime {
        IntakeTime(
            planned: subject.occurrence, recorded: subject.recorded?.value, now: app.clock.now, phone: app.reminders.deviceZone,
            preferences: app.preferences.reminders
        )
    }

    private func load() async {
        guard !isDone else { return }
        let id = id, clock = app.clock, zone = app.reminders.deviceZone
        if let chosen = app.reminders.takeChosenAction(for: id) { action = chosen }
        do {
            state = .loaded(try await app.load { try DoseSubject.load(id, from: $0, clock: clock, zoneID: zone.identifier) })
        } catch {
            state = .failed(PillMessage.text(for: error))
        }
    }
}

/// What the sheet is about, with everything a person needs to see before answering.
nonisolated struct DoseSubject: Sendable {
    /// A planned dose that no longer counts.
    enum Closed: Sendable {
        case cancelled
        /// Another dose took its place after the schedule was edited.
        case replaced(by: UUID?)
    }

    let prompt: DosePrompt
    let recorded: Versioned<DoseEvent>?
    var closed: Closed?
    /// False when the schedule has no alerts, so there is nothing to bring back later.
    var hasAlerts = false
    /// The dose itself falls into a break of its schedule.
    var isInPause = false
    /// It was due before the break that runs now. Neither rings an alert, while a dose after the break does.
    var isBeforePause = false
    var isPaused: Bool { isInPause || isBeforePause }
    /// The recorder would still put the alert off.
    var canSnooze = false
    /// How to call an intake without a plan.
    var unplanned = UnplannedKind.noSchedule
    /// Removing the record puts units back into the counted package.
    var returnsToStock = false
    /// Last count of the package. Whatever was taken before is not subtracted.
    var countedAt: Date?
    /// Earlier answers and put off alerts, without the answer that counts now.
    var past: [DoseStep] = []

    var product: MedicationProduct { prompt.product }
    var occurrence: Occurrence? { prompt.occurrence }
    /// The label a dose was recorded with. A new package does not change what was taken from the old one.
    var label: ProductLabel { recorded?.value.label ?? product.label }

    /// A new version starts the form afresh. Reloads that change nothing leave it alone.
    struct Version: Hashable { let revision: Int?, instant: Date?, snoozedUntil: Date? }
    var version: Version {
        Version(revision: recorded?.revision, instant: occurrence?.instant, snoozedUntil: occurrence?.snoozedUntil)
    }

    static func load(_ id: UUID, from store: StoreEngine, clock: any TimeSource, zoneID: String) throws -> DoseSubject {
        let recorder = DoseRecorder(reader: store, clock: clock, zoneID: zoneID)
        var subject: DoseSubject
        if let occurrence = try store.find(Occurrence.self, id)?.value {
            subject = DoseSubject(
                prompt: try recorder.prompt(for: id), recorded: try occurrence.doseID.flatMap { try store.find(DoseEvent.self, $0) }
            )
            subject.closed = try closed(id, recorder)
        } else if let dose = try store.find(DoseEvent.self, id) {
            // A planned dose shows its plan as well.
            let planned = try dose.value.planned.flatMap { try store.find(Occurrence.self, $0.occurrenceID) }
            let prompt = try planned.map { try recorder.prompt(for: $0.id) } ?? recorder.promptAsNeeded(dose.value.productID)
            subject = DoseSubject(prompt: prompt, recorded: dose)
        } else {
            subject = DoseSubject(prompt: try recorder.promptAsNeeded(id), recorded: nil)
        }
        try subject.addSchedule(from: store, recorder)
        try subject.addPast(from: store)
        return subject
    }

    /// Pauses and the wish for alerts are those of the latest version, also for a dose that an earlier one planned.
    private mutating func addSchedule(from store: StoreEngine, _ recorder: DoseRecorder) throws {
        let now = recorder.clock.now
        let schedules = try store.fetch(ScheduleRevision.self, RecordQuery(group: product.id)).map(\.value)
        unplanned = UnplannedKind(of: product.id, enteredAt: recorded?.value.recordedAt ?? now, schedules: schedules)
        guard let occurrence, recorded == nil else { return }
        let latest = schedules.filter { $0.scheduleID == occurrence.slot.scheduleID }.max { $0.revision < $1.revision }
        // An edit that starts tomorrow leaves tonight's alert alone.
        hasAlerts = ScheduleRevision.wantsAlerts(
            for: occurrence.instant, in: schedules.filter { $0.scheduleID == occurrence.slot.scheduleID }, at: now
        )
        isInPause = latest?.isPaused(at: occurrence.instant) == true
        isBeforePause = occurrence.instant <= now && latest?.isPaused(at: now) == true
        let alert = max(now, occurrence.instant).addingTimeInterval(60)
        canSnooze = !isPaused && closed == nil && (try? recorder.snooze(occurrence.id, until: alert)) != nil
    }

    private mutating func addPast(from store: StoreEngine) throws {
        let entries = try store.fetch(StockEntry.self, RecordQuery(group: product.id)).map(\.value)
        countedAt = StockLevel(product: product, entries: entries, doses: [])?.countedAt
        guard let dose = recorded?.value else {
            past = try store.steps(ofDose: nil, occurrenceID: occurrence?.id)
            return
        }
        past = try store.steps(ofDose: dose.id, occurrenceID: dose.planned?.occurrenceID)
        if let current = past.lastIndex(where: { if case .answered = $0.kind { true } else { false } }) { past.remove(at: current) }
        // What was taken before the last count was already missing from the package then.
        returnsToStock = dose.status.isIntake && countedAt.map { $0 <= dose.instant } == true
    }

    /// The package was counted later on that day. Only the person knows whether this dose was missing from it already.
    func isBeforeCount(_ moment: Date, _ calendar: ReportingCalendar) -> Bool {
        countedAt.map { moment < $0 && calendar.localDate(of: moment) == calendar.localDate(of: $0) } ?? false
    }

    /// The recorder knows whether a dose still belongs to the plan and what replaced it.
    private static func closed(_ id: UUID, _ recorder: DoseRecorder) throws -> Closed? {
        do {
            _ = try recorder.record(.skipped, for: id)
            return nil
        } catch DoseError.cancelled {
            return .cancelled
        } catch DoseError.superseded(_, let replacement) {
            return .replaced(by: replacement)
        }
    }
}

/// A dose from an earlier version of the schedule. It cannot be recorded, and an old alert may still point to it.
private struct ClosedDose: View {
    @Environment(AppModel.self) private var app
    let subject: DoseSubject
    let closed: DoseSubject.Closed

    var body: some View {
        LabelPage {
            switch closed {
            case .cancelled:
                EmptyNote(tr("dose.closed.cancelled"), hint: tr("dose.closed.cancelledHint")) { list }
            case .replaced(let replacement):
                EmptyNote(tr("dose.closed.replaced"), hint: tr("dose.closed.replacedHint")) {
                    if let replacement {
                        Button(tr("dose.closed.openNew")) { app.router.present(.dose(replacement)) }.secondaryActionStyle()
                    } else {
                        list
                    }
                }
            }
        }
    }

    private var list: some View {
        Button(tr("dose.closed.openList")) { app.router.show(.pills) }.secondaryActionStyle()
    }
}
