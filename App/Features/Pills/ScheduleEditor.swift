import SwiftUI
import TrackerDomain

/// When and how much, exactly as prescribed. The app fills in no amount and refuses a plan it cannot follow as written.
struct ScheduleEditor: View {
    @Environment(AppModel.self) private var app
    let productID: UUID
    /// `nil` for a new schedule.
    let scheduleID: UUID?
    let onDone: () -> Void
    @State private var state = LoadState<Loaded>.loading

    struct Loaded: Sendable {
        let product: MedicationProduct
        let draft: ScheduleDraft
    }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { loaded in
            ScheduleForm(product: loaded.product, scheduleID: scheduleID, draft: loaded.draft, onDone: onDone)
        }
        .navigationTitle(tr("schedule.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { if state.value == nil { await load() } }
    }

    private func load() async {
        let productID = productID, scheduleID = scheduleID, hours = app.preferences.reminders, today = app.reminders.today
        let zoneIDs = [app.calendar.zoneID, app.reminders.deviceZone.identifier]
        do {
            state = .loaded(try await app.load { store in
                guard let product = try store.find(MedicationProduct.self, productID)?.value else {
                    throw MedicationError.unknownProduct(productID)
                }
                var draft = ScheduleDraft(today: today, hours: hours, zoneIDs: zoneIDs)
                if let scheduleID {
                    let versions = try store.fetch(ScheduleRevision.self, RecordQuery(linkedTo: scheduleID)).map(\.value)
                    guard let latest = versions.max(by: { $0.revision < $1.revision }) else {
                        throw MedicationError.unknownSchedule(scheduleID)
                    }
                    draft.read(latest)
                }
                return Loaded(product: product, draft: draft)
            })
        } catch {
            state = .failed(PillMessage.text(for: error))
        }
    }
}

/// The plan as it is being typed. Amounts stay empty until somebody types them.
nonisolated struct ScheduleDraft: Sendable, Hashable {
    enum Pattern: String, Sendable, CaseIterable { case daily, weekdays, everyDays, once, asNeeded }

    struct Slot: Sendable, Hashable, Identifiable {
        /// Survives edits, so the morning with a new amount stays the same dose, also when it was off in between.
        var id = UUID()
        /// `nil` for an exact time, which only an imported schedule can have.
        let part: DosePart?
        let time: LocalTime
        var units: Rational?
        var isChosen: Bool
    }

    var pattern = Pattern.daily
    var weekdays: Set<Weekday> = []
    /// `nil` while the field is empty.
    var interval: Int? = 2
    /// Morning, midday and evening are always here, chosen or not. Exact times come after them.
    var slots: [Slot]
    var firstDay: LocalDate
    var lastDay: LocalDate?
    /// `nil` follows the phone.
    var fixedZoneID: String?
    var remindersEnabled = true
    /// The new plan waits for the first minute of tomorrow, and today goes on as it was.
    var startsTomorrow = false
    /// The first day of "every N days". An edit keeps it, so the rhythm does not shift.
    private var anchor: LocalDate?
    let today: LocalDate
    /// Clocks offered for "always by this time": where the schedule and the diary are at home, and where the phone is.
    private(set) var zoneIDs: [String]
    /// An edit does not end them.
    private(set) var pauses: [SchedulePause] = []

    init(today: LocalDate, hours: ReminderPreferences, zoneIDs: [String]) {
        slots = DosePart.allCases.map { Slot(part: $0, time: hours.time(of: $0), isChosen: false) }
        firstDay = today
        self.today = today
        self.zoneIDs = Self.unique(zoneIDs)
    }

    private static func unique(_ zoneIDs: [String]) -> [String] {
        var seen: Set<String> = []
        return zoneIDs.filter { seen.insert($0).inserted }
    }

    mutating func read(_ version: ScheduleRevision) {
        let plan = version.plan
        pauses = version.pauses
        for slot in plan.slots.sorted(by: { $0.time < $1.time }) {
            // Named twice, which only a damaged file can do, the second one shows its time.
            if let index = slots.firstIndex(where: { $0.part != nil && $0.part == slot.part && !$0.isChosen }) {
                (slots[index].id, slots[index].units, slots[index].isChosen) = (slot.id, slot.units, true)
            } else {
                slots.append(Slot(id: slot.id, part: nil, time: slot.time, units: slot.units, isChosen: true))
            }
        }
        firstDay = plan.firstDay
        lastDay = plan.lastDay
        remindersEnabled = plan.remindersEnabled
        if case .fixed(let zoneID) = plan.zone { fixedZoneID = zoneID }
        zoneIDs = Self.unique([fixedZoneID].compactMap(\.self) + zoneIDs + [version.zoneID].compactMap(\.self))
        switch plan.recurrence {
        case .daily: pattern = .daily
        case .weekdays(let days): (pattern, weekdays) = (.weekdays, days)
        case .everyDays(let days, let anchor): (pattern, interval, self.anchor) = (.everyDays, days, anchor)
        case .once(let day): (pattern, firstDay) = (.once, day)
        case .asNeeded, .everyHours: pattern = .asNeeded
        }
    }

    var hasStarted: Bool { firstDay < today }
    /// A one-time dose has no tomorrow to wait for, and one taken as needed no plan.
    var waitsForTomorrow: Bool { startsTomorrow && ![.once, .asNeeded].contains(pattern) }

    var plan: SchedulePlan {
        let recurrence: Recurrence = switch pattern {
        case .daily: .daily
        case .weekdays: .weekdays(weekdays)
        case .everyDays: .everyDays(interval ?? 0, anchor: anchor ?? firstDay)
        case .once: .once(firstDay)
        case .asNeeded: .asNeeded
        }
        return SchedulePlan(
            recurrence: recurrence,
            // An empty amount becomes zero, which the domain refuses and names the slot it belongs to.
            slots: pattern == .asNeeded ? [] : slots.filter(\.isChosen).map {
                DoseSlot(id: $0.id, time: $0.time, units: $0.units ?? 0, part: $0.part)
            },
            firstDay: firstDay, lastDay: pattern == .once || pattern == .asNeeded ? nil : lastDay,
            zone: fixedZoneID.map(ScheduleZone.fixed) ?? .followLocal, remindersEnabled: remindersEnabled
        )
    }

    mutating func moveStart(to day: LocalDate) {
        firstDay = day
        // The rhythm of a plan that has not begun starts with its first day.
        if !hasStarted { anchor = nil }
    }
}

// MARK: - Form

/// What saving would do, read from the diary itself.
private nonisolated struct ScheduleOutcome: Sendable {
    /// `nil` when nothing differs from what is saved.
    var change: PlanChange?
    var upcoming: [Occurrence]
    /// Answers to the doses of today that stay as they are.
    var answers: [UUID: DoseEvent] = [:]
}

private struct ScheduleForm: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    let product: MedicationProduct
    let scheduleID: UUID?
    let onDone: () -> Void
    @State private var draft: ScheduleDraft
    @State private var outcome: ScheduleOutcome?
    /// Why this plan cannot be saved although every field is filled in.
    @State private var refusal: String?
    @State private var failure: String?
    /// The same for every preview of this form, so saving twice repeats one operation.
    @State private var newID = UUID()
    @State private var operationID = UUID()

