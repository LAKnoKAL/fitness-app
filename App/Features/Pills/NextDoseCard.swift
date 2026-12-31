import SwiftUI
import TrackerDomain

/// Doses on Today that wait for an answer, or the next one ahead. Takes no space when nothing is planned.
struct NextDoseCard: View {
    @Environment(AppModel.self) private var app
    let day: LocalDate

    var body: some View {
        // Read from the model, because a view without content cannot load anything itself.
        let reminders = app.reminders
        if let plan = reminders.plan {
            // On a trip the diary may be a day ahead of the phone, and doses go by the phone.
            let list = plan.due(
                on: day == app.today ? reminders.today : day, now: reminders.moment, calendar: reminders.calendar,
                preferences: app.preferences.reminders
            )
            let shown = shown(in: list)
            if !shown.isEmpty {
                LabelSection(tr("tab.pills")) { DoseRows(items: shown, lastIntakes: plan.lastIntakes) }
            }
        }
    }

    /// Today: everything unanswered, otherwise what comes next, tomorrow as well. Another day: what it still leaves open.
    private func shown(in list: DueList) -> [DueList.Item] {
        let open = list.items.filter { $0.entry.dose == nil && [.due, .overdue, .unlogged].contains($0.state) }
        return open.isEmpty && day == app.today ? list.ahead : open
    }
}
