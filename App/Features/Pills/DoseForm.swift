import SwiftUI
import TrackerDomain

/// The answer to one dose: how much, when, or why not.
struct DoseForm: View {
    @Environment(AppModel.self) private var app
    let subject: DoseSubject
    let onDone: () -> Void

    enum Answer: String, CaseIterable { case taken, snooze, skipped, unknown }

    @State private var answer: Answer
    @State private var units: Rational?
    @State private var time: IntakeTime
    @State private var reason: String
    @State private var note: String
    @State private var snoozeMinutes: Int?
    @State private var failure: String?
    @State private var isWithdrawing = false
    /// One operation for the whole life of the form, so a second tap repeats the first one.
    @State private var operationID = UUID()

    init(subject: DoseSubject, action: ReminderAction?, time: IntakeTime, onDone: @escaping () -> Void) {
        self.subject = subject
        self.onDone = onDone
        let recorded = subject.recorded?.value
        _answer = State(initialValue: Self.answer(for: recorded, action))
        _units = State(initialValue: recorded?.status.isIntake == true ? recorded?.units : subject.prompt.requestedUnits)
        _time = State(initialValue: time)
        _reason = State(initialValue: recorded?.reason ?? "")
        _note = State(initialValue: recorded?.note ?? "")
    }

    private static func answer(for recorded: DoseEvent?, _ action: ReminderAction?) -> Answer {
        switch recorded?.status {
        case .taken, .partial: .taken
        case .skipped: .skipped
        case .closedUnlogged: .unknown
        case nil: action == .skip ? .skipped : action == .snooze ? .snooze : .taken
        }
    }

    private var phone: TimeZone { app.reminders.deviceZone }
    private var now: Date { app.reminders.moment }

    var body: some View {
        LabelList {
            Section {
                DoseHead(subject: subject)
                DoseFacts(subject: subject, now: now)
            }
            // Without a choice the heading still says where the facts end and the form begins.
            ListSection(tr(subject.recorded == nil ? "dose.answer" : "dose.answer.change")) {
                if answers.count > 1 { AnswerPicker(answers: answers, answer: $answer).listRowSeparator(.hidden) }
            }
            details
            if let failure { Notice(.problem, failure).accessibilityIdentifier("dose.failure") }
            if subject.recorded != nil {
                Section {
                    Button(tr("dose.withdraw"), systemImage: "arrow.uturn.backward", role: .destructive) { isWithdrawing = true }
                        .rowActionStyle()
                        .accessibilityIdentifier("dose.withdraw")
                } footer: {
                    ListNote(withdrawHint)
                }
                .continuesList()
            }
            if !subject.past.isEmpty { PastSection(steps: subject.past) }
        }
        .bottomAction {
            TaskButton(actionTitle) { await save() }
                .disabled(!canSave)
                .accessibilityIdentifier("dose.save")
        }
        .confirmationDialog(tr("dose.withdrawQuestion"), isPresented: $isWithdrawing, titleVisibility: .visible) {
            Button(tr("dose.withdrawConfirm"), role: .destructive) { Task { await withdraw() } }
        }
    }

    // MARK: Answers

    /// Only what makes sense for this dose. An intake that was not planned cannot be skipped, nobody can already have
    /// forgotten a dose that is still ahead, and an alert that cannot ring is not offered.
    private var answers: [Answer] {
        guard let occurrence = subject.occurrence else { return [.taken] }
        return [.taken] + (subject.canSnooze ? [.snooze] : []) + [.skipped] + (occurrence.instant <= now ? [.unknown] : [])
    }