    init(product: MedicationProduct, scheduleID: UUID?, draft: ScheduleDraft, onDone: @escaping () -> Void) {
        self.product = product
        self.scheduleID = scheduleID
        self.onDone = onDone
        _draft = State(initialValue: draft)
    }

    var body: some View {
        LabelList {
            RecurrenceSection(draft: $draft)
            if draft.pattern != .asNeeded {
                SlotSection(draft: $draft, label: product.label)
                if draft.pattern != .once { PeriodSection(draft: $draft) }
                AlertSection(draft: $draft, isLinked: product.healthLink != nil)
                ZoneSection(draft: $draft)
                if let missing {
                    if typeSize.isAccessibilitySize {
                        ListSection(tr("schedule.upcoming")) { FootNote(missing).padding(.vertical, Space.m) }
                    }
                } else if let outcome {
                    PreviewSection(draft: $draft, outcome: outcome, label: product.label, isNew: scheduleID == nil)
                }
            }
        }
        .bottomAction {
            VStack(alignment: .leading, spacing: Space.s) {
                // The form is longer than the screen, so what is missing is said next to the button. At the largest text
                // sizes it would cover the field above the number pad, and stands at the end of the form.
                if let missing, !typeSize.isAccessibilitySize { FootNote(missing).accessibilityIdentifier("schedule.missing") }
                if let failure { Notice(.problem, failure).accessibilityIdentifier("schedule.failure") }
                TaskButton(tr("schedule.save")) { await save() }
                    .disabled(missing != nil)
                    .accessibilityHint(missing ?? "")
                    .accessibilityIdentifier("schedule.save")
            }
        }
        .task(id: draft) { await preview() }
    }

