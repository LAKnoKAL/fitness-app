/// Spreadsheet views of what was eaten.
public enum DiaryTables {
    /// What every day is counted in. The other nutrients of a day are in a table of their own, see `nutrients`.
    private static let main: [NutrientID] = [.energy, .protein, .fat, .carbohydrate]

    /// "energy_food_kcal": what is counted, where it comes from and in which unit.
    private static func column(_ id: NutrientID, _ source: String? = nil) -> String {
        [id.rawValue, source, id.definition.unit.rawValue].compactMap { $0 }.joined(separator: "_")
    }

    /// One row per component, oldest first. Plans and skipped meals are included and say so in `state`, so a
    /// sum of eaten food has to filter on it. Drafts, suggestions and removed meals are left out.
    ///
    /// Date and time are in the reporting zone, the one `dailySummary` groups by. The time stays empty when
    /// only the meal or the day is known.
    public static func mealComponents(_ meals: [MealEntry], calendar: ReportingCalendar) -> CSVTable {
        let mealColumns = ["date", "time", "zone", "meal", "state"]
        let foodColumns = ["food", "amount", "unit"] + NutrientID.labelCore.map { column($0) }
            + ["coverage", "source", "evidence", "estimate"]
        let shown = meals.filter(\.state.isPartOfDiary)
            .sorted { ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString) }
        return CSVTable(columns: mealColumns + foodColumns + ["record_id"], rows: shown.flatMap { meal in
            let start: [CSVCell] = [
                .date(calendar.localDate(of: meal.instant)),
                meal.timePrecision == .exact ? .time(calendar.localTime(of: meal.instant)) : .empty,
                .text(calendar.zoneID), .code("meal", meal.slot.rawValue), .code("state", meal.state.rawValue),
            ]
            // A skipped breakfast has nothing in it, and still is not the same as a day nobody logged.
            let foods = meal.components.isEmpty
                ? [foodColumns.map { _ in CSVCell.empty }] : meal.components.map(cells)
            return foods.map { start + $0 + [.text(meal.id.uuidString)] }
        })
    }

    private static func cells(for component: MealComponent) -> [CSVCell] {
        // The same type that adds up a day, so the rows always agree with the totals.
        var totals = NutrientTotals()
        totals.add(component.contribution)
        return [.text(component.food.name)] + amount(of: component)
            + NutrientID.labelCore.map { .number(ifKnown: totals[$0].knownValue) }
            + [
                .code("coverage", coverage(of: totals).rawValue), .code("source", component.food.source.kind.rawValue),
                .code("evidence", component.portion.evidence.source.rawValue), .flag(isEstimate(component)),
            ]
    }

    /// Many labels say nothing about fibre or salt, and an empty cell shows that by itself. A number that is only a part,
    /// or a missing calorie or macro value, makes the row partial.
    private static func coverage(of totals: NutrientTotals) -> NutrientTotal.Coverage {
        let known = NutrientID.labelCore.map { totals[$0].coverage }
        if known.allSatisfy({ $0 == .none }) { return .none }
        let isWhole = main.allSatisfy { totals[$0].coverage == .complete } && !known.contains(.partial)
        return isWhole ? .complete : .partial
    }

    /// Amount eaten in the unit the nutrition facts use. While it cannot be converted, the amount as stated.
    private static func amount(of component: MealComponent) -> [CSVCell] {
        let portion = component.portion
        if let resolved = portion.resolved {
            return [.number(resolved.amount), .code("unit", component.food.basis.unit.rawValue)]
        }
        if portion.problem == .missing(.amount) { return [.empty, .empty] }
        return [.number(portion.entered.value * portion.entered.fraction), .code("unit", portion.entered.unit.rawValue)]
    }

    private static func isEstimate(_ component: MealComponent) -> Bool {
        component.portion.resolved?.isEstimate == true || component.portion.evidence.source == .visualEstimate
            || component.food.source.kind == .estimate || component.food.energyOrigin == .estimatedFromMacros
    }

    // MARK: Days

    /// One row per day, including days without entries. An empty number means that nothing is known. A number
    /// with `partial` coverage is a subtotal of the food.
    ///
    /// With `supplements` each nutrient has three numbers: from food, from supplements and the sum, which is the one on
    /// Today and in the Diary. Without them the columns still say that they count food only. `notes` adds a column with
    /// what the person wrote about a day.
    public static func dailySummary(
        _ days: [DayIntake], supplements: SupplementIntake? = nil, notes: [LocalDate: String]? = nil
    ) -> CSVTable {
        let sources = supplements == nil ? ["food"] : ["food", "supplements", "total"]
        return CSVTable(
            columns: ["date"] + main.flatMap { id in sources.map { column(id, $0) } + [id.rawValue + "_coverage"] }
                + ["day_complete"] + (notes == nil ? [] : ["note"]),
            rows: days.map { day in
                [.date(day.date)] + main.flatMap { id -> [CSVCell] in
                    let food = food(id, on: day)
                    return amounts(food, supplements.map { $0.days[day.date]?[id] ?? .empty })
                        + [.code("coverage", food.coverage.rawValue)]
                } + [.flag(day.isMarkedComplete)] + (notes.map { [$0[day.date].map { .text($0) } ?? .empty] } ?? [])
            }
        )
    }

    /// Everything beyond calories and macros: a row for each day and each nutrient that food or a supplement states.
    /// Forty more columns in the table of days would be read by nobody.
    public static func nutrients(_ days: [DayIntake], supplements: SupplementIntake? = nil) -> CSVTable {
        let sources = supplements == nil ? ["food"] : ["food", "supplements", "total"]
        return CSVTable(
            columns: ["date", "nutrient", "nutrient_unit"] + sources.map { "amount_" + $0 } + ["coverage", "day_complete"],
            rows: days.flatMap { day -> [[CSVCell]] in
                let taken = supplements.map { $0.days[day.date] ?? [:] }
                return ordered(day.totals.nutrients.union(taken?.keys.map { $0 } ?? [])).compactMap { id in
                    // Without a single entry nobody knows what the food of the day held.
                    let isUnknown = day.consumed.isEmpty && !day.isMarkedComplete
                    let food = isUnknown ? NutrientTotal(known: 0, knownCount: 0, unknownCount: 1) : food(id, on: day)
                    let all = food + (taken?[id] ?? .empty)
                    guard all.knownValue != nil else { return nil }
                    return [.date(day.date), .code("nutrient", id.rawValue), .code("nutrient_unit", id.definition.unit.rawValue)]
                        + amounts(food, taken.map { $0[id] ?? .empty })
                        + [.code("coverage", all.coverage.rawValue), .flag(day.isMarkedComplete)]
                }
            }
        )
    }

    /// Nothing eaten on a day marked complete is a real zero.
    private static func food(_ id: NutrientID, on day: DayIntake) -> NutrientTotal {
        day.consumed.isEmpty && day.isMarkedComplete ? NutrientTotal(known: 0, knownCount: 1, unknownCount: 0) : day.totals[id]
    }

    private static func amounts(_ food: NutrientTotal, _ supplements: NutrientTotal?) -> [CSVCell] {
        guard let supplements else { return [.number(ifKnown: food.knownValue)] }
        return [food, supplements, food + supplements].map { .number(ifKnown: $0.knownValue) }
    }

    /// Label order, then whatever a label or a person named.
    private static func ordered(_ nutrients: Set<NutrientID>) -> [NutrientID] {
        let others = nutrients.subtracting(NutrientID.allKnown).sorted { $0.rawValue < $1.rawValue }
        return NutrientID.allKnown.filter { nutrients.contains($0) && !main.contains($0) } + others
    }
}
