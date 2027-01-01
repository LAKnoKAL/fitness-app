import SwiftUI
import TrackerDomain

/// "Підбери вечерю" without a menu: usual meals that suit the rest of the day, then the way to photograph one.
/// Taking a meal opens its review.
struct MealIdeasBlock<Rest: View>: View {
    @Environment(AppModel.self) private var app
    let words: String
    let onTake: (RepeatableMeal) -> Void
    /// Told whether there are ideas above it.
    @ViewBuilder let rest: (Bool) -> Rest
    @State private var ideas: [MealIdea] = []
    @State private var target: Rational?

    var body: some View {
        // Always there, also without ideas: a task on an empty group would never run.
        VStack(alignment: .leading, spacing: Space.xl) {
            if !ideas.isEmpty {
                LabelSection(tr("ideas.title")) {
                    ForEach(ideas) { idea in
                        if idea.id != ideas.first?.id { Rule() }
                        Button { onTake(idea.meal) } label: {
                            LabelRow(name: idea.meal.title, value: app.display.energy(idea.energy), detail: detail(idea), opens: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("ideas.meal")
                    }
                    FootNote(tr("ideas.hint"))
                }
            }
            rest(!ideas.isEmpty)
        }
        .task(id: app.changeCount) { await load() }
    }

    private func detail(_ idea: MealIdea) -> String {
        let day = idea.projection.withDish[.energy].known
        var lines = [target.map { tr("ideas.day", app.display.energy(day, unit: false), app.display.energy($0)) } ?? tr("ideas.dayOnly", app.display.energy(day))]
        if let protein = idea.meal.totals[.protein].completeValue {
            lines.insert(tr("nutrient.protein") + " " + app.display.nutrient(.protein, protein), at: 0)
        }
        if idea.notices.contains(where: OrderText.isCaution) { lines.append(tr("ideas.check")) }
        return lines.joined(separator: "\n")
    }

    private func load() async {
        let day = app.selectedDay, calendar = app.calendar, now = app.clock.now
        let slot = MomentParser.parse(words, now: now, calendar: calendar).slot
        // "Підбери вечерю без риби"
        var diet = app.preferences.diet
        diet.exclusions += OrderAnswer.exclusions(in: words)
        let preferences = diet
        let found = try? await app.load { store in
            let overview = try DayOverview.load(day, calendar: calendar, now: now, from: store)
            let meals = MealSuggestions.repeatable(from: try AddHome.recentMeals(before: now, in: store), now: now, limit: 40)
            let request = OrderRequest(day: day, goals: overview.goals, intake: overview.intake, preferences: preferences)
            return (MealSuggestions.ideas(from: meals, slot: slot, for: request), overview.target(.energy))
        }
        ideas = found?.0 ?? []
        target = found?.1?.ceiling
    }
}