    // MARK: Saying what is missing

    /// The first thing that keeps this plan from being saved.
    private var missing: String? { draft.plan.problems.first.map(text) ?? refusal }

    /// Names the row it is about: "ранок" and not "08:00".
    private func text(for problem: ScheduleProblem) -> String {
        guard case .amountNotPositive(let time) = problem,
              let slot = draft.plan.slots.first(where: { $0.time == time && !$0.units.isPositive }) else {
            return PillMessage.text(for: problem)
        }
        return tr("schedule.problem.amount", app.display.hour(of: slot).lowercasedFirst)
    }

    private func text(for error: any Error) -> String {
        if case MedicationError.alreadyRecorded = error { return tr("dose.alreadyRecorded") }
        guard case MedicationError.invalidSchedule(let problems) = error, let first = problems.first else {
            return PillMessage.text(for: error)
        }
        // Every field is right, and still nothing would be planned: the time is over.
        return first == .neverHappens && draft.plan.problems.isEmpty ? tr("schedule.problem.past") : text(for: first)
    }

    // MARK: Planning and saving

    /// The preview is the very change that will be saved.
    private func preview() async {
        failure = nil
        guard draft.plan.problems.isEmpty else { return (outcome, refusal) = (nil, nil) }
        do {
            (outcome, refusal) = (try await makeOutcome(), nil)
        } catch {
            guard !Task.isCancelled else { return }
            (outcome, refusal) = (nil, text(for: error))
        }
    }

    private func makeOutcome() async throws -> ScheduleOutcome {
        let draft = draft, productID = product.id, scheduleID = scheduleID, newID = newID, operationID = operationID
        let clock = app.clock, zone = app.reminders.deviceZone
        return try await app.load { store in
            let editor = MedicationEditor(reader: store, clock: clock, deviceZone: zone), change: PlanChange
            do {
                change = if let scheduleID {
                    try editor.editSchedule(
                        scheduleID, to: draft.plan, startingTomorrow: draft.waitsForTomorrow, operationID: operationID
                    )
                } else {
                    try editor.addSchedule(draft.plan, productID: productID, scheduleID: newID, operationID: operationID)
                }
            } catch MedicationError.nothingToChange {
                let ahead = try store.fetch(Occurrence.self, RecordQuery(instants: clock.now..<Date.distantFuture)).map(\.value)
                    .filter { dose in
                        dose.slot.scheduleID == scheduleID && dose.isOpen && !draft.pauses.contains { $0.contains(dose.instant) }
                    }.sorted { $0.instant < $1.instant }
                return ScheduleOutcome(upcoming: Array(ahead.prefix(5)))
            }
            let answers = try change.kept.compactMap { dose in
                try dose.doseID.flatMap { try store.find(DoseEvent.self, $0) }.map { (dose.id, $0.value) }
            }
            return ScheduleOutcome(change: change, upcoming: change.upcoming, answers: Dictionary(uniqueKeysWithValues: answers))
        }
    }

    private func save() async {
        failure = nil
        do {
            // Planned again, because time has passed since the preview.
            if let change = try await makeOutcome().change {
                try await app.apply(change.transaction)
            }
            // Also when nothing changed: whoever comes to find out why nothing rings has just read that iPhone will ask.
            if draft.remindersEnabled, draft.pattern != .asNeeded { await app.reminders.requestPermission() }
            onDone()
        } catch {
            let message = text(for: error)
            failure = message
            AccessibilityNotification.Announcement(message).post()
        }
    }
}

// MARK: - Which days

private struct RecurrenceSection: View {
    @Environment(AppModel.self) private var app
    @Binding var draft: ScheduleDraft

    var body: some View {
        Section {
            ChoiceRow(
                options: ScheduleDraft.Pattern.allCases, selection: $draft.pattern.animation(),
                title: { tr("schedule.pattern.\($0.rawValue)") }, id: { "schedule.pattern.\($0.rawValue)" }
            )
            .listRowSeparator(.hidden)
            switch draft.pattern {
            case .weekdays: WeekdayPicker(days: $draft.weekdays)
            case .everyDays: IntervalRow(days: $draft.interval)
            case .once: DayField(title: tr("schedule.day"), day: Binding(get: { draft.firstDay }, set: { draft.moveStart(to: $0) }), from: draft.today)
            case .daily, .asNeeded: EmptyView()
            }
        } header: {
            ListTitle(tr("schedule.days"))
        } footer: {
            ListNote(tr(draft.pattern == .asNeeded ? "schedule.asNeededHint" : "schedule.hoursHint"))
        }
    }
}