    @ViewBuilder private var details: some View {
        switch answer {
        case .taken:
            Section {
                UnitsRow(title: tr("dose.amount"), label: subject.label, units: $units).accessibilityIdentifier("dose.units")
                TimeChoice(time: $time, now: now)
                WordsField(title: tr("dose.note"), text: $note)
            } footer: {
                if amountHint != nil || countHint != nil {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        if let hint = amountHint { FootNote(hint) }
                        if let hint = countHint { FootNote(hint).accessibilityIdentifier("dose.beforeCount") }
                    }
                    .listNote()
                    // The button to take the record back begins with a line.
                    .padding(.bottom, Space.s)
                }
            }
        case .snooze:
            SnoozeChoice(
                minutes: $snoozeMinutes, start: snoozeStart, zoneID: phone.identifier, hasAlerts: subject.hasAlerts
            )
        case .skipped:
            Section {
                WordsField(title: tr("dose.reason"), text: $reason, id: "dose.reason")
                ChoiceRow(
                    options: ["notWithMe", "ranOut", "unwell", "doctor"].map { tr("dose.reason.\($0)") }, selection: $reason,
                    title: \.capitalizedFirst, id: { "dose.reason." + $0 }
                )
                .padding(.vertical, Space.s)
                .listRowSeparator(.hidden)
            } footer: {
                ListNote(tr("dose.skipHint")).padding(.bottom, Space.s)
            }
        case .unknown:
            Section {} footer: { ListNote(tr(subject.returnsToStock ? "dose.unknownHint.stock" : "dose.unknownHint")).padding(.bottom, Space.s) }
        }
    }

    /// States the difference from the plan and leaves the judgement to the person.
    private var amountHint: String? {
        guard let units, units.isPositive else { return tr("dose.problem.amount") }
        guard let planned = subject.occurrence?.units, units != planned else { return nil }
        return tr(units < planned ? "dose.lessThanPlanned" : "dose.moreThanPlanned", app.display.units(planned, of: subject.label))
    }

    /// "In the morning" is stored as the usual hour, and that can lie before a count of the same day.
    private var countHint: String? {
        guard time.hasChanged(at: now), let moment = time.moment(at: now)?.instant, let counted = subject.countedAt,
              subject.isBeforeCount(moment, time.calendar) else { return nil }
        return tr("dose.beforeCount", app.display.time(counted, in: phone.identifier))
    }

    /// The package gets something back only when something was taken from it.
    private var withdrawHint: String {
        if subject.occurrence == nil { return tr(subject.returnsToStock ? "dose.withdrawHint.stock" : "dose.withdrawHint") }
        return tr(subject.returnsToStock ? "dose.withdrawHint.plannedStock" : "dose.withdrawHint.planned")
    }

    // MARK: Saving

    /// A dose cannot come back before its own time.
    private var snoozeStart: Date { max(now, subject.occurrence?.instant ?? now) }
    private var minutes: Int { snoozeMinutes ?? app.preferences.reminders.snoozeMinutes }
    private var snoozeUntil: Date { snoozeStart.addingTimeInterval(Double(minutes) * 60) }

    private var canSave: Bool {
        switch answer {
        case .taken: units?.isPositive == true && hasChanged
        case .snooze: subject.hasAlerts && app.reminders.authorization?.canDeliver == true
        case .skipped, .unknown: hasChanged
        }
    }

    private var hasOtherAnswer: Bool { answer != Self.answer(for: subject.recorded?.value, nil) }

    private var hasChanged: Bool {
        guard let recorded = subject.recorded?.value, !hasOtherAnswer else { return true }
        return (answer == .taken && (units != recorded.units || time.hasChanged(at: now)))
            || reason != (recorded.reason ?? "") || note != (recorded.note ?? "")
    }

    /// Names what will be stored. A correction that leaves the answer and its time alone is only a change.
    private var actionTitle: String {
        switch answer {
        case .taken:
            if !time.hasChanged(at: now) { return tr("dose.saveChange") }
            return time.choice == .now
                ? tr("dose.takenNow") : tr("dose.takenIn", app.display.moment(of: time, today: app.reminders.today).lowercasedFirst)
        case .snooze: return tr("dose.remindAt", app.display.time(snoozeUntil, in: phone.identifier))
        case .skipped: return tr(hasOtherAnswer ? "dose.saveSkip" : "dose.saveChange")
        case .unknown: return tr(hasOtherAnswer ? "dose.saveUnknown" : "dose.saveChange")
        }
    }

    private func save() async {
        let subject = subject, clock = app.clock, operationID = operationID, now = app.clock.now
        let answer = answer, units = units, note = note.trimmed, reason = reason.trimmed, until = snoozeUntil
        let zoneID = answer == .taken ? time.zoneID(phone: phone) : phone.identifier
        // An answer other than an intake carries the moment it was given. `nil` keeps the moment that is recorded.
        let changesMoment = answer == .taken ? time.hasChanged(at: now) : hasOtherAnswer
        let moment = changesMoment ? (answer == .taken ? time.moment(at: now) : nil) ?? (now, nil) : nil
        do {
            let receipt = try await app.update { store in
                let recorder = DoseRecorder(reader: store, clock: clock, zoneID: zoneID)
                let given: DoseAnswer = switch answer {
                case .taken, .snooze: .taken(units: units)
                case .skipped: .skipped
                case .unknown: .unknown
                }
                if let recorded = subject.recorded {
                    return try recorder.correct(
                        recorded.id, to: given, at: moment?.instant, part: moment?.part, reason: answer == .skipped ? reason : "", note: note,
                        expecting: recorded.revision, operationID: operationID
                    )
                }
                guard let occurrence = subject.occurrence else {
                    return try recorder.recordAsNeeded(
                        subject.product.id, units: units ?? 0, at: moment?.instant, part: moment?.part, note: note.isEmpty ? nil : note,
                        operationID: operationID
                    )
                }
                if answer == .snooze { return try recorder.snooze(occurrence.id, until: until) }
                return try recorder.record(
                    given, for: occurrence.id, at: moment?.instant, part: moment?.part,
                    reason: answer == .skipped && !reason.isEmpty ? reason : nil, note: answer == .taken && !note.isEmpty ? note : nil
                )
            }
            // Answered in the meantime, from an alert for example. The sheet reloads and shows that answer.
            if receipt == nil { failure = tr("dose.alreadyRecorded") } else { onDone() }
        } catch {
            failure = PillMessage.text(for: error)
        }
    }

    private func withdraw() async {
        guard let recorded = subject.recorded else { return }
        let clock = app.clock, zoneID = phone.identifier
        do {
            try await app.update {
                try DoseRecorder(reader: $0, clock: clock, zoneID: zoneID).withdraw(recorded.id, expecting: recorded.revision)
            }
            onDone()
        } catch {
            failure = PillMessage.text(for: error)
        }
    }
}

