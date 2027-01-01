import SwiftUI
import TrackerDomain

/// Everything eaten on one day, then what was skipped and what is only planned.
struct MealSections: View {
    @Environment(AppModel.self) private var app
    let intake: DayIntake

    var body: some View {
        if intake.isUnlogged && intake.planned.isEmpty {
            LabelSection(tr("diary.meals")) {
                Text(tr("diary.emptyDay")).foregroundStyle(.inkSoft)
            }
        }
        if !intake.consumed.isEmpty || !intake.skipped.isEmpty {
            LabelSection(tr("diary.meals")) {
                ForEach(intake.consumed) { meal in
                    if meal.id != intake.consumed.first?.id { Rule() }
                    MealRow(meal: meal)
                }
                ForEach(intake.skipped) { meal in
                    if !intake.consumed.isEmpty || meal.id != intake.skipped.first?.id { Rule() }
                    Button { app.router.push(.meal(meal.id)) } label: {
                        LabelRow(name: tr("meal.\(meal.slot.rawValue)"), value: tr("meal.skipped"), opens: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("meal.skippedRow")
                }
            }
        }
        if !intake.planned.isEmpty {
            LabelSection(tr("diary.planned"), value: app.display.total(.energy, intake.plannedTotals[.energy])) {
                Text(tr("diary.plannedHint")).font(.footnote).foregroundStyle(.inkSoft)
                ForEach(intake.planned) { meal in
                    if meal.id != intake.planned.first?.id { Rule() }
                    PlannedMealRow(meal: meal)
                }
            }
        }
    }
}

struct MealRow: View {
    @Environment(AppModel.self) private var app
    let meal: MealEntry

    var body: some View {
        Button { app.router.push(.meal(meal.id)) } label: {
            LabelRow(
                name: Display.name(of: meal), value: app.display.total(.energy, meal.totals[.energy]), detail: detail, opens: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("meal.row")
    }

    /// "Обід, 200 г"
    private var detail: String {
        let what = meal.components.count == 1
            ? app.display.portion(meal.components[0]) : tr("meal.componentCount", meal.components.count)
        return tr("meal.\(meal.slot.rawValue)") + ", " + what
    }
}

private struct PlannedMealRow: View {
    @Environment(AppModel.self) private var app
    let meal: MealEntry
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MealRow(meal: meal)
            FlowLayout(spacing: Space.s) {
                Button(tr("meal.confirmPlan")) { Task { await confirm() } }.accessibilityIdentifier("plan.confirm")
                Button(tr("meal.change")) { app.router.present(.editMeal(meal.id)) }
            }
            .compactActionStyle()
            .padding(.bottom, Space.m)
            if let failure { Notice(.problem, failure) }
        }
    }

    private func confirm() async {
        let id = meal.id
        do {
            try await app.perform { try $0.confirmPlan(mealID: id) }
            // Eaten ahead of the plan means eaten today, so the screen goes where the entry went.
            if app.selectedDay > app.today { app.selectedDay = app.today }
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}