private struct WeekdayPicker: View {
    @Environment(AppModel.self) private var app
    @Binding var days: Set<Weekday>

    private var week: [Weekday] {
        Weekday.allCases.sorted { $0.distance(after: app.calendar.weekStart) < $1.distance(after: app.calendar.weekStart) }
    }

    var body: some View {
        FlowLayout(spacing: Space.xs) {
            ForEach(week, id: \.self) { day in
                Button(app.display.weekdayShort(day)) { days.formSymmetricDifference([day]) }
                    .buttonStyle(ChoiceButtonStyle(isChosen: days.contains(day)))
                    .accessibilityLabel(app.display.weekdayName(day))
                    .accessibilityAddTraits(days.contains(day) ? .isSelected : [])
                    .accessibilityIdentifier("schedule.weekday.\(day.rawValue)")
            }
        }
        .padding(.vertical, Space.xs)
        .listRowSeparator(.hidden)
    }
}

/// "Раз на 84 дні". Two or three days are quicker to step, an ampoule every twelve weeks is quicker to type.
private struct IntervalRow: View {
    @Binding var days: Int?
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var isFocused: Bool
    @ScaledMetric private var width: CGFloat = 64

    var body: some View {
        let sentence = days.map { tr("schedule.every", $0) } ?? tr("schedule.pattern.everyDays")
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s)) : AnyLayout(HStackLayout(spacing: Space.s))
        SplitRow(alignment: .center) {
            // Laid out before the space next to it, or the words would break although there is room.
            layout {
                Text(words.before).fixedSize().accessibilityHidden(true)
                HStack(spacing: Space.s) {
                    TextField(sentence, text: text, prompt: Text(Display.unknown).foregroundStyle(.inkSoft))
                        .keyboardType(.numberPad)
                        .focused($isFocused)
                        .onChange(of: isFocused) { _, focused in
                            // The next digit replaces the old number instead of joining it.
                            guard focused else { return }
                            Task { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) }
                        }
                        .multilineTextAlignment(.trailing)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .padding(.horizontal, Space.s)
                        .frame(minWidth: 56, maxWidth: width)
                        .frame(minHeight: 44)
                        .background(Theme.raised, in: .rect(cornerRadius: Radius.control))
                        .accessibilityLabel(sentence)
                        .accessibilityIdentifier("schedule.interval")
                    Text(words.after).fixedSize().accessibilityHidden(true)
                }
            }
            .layoutPriority(1)
        } trailing: {
            Stepper(sentence, value: Binding(get: { days ?? 1 }, set: { days = $0 }), in: Recurrence.intervalRange).labelsHidden()
        }
        .padding(.vertical, Space.s)
    }

    /// What stands around the number, taken from the sentence itself, so it agrees with the number. Above a hundred only
    /// the last two digits decide, and a thousand would come with a gap between its digits.
    private var words: (before: String, after: String) {
        let number = days.map { $0 < 100 ? $0 : 100 + $0 % 100 } ?? 5
        let parts = tr("schedule.every", number).components(separatedBy: String(number)).map { $0.trimmingCharacters(in: .whitespaces) }
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }

    private var text: Binding<String> {
        Binding(get: { days.map(String.init) ?? "" }, set: { days = Int($0.filter(\.isNumber).prefix(4)) })
    }
}

/// A calendar date, kept as a date and not as a moment.
struct DayField: View {
    @Environment(AppModel.self) private var app
    let title: String
    @Binding var day: LocalDate
    var from: LocalDate?

    var body: some View {
        let calendar = app.calendar
        DatePicker(
            title, selection: Binding(get: { calendar.instant(on: day, at: .noon) }, set: { day = calendar.localDate(of: $0) }),
            in: (from.map(calendar.startOfDay) ?? .distantPast)..., displayedComponents: .date
        )
        .environment(\.timeZone, calendar.zone)
        .environment(\.calendar, calendar.pickerCalendar)
        .padding(.vertical, Space.s)
    }
}