// MARK: - Head and facts

/// The planned amount as the main number. Strength stays next to it and is never multiplied.
private struct DoseHead: View {
    @Environment(AppModel.self) private var app
    let subject: DoseSubject

    var body: some View {
        let label = subject.label
        VStack(alignment: .leading, spacing: 0) {
            Text(caption).font(.headline).accessibilityIdentifier("dose.planned")
            if let units = shownUnits {
                HeroNumber(text: app.display.amount(units), unit: app.display.unitWord(for: units, of: label))
                    .accessibilityIdentifier("dose.amount")
            }
            if let strength = app.display.strength(label) {
                Text(tr("dose.strength", strength)).font(.subheadline).foregroundStyle(.inkSoft).padding(.bottom, Space.s)
            }
        }
        .padding(.top, Space.s)
        .listRowSeparator(.hidden)
    }

    private var shownUnits: Rational? { subject.occurrence?.units ?? subject.recorded?.value.units }

    private var caption: String {
        guard let occurrence = subject.occurrence else { return tr("dose.unplanned.\(subject.unplanned.rawValue)") }
        let reminders = app.reminders
        return tr("dose.plannedAt", app.display.planned(occurrence, today: reminders.today, phone: reminders.deviceZone).lowercasedFirst)
    }
}

/// What the diary knows: an answer that is already there, a dose still ahead, a break, and always the last intake.
private struct DoseFacts: View {
    @Environment(AppModel.self) private var app
    let subject: DoseSubject
    let now: Date

