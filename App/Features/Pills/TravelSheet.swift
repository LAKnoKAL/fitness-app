import SwiftUI
import TrackerDomain

/// The phone is in another zone. Shows what would move and asks before anything does.
struct TravelSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var names: [UUID: ProductLabel] = [:]
    @State private var failure: String?

    private var phone: TimeZone { app.reminders.deviceZone }

    var body: some View {
        NavigationStack {
            LabelList {
                if let travel = app.reminders.travel {
                    Section {
                        VStack(alignment: .leading, spacing: Space.s) {
                            Text(tr("reminder.travel.question", app.display.city(phone.identifier))).font(.title2.weight(.bold))
                            Text(tr("reminder.travel.explain", app.display.clock(of: travel))).foregroundStyle(.inkSoft)
                        }
                        .padding(.vertical, Space.s)
                        .listRowSeparator(.hidden)
                    }
                    ListSection(tr("reminder.travel.moves"), note: tr("reminder.travel.note", app.display.city(phone.identifier))) {
                        ForEach(first(of: travel.moves)) { move in MoveRow(move: move, label: move.after.flatMap { names[$0.productID] }) }
                    }
                    if !travel.kept.isEmpty {
                        ListSection(tr("reminder.travel.kept"), note: tr("reminder.travel.keptNote")) {
                            ForEach(travel.kept) { dose in
                                LabelRow(
                                    name: names[dose.productID]?.name ?? Display.unknown,
                                    value: app.display.moment(dose.instant, in: phone.identifier, today: app.reminders.today, phone: phone),
                                    detail: app.display.hour(of: dose, phone: phone),
                                    valueDetail: names[dose.productID].map { app.display.units(dose.units, of: $0) }
                                )
                                .accessibilityIdentifier("travel.kept")
                            }
                        }
                    }
                    Section {
                        Button(tr("reminder.travel.keep", app.display.clock(of: travel))) { dismiss() }
                            .rowActionStyle()
                            .accessibilityIdentifier("travel.keep")
                    } footer: {
                        ListNote(tr("reminder.travel.keepHint"))
                    }
                    if let failure { Notice(.problem, failure) }
                } else {
                    EmptyNote(tr("reminder.travel.nothing"), hint: tr("reminder.travel.nothingHint")).listRowSeparator(.hidden)
                }
            }
            .navigationTitle(tr("reminder.travel.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.close")) { dismiss() } }
            }
            .bottomAction {
                TaskButton(tr("reminder.travel.move")) { await confirm() }
                    .disabled(app.reminders.travel == nil)
                    .accessibilityIdentifier("travel.move")
            }
        }
        .task { await loadNames() }
    }

    /// One line per time of day is enough: the days after it move the same way.
    private func first(of moves: [DoseMove]) -> [DoseMove] {
        var seen: Set<UUID> = []
        return moves.filter { seen.insert($0.slot.slotID).inserted }
    }

    private func confirm() async {
        do {
            try await app.reminders.confirmTravel()
            dismiss()
        } catch {
            failure = PillMessage.text(for: error)
        }
    }

    private func loadNames() async {
        let labels = try? await app.load { try $0.fetch(MedicationProduct.self).map { ($0.id, $0.value.label) } }
        names = Dictionary(labels ?? [], uniquingKeysWith: { first, _ in first })
    }
}

/// Both times by the clock of this phone, so they can be compared.
private struct MoveRow: View {
    @Environment(AppModel.self) private var app
    let move: DoseMove
    let label: ProductLabel?

    var body: some View {
        let phone = app.reminders.deviceZone.identifier
        if let before = move.before, let after = move.after {
            let name = label?.name ?? Display.unknown, units = label.map { app.display.units(after.units, of: $0) }
            let day = app.display.nearDay(move.slot.date, today: app.reminders.today).capitalizedFirst
                + ", " + app.display.hour(after.part, after.time).lowercasedFirst
            // Far to the east tomorrow's evening rings after midnight. Then both times need their date, each on its own line.
            let calendar = ReportingCalendar(zoneID: phone)
            let isDated = [before, after].contains { calendar.localDate(of: $0.instant) != move.slot.date }
            let times = (before: time(before.instant, in: calendar, isDated: isDated), after: time(after.instant, in: calendar, isDated: isDated))
            LabelRow(name: name, value: times.before + (isDated ? "\n→\u{00A0}" : " → ") + times.after, detail: day, valueDetail: units)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tr("reminder.travel.spoken", name, day, units ?? "", times.before, times.after))
                .accessibilityIdentifier("travel.row")
        }
    }

    private func time(_ instant: Date, in calendar: ReportingCalendar, isDated: Bool) -> String {
        let time = app.display.time(instant, in: calendar.zoneID)
        return isDated ? app.display.dayText(calendar.localDate(of: instant)) + ", " + time : time
    }
}

extension Display {
    /// City whose clock the doses follow until the person decides: home on the way out, the last place on the way back.
    func clock(of travel: PlanChange) -> String { (travel.moves.first?.before?.zoneID).map(city) ?? Display.unknown }
}
