import SwiftUI
import TrackerDomain

/// The reminders part of the settings list.
struct ReminderSettings: View {
    @Environment(AppModel.self) private var app
    @State private var failure: String?

    var body: some View {
        Section {
            PermissionRow()
            Toggle(tr("reminder.showNames"), isOn: binding(\.showsNamesOnLockScreen)).accessibilityIdentifier("reminder.showNames")
            RecordDirectlyRow(isOn: binding(\.recordsFromNotification))
            Picker(tr("reminder.snooze"), selection: binding(\.snoozeMinutes)) {
                ForEach(options([5, 10, 15, 30, 60], app.preferences.reminders.snoozeMinutes), id: \.self) { Text(app.display.duration(minutes: $0)).tag($0) }
            }
            Picker(tr("reminder.overdue"), selection: binding(\.overdueAfterMinutes)) {
                ForEach(options([30, 60, 120, 240], app.preferences.reminders.overdueAfterMinutes), id: \.self) { Text(app.display.duration(minutes: $0)).tag($0) }
            }
            NavigationLink(tr("reminder.check")) { ReminderDiagnostics() }.accessibilityIdentifier("reminder.check")
            NavigationLink(tr("appleMeds.title")) { AppleMedicationsView() }.accessibilityIdentifier("reminder.appleMeds")
            if let failure { Notice(.problem, failure) }
        } header: {
            ListTitle(tr("reminder.title"))
        } footer: {
            FootNote(tr("reminder.settingsHint"))
        }
        HoursSection()
    }

    /// A value that came with an imported diary stays in the list.
    private func options(_ usual: [Int], _ current: Int) -> [Int] { Set(usual + [current]).sorted() }

    private func binding<Value>(_ path: WritableKeyPath<ReminderPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { app.preferences.reminders[keyPath: path] },
            set: { value in
                Task {
                    do {
                        try await app.changePreferences { $0.reminders[keyPath: path] = value }
                    } catch {
                        failure = PillMessage.text(for: error)
                    }
                }
            }
        )
    }
}

/// Quick recording works only for an alert that names its product. Two alerts without names look the same.
private struct RecordDirectlyRow: View {
    @Environment(AppModel.self) private var app
    @Binding var isOn: Bool

    var body: some View {
        let showsNames = app.preferences.reminders.showsNamesOnLockScreen
        VStack(alignment: .leading, spacing: 0) {
            Toggle(tr("reminder.recordDirectly"), isOn: showsNames ? $isOn : .constant(false))
                .disabled(!showsNames)
                .accessibilityIdentifier("reminder.recordDirectly")
            if !showsNames { FootNote(tr("reminder.recordDirectly.needsName")).padding(.bottom, Space.m) }
        }
    }
}

/// When morning, midday and evening are, for every schedule at once.
private struct HoursSection: View {
    @Environment(AppModel.self) private var app
    @State private var failure: String?

    var body: some View {
        Section {
            ForEach(DosePart.allCases, id: \.self) { part in
                Picker(tr("dose.slot.\(part.rawValue)"), selection: hour(of: part)) {
                    ForEach(choices(for: part), id: \.self) { Text($0.text).tag($0) }
                }
                .accessibilityIdentifier("reminder.hour.\(part.rawValue)")
            }
            if let failure { Notice(.problem, failure) }
        } header: {
            ListTitle(tr("reminder.hours"))
        } footer: {
            FootNote(tr("reminder.hours.hint"))
        }
    }

    /// Half hours between the neighbours, so the three never change places. An hour from an imported diary stays in the list.
    private func choices(for part: DosePart) -> [LocalTime] {
        let hours = app.preferences.reminders
        let (first, last): (LocalTime?, LocalTime?) = switch part {
        case .morning: (nil, hours.midday)
        case .midday: (hours.morning, hours.evening)
        case .evening: (hours.midday, nil)
        }
        let halfHours = (0..<48).compactMap { LocalTime(hour: $0 / 2, minute: $0 % 2 * 30) }
            .filter { time in first.map { $0 < time } ?? true && last.map { time < $0 } ?? true }
        return Set(halfHours + [hours.time(of: part)]).sorted()
    }

    /// The hour and every schedule that names this part of the day change in one step, and one undo takes it back.
    private func hour(of part: DosePart) -> Binding<LocalTime> {
        Binding(
            get: { app.preferences.reminders.time(of: part) },
            set: { time in
                let clock = app.clock, zone = app.reminders.deviceZone
                failure = nil
                Task {
                    do {
                        try await app.update { store in
                            try MedicationEditor(reader: store, clock: clock, deviceZone: zone).changeHours { $0.set(time, for: part) }
                        }
                    } catch MedicationError.nothingToChange {
                    } catch MedicationError.invalidSchedule {
                        failure = tr("reminder.hours.taken", time.text)
                    } catch {
                        failure = PillMessage.text(for: error)
                    }
                }
            }
        )
    }
}