// MARK: - Parts of the day and amounts

private struct SlotSection: View {
    @Environment(AppModel.self) private var app
    @Binding var draft: ScheduleDraft
    let label: ProductLabel

    var body: some View {
        let hours = app.preferences.reminders
        Section {
            ForEach(draft.slots) { slot in
                SlotRow(slot: binding(for: slot), label: label) { withAnimation { draft.slots.removeAll { $0.id == slot.id } } }
            }
        } header: {
            ListTitle(tr("schedule.times"))
        } footer: {
            VStack(alignment: .leading, spacing: Space.s) {
                FootNote(tr("schedule.hours", hours.morning.text, hours.midday.text, hours.evening.text))
                FootNote(tr("schedule.timesHint"))
            }
            .listNote()
        }
    }

    /// Found by identity, because a row on its way out is still drawn after its slot is gone.
    private func binding(for slot: ScheduleDraft.Slot) -> Binding<ScheduleDraft.Slot> {
        Binding(
            get: { draft.slots.first { $0.id == slot.id } ?? slot },
            set: { changed in
                if let index = draft.slots.firstIndex(where: { $0.id == slot.id }) { draft.slots[index] = changed }
            }
        )
    }
}

/// Morning, midday or evening: a tap switches it on, and then it asks how much. At large text sizes the amount moves below.
private struct SlotRow: View {
    @Environment(AppModel.self) private var app
    @Binding var slot: ScheduleDraft.Slot
    let label: ProductLabel
    let onRemove: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var name: String { app.display.hour(slot.part, slot.time) }
    private var id: String { slot.part?.rawValue ?? "exact" }