    var body: some View {
        if let recorded = subject.recorded?.value {
            LabelRow(
                name: tr("dose.recorded"), value: app.display.state(of: recorded, today: app.reminders.today, phone: app.reminders.deviceZone).capitalizedFirst,
                detail: recorded.source == .app ? nil : tr("dose.source.\(recorded.source.rawValue)").capitalizedFirst,
                valueDetail: recorded.status.isIntake ? app.display.units(recorded.units, of: recorded.label) : recorded.reason,
                isStrong: true
            )
            .accessibilityIdentifier("dose.recorded")
        }
        LabelRow(
            name: tr("dose.last"), value: lastIntake,
            valueDetail: isLastIntake ? nil : subject.prompt.lastIntake.map { app.display.units($0.units, of: $0.label) }
        )
        .accessibilityIdentifier("dose.last")
        if let directions = subject.product.directions { DirectionsRow(text: directions) }
        if let adjustment = subject.occurrence?.adjustment, adjustment != .none {
            Notice(.info, tr("schedule.adjusted.\(adjustment.rawValue)", subject.occurrence?.time.text ?? "")).padding(.vertical, Space.s)
        }
        if subject.isPaused {
            Notice(.info, tr(subject.isInPause ? "dose.inPause" : "dose.paused")).padding(.vertical, Space.s).accessibilityIdentifier("dose.paused")
        }
        if subject.recorded == nil, let occurrence = subject.occurrence, occurrence.instant > now {
            Notice(.info, tr("dose.early")).padding(.vertical, Space.s).accessibilityIdentifier("dose.early")
        }
    }

    /// The record on this sheet is itself the latest one.
    private var isLastIntake: Bool { subject.recorded != nil && subject.prompt.lastIntake?.id == subject.recorded?.id }

    private var lastIntake: String {
        guard let last = subject.prompt.lastIntake else { return tr("dose.last.none") }
        if isLastIntake { return tr("dose.last.thisOne") }
        return app.display.moment(of: last, today: app.reminders.today, phone: app.reminders.deviceZone)
    }
}

/// What the doctor or the leaflet says, as it was typed. The words matter more than their heading.
struct DirectionsRow: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(tr("pills.directions")).font(.footnote).foregroundStyle(.inkSoft)
            Text(text).foregroundStyle(.ink).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, Space.m)
        .accessibilityElement(children: .combine)
    }
}

/// What was entered before the answer that counts now: corrections, answers taken back and alerts put off.
private struct PastSection: View {
    @Environment(AppModel.self) private var app
    let steps: [DoseStep]

    var body: some View {
        ListSection(tr("dose.past")) {
            ForEach(steps) { row($0).accessibilityIdentifier("dose.past") }
        }
    }

    private func row(_ step: DoseStep) -> LabelRow {
        switch step.kind {
        case .answered(let dose):
            LabelRow(
                name: app.display.state(of: dose, today: app.reminders.today, phone: phone).capitalizedFirst,
                value: dose.status.isIntake ? app.display.units(dose.units, of: dose.label) : "",
                detail: [tr("dose.past.entered", moment(step.at).lowercasedFirst), dose.reason, dose.note]
                    .compactMap(\.self).joined(separator: "\u{00A0}· ")
            )
        case .withdrawn: LabelRow(name: tr("dose.past.withdrawn"), value: "", detail: moment(step.at))
        case .snoozed(let alert):
            LabelRow(name: tr("dose.past.snoozed", app.display.time(alert, in: phone.identifier)), value: "", detail: moment(step.at))
        }
    }

    private var phone: TimeZone { app.reminders.deviceZone }
    private func moment(_ instant: Date) -> String {
        app.display.moment(instant, in: phone.identifier, today: app.reminders.today, phone: phone)
    }
}

// MARK: - Fields

/// Choices that wrap into a column when the words do not fit side by side.
private struct AnswerPicker: View {
    let answers: [DoseForm.Answer]
    @Binding var answer: DoseForm.Answer