/// Whether iPhone lets reminders through, with the one place where that can be changed.
private struct PermissionRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    var body: some View {
        let state = app.reminders.authorization
        LabeledContent(tr("reminder.permission"), value: state.map { tr("reminder.permission.\($0.rawValue)") } ?? Display.unknown)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("reminder.permission")
        switch state {
        case .notDetermined:
            Button(tr("reminder.allow")) { Task { await app.reminders.requestPermission() } }
                .rowActionStyle()
                .accessibilityIdentifier("reminder.allow")
        case .denied, .provisional:
            Button(tr("reminder.openSettings")) {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
            }
            .rowActionStyle()
        default: EmptyView()
        }
    }
}

/// Answers "why was there no alert": what is planned, until when, and what on this iPhone can hold it back.
struct ReminderDiagnostics: View {
    @Environment(AppModel.self) private var app
    @State private var test = TestState.idle

    private enum TestState { case idle, sent, failed }
    private var reminders: ReminderModel { app.reminders }

    var body: some View {
        LabelList {
            Section {
                VStack(alignment: .leading, spacing: 0) {
                    Text(tr("reminder.planned")).font(.headline)
                    HeroNumber(
                        text: reminders.status.map { app.display.count($0.scheduled) } ?? Display.unknown,
                        unit: Display.word(in: tr("reminder.alerts", reminders.status?.scheduled ?? 0))
                    )
                        .accessibilityIdentifier("check.scheduled")
                }
                .padding(.top, Space.s)
                .listRowSeparator(.hidden)
                LabelRow(
                    name: tr("reminder.next"), value: reminders.nextAlert.map { moment($0.date) } ?? tr("reminder.next.none"),
                    detail: reminders.nextAlert.map { tr("reminder.next.says", $0.title) }
                )
                .accessibilityIdentifier("check.next")
                coverage.accessibilityIdentifier("check.coverage")
                LabelRow(name: tr("reminder.lastCheck"), value: reminders.checkedAt.map(moment) ?? Display.unknown)
                if let failed = reminders.status?.failed.count, failed > 0 { Notice(.problem, tr("reminder.refusedAlerts", failed)) }
                if let failure = reminders.failure { Notice(.problem, failure) }
                Button(tr("reminder.checkAgain")) { Task { await reminders.synchronize() } }
                    .rowActionStyle()
                    .accessibilityIdentifier("check.again")
            } footer: {
                FootNote(tr("reminder.coverageHint"))
            }
            Section {
                PermissionRow()
                if let delivery = reminders.delivery, reminders.authorization?.canDeliver == true {
                    LabeledContent(tr("reminder.banners"), value: yesNo(delivery.showsAlerts))
                    LabeledContent(tr("reminder.lockScreen"), value: yesNo(delivery.showsOnLockScreen))
                    LabeledContent(tr("reminder.sound"), value: yesNo(delivery.playsSound))
                    LabeledContent(tr("reminder.summary"), value: yesNo(delivery.isBatched))
                    if delivery.isBatched { Notice(.caution, tr("reminder.summaryNote")) }
                }
            } header: {
                ListTitle(tr("reminder.onThisPhone"))
            }
            ListSection(tr("reminder.test")) {
                Text(tr("reminder.testHint")).padding(.vertical, Space.m)
                switch test {
                case .idle: EmptyView()
                case .sent: Notice(.info, tr("reminder.test.sent")).accessibilityIdentifier("check.testSent")
                case .failed: Notice(.problem, tr("reminder.test.failed"))
                }
                Button(tr("reminder.test.send")) { Task { test = await reminders.sendTestAlert() ? .sent : .failed } }
                    .rowActionStyle()
                    .disabled(reminders.authorization?.canDeliver != true)
                    .accessibilityIdentifier("check.test")
            }
            ListSection(tr("reminder.limits")) {
                ForEach(["focus", "off", "list"], id: \.self) { Text(tr("reminder.limit.\($0)")).font(.subheadline).padding(.vertical, Space.m) }
            }
        }
        .navigationTitle(tr("reminder.check"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await reminders.synchronize() }
    }

    private var coverage: LabelRow {
        switch reminders.status?.coverage {
        case .complete: LabelRow(name: tr("reminder.coverage"), value: tr("reminder.coverage.complete"))
        case .until(let date): LabelRow(name: tr("reminder.coverage.until"), value: moment(date))
        case .off: LabelRow(name: tr("reminder.coverage"), value: tr("reminder.coverage.off"))
        case nil: LabelRow(name: tr("reminder.coverage"), value: Display.unknown)
        }
    }

    private func moment(_ date: Date) -> String {
        let zone = reminders.deviceZone
        return app.display.moment(date, in: zone.identifier, today: reminders.today, phone: zone)
    }

    private func yesNo(_ isOn: Bool) -> String { tr(isOn ? "reminder.on" : "reminder.off") }
}