    var body: some View {
        Group {
            if slot.part == nil, typeSize.isAccessibilitySize {
                // Below each other the amount has to follow its time, not the button that removes both.
                VStack(alignment: .leading, spacing: Space.s) {
                    exactTime
                    amount
                    removal
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, Space.s)
            } else {
                SplitRow(alignment: .center) {
                    if slot.part == nil {
                        VStack(alignment: .leading, spacing: 0) {
                            exactTime
                            removal
                        }
                        .padding(.top, Space.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        part
                    }
                } trailing: {
                    // Laid out first, so a unit of two words stays on one line while there is room.
                    if slot.isChosen { amount.layoutPriority(1) }
                }
            }
        }
        .padding(.vertical, Space.xs)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    private var part: some View {
        Button { withAnimation(.snappy) { slot.isChosen.toggle() } } label: {
            HStack(spacing: Space.m) {
                Image(systemName: slot.isChosen ? "checkmark.circle.fill" : "circle")
                    .imageScale(.large)
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                Text(name).fontWeight(slot.isChosen ? .semibold : .regular).fixedSize()
            }
            .foregroundStyle(.ink)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(slot.isChosen ? .isSelected : [])
        .accessibilityIdentifier("schedule.part.\(id)")
    }

    private var exactTime: some View { Text(name).fontWeight(.semibold).monospacedDigit() }

    private var removal: some View {
        Button(tr("schedule.removeTime", name), role: .destructive, action: onRemove)
            .buttonStyle(.plain)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.clay)
            .frame(minHeight: 44)
            .accessibilityIdentifier("schedule.removeTime")
    }

    private var amount: some View {
        let unit = app.display.unitWord(for: slot.units, of: label)
        return HStack(spacing: Space.s) {
            DecimalField(title: tr("schedule.amountOf", name.lowercasedFirst) + ", " + unit, value: $slot.units, placeholder: Display.unknown)
                .fontWeight(.semibold)
                .accessibilityIdentifier("schedule.units.\(id)")
                .filledNumber()
            Text(unit).foregroundStyle(.inkSoft).accessibilityHidden(true).layoutPriority(1)
        }
    }
}

// MARK: - Period, alerts and zone

private struct PeriodSection: View {
    @Environment(AppModel.self) private var app
    @Binding var draft: ScheduleDraft

    var body: some View {
        Section {
            if draft.hasStarted {
                LabeledContent(tr("schedule.start"), value: app.display.dayText(draft.firstDay, year: draft.firstDay.year != draft.today.year))
            } else {
                DayField(title: tr("schedule.start"), day: Binding(get: { draft.firstDay }, set: { draft.moveStart(to: $0) }), from: draft.today)
            }
            Toggle(tr("schedule.hasEnd"), isOn: hasEnd)
            if let lastDay = draft.lastDay {
                DayField(title: tr("schedule.end"), day: Binding(get: { lastDay }, set: { draft.lastDay = $0 }), from: max(draft.firstDay, draft.today))
            }
        } header: {
            ListTitle(tr("schedule.period"))
        }
    }

    private var hasEnd: Binding<Bool> {
        Binding(
            get: { draft.lastDay != nil },
            set: { isOn in withAnimation { draft.lastDay = isOn ? max(draft.firstDay, draft.today).adding(days: 7) : nil } }
        )
    }
}

private struct AlertSection: View {
    @Environment(AppModel.self) private var app
    @Binding var draft: ScheduleDraft
    /// Connected to an Apple Health medication, which may have reminders of its own.
    let isLinked: Bool

    var body: some View {
        Section {
            Toggle(tr("schedule.alerts"), isOn: $draft.remindersEnabled).accessibilityIdentifier("schedule.alerts")
            if isLinked, draft.remindersEnabled {
                Notice(.caution, tr("schedule.alertsTwice")).padding(.vertical, Space.s).accessibilityIdentifier("schedule.alertsTwice")
            }
        } header: {
            ListTitle(tr("reminder.title"))
        } footer: {
            ListNote(hint)
        }
    }

    private var hint: String {
        guard draft.remindersEnabled else { return tr("schedule.alertsOff") }
        switch app.reminders.authorization {
        case .notDetermined: return tr("schedule.permissionWhy")
        case .denied: return tr("reminder.denied")
        default: return tr("schedule.alertsHint")
        }
    }
}

private struct ZoneSection: View {
    @Environment(AppModel.self) private var app
    @Binding var draft: ScheduleDraft

    var body: some View {
        Section {
            ChoiceRow(
                options: [String?.none] + draft.zoneIDs.map(Optional.some), selection: $draft.fixedZoneID,
                title: { $0.map { tr("schedule.zone.fixed", app.display.city($0)) } ?? tr("schedule.zone.local") },
                id: { "schedule.zone." + ($0 ?? "local") }
            )
            .listRowSeparator(.hidden)
        } header: {
            ListTitle(tr("schedule.zone"))
        } footer: {
            ListNote(draft.fixedZoneID.map { tr("schedule.zone.fixedHint", app.display.city($0)) } ?? tr("schedule.zone.localHint"))
        }
    }
}

// MARK: - Preview

/// The next doses as they will be planned, and what the change means for today, before anything is saved.
private struct PreviewSection: View {
    @Environment(AppModel.self) private var app
    @Binding var draft: ScheduleDraft
    let outcome: ScheduleOutcome
    let label: ProductLabel
    let isNew: Bool

    private var phone: TimeZone { app.reminders.deviceZone }

    var body: some View {
        ListSection(tr("schedule.upcoming"), note: clockNote) {
            TodayNotice(draft: $draft, outcome: outcome, label: label)
            if !isNew, removed > 0 { Notice(.info, tr("schedule.removed", removed)) }
            if let pause {
                Notice(.info, pause).accessibilityIdentifier("schedule.pause")
            } else if outcome.upcoming.isEmpty { Text(tr("pills.noneAhead")).foregroundStyle(.inkSoft).padding(.vertical, Space.m) }
            ForEach(outcome.upcoming) { dose in
                LabelRow(
                    name: app.display.planned(dose, today: app.reminders.today, phone: phone), value: app.display.units(dose.units, of: label),
                    detail: adjustment(dose.adjustment, at: dose.time)
                )
                .accessibilityIdentifier("schedule.preview")
            }
        }
        // Only an exact time in the middle of the night can be skipped or come twice.
        if let adjusted = clockChange?.doses.filter({ $0.adjustment != .none }), !adjusted.isEmpty {
            ListSection(tr("schedule.clockChange")) {
                ForEach(Array(adjusted.enumerated()), id: \.offset) { _, dose in
                    LabelRow(
                        name: app.display.nearDay(dose.date, today: app.reminders.today).capitalizedFirst + ", " + app.display.time(dose.instant, in: dose.zoneID),
                        value: app.display.units(dose.slot.units, of: label), detail: adjustment(dose.adjustment, at: dose.slot.time)
                    )
                }
            }
        }
    }

    /// Until when nothing rings, whatever is changed here.
    private var pause: String? {
        draft.pauses.first { $0.contains(app.reminders.moment) }.map { pause in
            pause.end.map { tr("schedule.pausedUntil", app.display.day($0, in: phone.identifier, today: app.reminders.today).lowercasedFirst) }
                ?? tr("schedule.paused")
        }?.capitalizedFirst
    }

    /// Doses that go for good. One that only changes its part of the day has another one in its place.
    private var removed: Int {
        guard let moves = outcome.change?.moves.filter({ $0.slot.date > draft.today }) else { return 0 }
        return moves.count { $0.after == nil } - moves.count { $0.before == nil }
    }

    private func adjustment(_ adjustment: WallClock.Adjustment, at time: LocalTime) -> String? {
        adjustment == .none ? nil : tr("schedule.adjusted.\(adjustment.rawValue)", time.text)
    }

    /// The next day on which the clock changes, with the first doses on or after it.
    private var clockChange: (day: LocalDate, doses: [PlannedDose])? {
        let calendar = ReportingCalendar(zoneID: draft.fixedZoneID ?? phone.identifier), plan = draft.plan
        guard let transition = calendar.zone.nextDaylightSavingTimeTransition(after: app.clock.now) else { return nil }
        let day = calendar.localDate(of: transition)
        let doses = plan.upcoming(max(plan.slots.count, 1), after: calendar.startOfDay(day).addingTimeInterval(-1), deviceZone: phone)
        return doses.isEmpty ? nil : (day, doses)
    }

    /// Worth a line in the weeks before it happens.
    private var clockNote: String? {
        guard let change = clockChange, draft.today.days(until: change.day) <= OccurrencePlanner.horizonDays else { return nil }
        return tr("schedule.clockChangeHint", app.display.dayText(change.day))
    }
}

/// Where a change can surprise today: a second dose next to one that is recorded or due, or one that is given up.
private struct TodayNotice: View {
    @Environment(AppModel.self) private var app
    @Binding var draft: ScheduleDraft
    let outcome: ScheduleOutcome
    let label: ProductLabel

    var body: some View {
        if draft.waitsForTomorrow {
            Notice(.info, tr("schedule.today.tomorrow"), actionTitle: tr("schedule.startToday")) { draft.startsTomorrow = false }
                .accessibilityIdentifier("schedule.today")
        } else if let change = outcome.change {
            let moves = change.moves.filter { $0.slot.date == draft.today }
            let added = moves.filter { $0.before == nil }.compactMap(\.after), dropped = moves.filter { $0.after == nil }.compactMap(\.before)
            let kept = change.kept.filter { !isInPlan($0) }
            if !added.isEmpty, !change.kept.isEmpty {
                notice(
                    dropped.isEmpty ? tr("schedule.today.added", list(change.kept), list(added))
                        : tr("schedule.today.replaced", list(change.kept), list(dropped), list(added))
                )
            } else if dropped.count > added.count {
                notice(tr("schedule.today.dropped", list(dropped)))
            } else if !kept.isEmpty {
                Notice(.info, tr("schedule.today.kept", list(kept))).accessibilityIdentifier("schedule.today")
            }
        }
    }

    private func notice(_ text: String) -> some View {
        Notice(.caution, text, actionTitle: draft.pattern == .once ? nil : tr("schedule.startTomorrow")) { draft.startsTomorrow = true }
            .accessibilityIdentifier("schedule.today")
    }

    /// The new plan has this dose unchanged. An hour that was moved in the settings meanwhile is no change of the plan.
    private func isInPlan(_ dose: Occurrence) -> Bool {
        draft.plan.slots.contains {
            $0.id == dose.slot.slotID && $0.units == dose.units && $0.part == dose.part && ($0.part != nil || $0.time == dose.time)
        }
    }

    /// "ранок, 1 таблетка, прийнято о 08:05"
    private func list(_ doses: [Occurrence]) -> String {
        doses.map { dose in
            let hour = app.display.hour(of: dose, phone: app.reminders.deviceZone).lowercasedFirst
            var parts = [hour, app.display.units(dose.units, of: label)]
            if dose.instant <= app.reminders.moment || dose.doseID != nil {
                parts.append(outcome.answers[dose.id].map(app.display.state) ?? tr("dose.state.overdue"))
            }
            return parts.joined(separator: ", ")
        }.joined(separator: "; ")
    }
}