    var body: some View {
        ChoiceRow(options: answers, selection: $answer, title: { tr("dose.answer.\($0.rawValue)") }, id: { "dose.answer.\($0.rawValue)" })
    }
}

/// A line or more of the person's own words.
struct WordsField: View {
    let title: String
    @Binding var text: String
    /// Under a heading that names it, a longer text gets the whole width.
    var isWide = false
    /// For tests. From outside it would name the surface behind the field as well.
    var id = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        if isWide {
            field(prompt: title).padding(.vertical, Space.s)
        } else {
            // There is nothing else to tap here, so the whole row leads to its field.
            FieldRow(title) { field(prompt: "") }.onTapGesture { isFocused = true }
        }
    }

    private func field(prompt: String) -> some View {
        TextField(title, text: $text, prompt: Text(prompt).foregroundStyle(.inkSoft), axis: .vertical)
            .lineLimit(1...6)
            .focused($isFocused)
            .accessibilityIdentifier(id)
            .filledWords()
    }
}

/// Now, or the part of the day it was. The date is asked for only when it is not plain.
private struct TimeChoice: View {
    @Environment(AppModel.self) private var app
    @Binding var time: IntakeTime
    let now: Date

    var body: some View {
        let choices = time.choices(at: now)
        if choices.count > 1 {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s) {
                    Text(tr("dose.when"))
                    Spacer(minLength: Space.s)
                    row(choices).fixedSize()
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(tr("dose.when")).padding(.top, Space.xs)
                    row(choices)
                }
            }
            .padding(.vertical, Space.s)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        if time.asksForDay(at: now) {
            DatePicker(tr("dose.date"), selection: day, in: ...lastMoment, displayedComponents: .date)
                .environment(\.timeZone, time.calendar.zone)
                .environment(\.calendar, time.calendar.pickerCalendar)
                .padding(.vertical, Space.s)
                .accessibilityIdentifier("dose.date")
        }
    }

    private func row(_ choices: [IntakeTime.Choice]) -> some View {
        ChoiceRow(options: choices, selection: $time.choice, title: { app.display.choice($0, in: time.calendar) }, id: { choice in
            switch choice {
            case .now: "dose.when.now"
            case .known: "dose.when.known"
            case .part(let part): "dose.when.\(part.rawValue)"
            }
        })
    }

    private var day: Binding<Date> {
        Binding(get: { time.calendar.instant(on: time.day, at: .noon) }, set: { time.move(to: time.calendar.localDate(of: $0), now: now) })
    }

    private var lastMoment: Date { time.calendar.interval(of: max(time.day, time.lastDay(at: now))).upperBound.addingTimeInterval(-1) }
}

/// When the alert should come back. The dose stays open until it is answered.
private struct SnoozeChoice: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Binding var minutes: Int?
    let start: Date
    let zoneID: String
    let hasAlerts: Bool

    private var usual: Int { app.preferences.reminders.snoozeMinutes }
    private var options: [Int] { Set([15, 30, 60, 120, usual]).sorted() }

    var body: some View {
        Section {
            if !hasAlerts {
                Notice(.info, tr("dose.snooze.noAlerts"))
            } else if app.reminders.authorization == .notDetermined {
                // iPhone has no switch for the app before it has asked once.
                Notice(.caution, tr("reminder.notAsked"), actionTitle: tr("reminder.allow")) {
                    Task { await app.reminders.requestPermission() }
                }
            } else if app.reminders.authorization?.canDeliver == false {
                Notice(.caution, tr("dose.snooze.denied"), actionTitle: tr("reminder.openSettings")) {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            } else {
                ChoiceRow(
                    options: options, selection: Binding(get: { minutes ?? usual }, set: { minutes = $0 }),
                    title: app.display.duration, id: { "dose.snooze.\($0)" }
                )
                .listRowSeparator(.hidden)
            }
        } footer: {
            ListNote(tr("dose.snooze.hint"))
        }
    }
}

extension String {
    nonisolated var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
