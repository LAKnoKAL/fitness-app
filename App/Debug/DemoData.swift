#if DEBUG
import Foundation
import TrackerDomain
import TrackerStore

/// Synthetic data for UI tests and screenshots. Loaded only by a launch argument in debug builds.
nonisolated enum DemoData {
    static func load(_ name: String, into database: DiaryDatabase, clock: any TimeSource) async throws {
        let calendar = ReportingCalendar(), now = clock.now
        let today = calendar.localDate(of: now)
        try await finishOnboarding(database, today: today, now: now)
        switch name {
        case "fish":
            try await database.update { _ in
                var transaction = DiaryTransaction(action: .saveFood, isUserVisible: false)
                try transaction.create(FoodItem(snapshot: fish))
                return transaction
            }
        case "shake":
            try await database.update { _ in
                var transaction = DiaryTransaction(action: .logMeal, isUserVisible: false)
                try transaction.create(MealEntry(
                    title: "Протеїновий коктейль", slot: .dinner, state: .consumed, instant: now, zoneID: calendar.zoneID,
                    components: [
                        MealComponent(food: powder, quantity: EnteredQuantity(40, .gram)),
                        MealComponent(food: milk, quantity: EnteredQuantity(500, .milliliter)),
                    ]
                ))
                return transaction
            }
        case "week":
            try await loadWeek(database, today: today, calendar: calendar, clock: clock)
            try await ActivityDemo.load(into: database, today: today, calendar: calendar, now: now)
            try await PillsDemo.load(into: database, today: today, calendar: calendar, now: now)
            try await ReportsDemo.load(into: database, today: today, calendar: calendar, now: now)
        default:
            break
        }
    }

    private static func finishOnboarding(_ database: DiaryDatabase, today: LocalDate, now: Date) async throws {
        try await database.update { store in
            var transaction = DiaryTransaction(action: .setGoal, isUserVisible: false)
            let targets: [(GoalMetric, GoalTarget.Style, Rational)] = [
                (.energyIntake, .about, 2200), (.nutrient(.protein), .atLeast, 150), (.nutrient(.fat), .about, 75),
                (.nutrient(.carbohydrate), .about, 230), (.steps, .atLeast, 7000),
            ]
            for (metric, style, value) in targets {
                try transaction.create(GoalRevision(
                    metric: metric, period: .day, target: GoalTarget(style, value), effectiveFrom: today.adding(days: -40),
                    createdAt: now
                ))
            }
            if let stored = try store.find(Preferences.self, Preferences.recordID) {
                var preferences = stored.value
                preferences.hasFinishedOnboarding = true
                try transaction.update(preferences, expecting: stored.revision)
            } else {
                var preferences = Preferences()
                preferences.hasFinishedOnboarding = true
                try transaction.create(preferences)
            }
            return transaction
        }
    }

    static let fish = FoodSnapshot(
        name: "Риба в томатному соусі", basis: .per100g,
        nutrients: NutrientVector(energy: 130, protein: "5.2", fat: "8.1", carbohydrate: "8.3"),
        packaging: Packaging(netWeight: 500), state: .asSold, carbohydrateConvention: .available,
        source: FoodSource(kind: .label)
    )
    static let powder = FoodSnapshot(
        name: "Протеїн ванільний", basis: .per100g,
        nutrients: NutrientVector(energy: 375, protein: 72, fat: "5.8", carbohydrate: "6.1"),
        state: .asSold, carbohydrateConvention: .available, dairy: .explicit, source: FoodSource(kind: .label)
    )
    static let milk = FoodSnapshot(
        name: "Молоко безлактозне 0,2\u{00A0}%", basis: .per100ml,
        nutrients: NutrientVector(energy: 36, protein: "3.4", fat: "0.2", carbohydrate: 5),
        packaging: Packaging(netVolume: 1000), state: .asSold, carbohydrateConvention: .available,
        dairy: .lactoseFree, source: FoodSource(kind: .label)
    )

    /// Seven ordinary days: some complete, one partial, one empty.
    private static func loadWeek(
        _ database: DiaryDatabase, today: LocalDate, calendar: ReportingCalendar, clock: any TimeSource
    ) async throws {
        func reference(_ slug: String, _ grams: Rational) -> MealComponent {
            let food = ReferenceFoods[slug]!.snapshot(named: .ukrainian)
            return MealComponent(id: StableID.make("demo", slug, grams.canonicalText), food: food, quantity: EnteredQuantity(grams, .gram))
        }
        @Sendable func meal(_ offset: Int, _ time: LocalTime, _ slot: MealSlot, _ title: String?, _ parts: [MealComponent],
                  state: MealState = .consumed) -> MealEntry {
            MealEntry(
                title: title, slot: slot, state: state, instant: calendar.instant(on: today.adding(days: offset), at: time),
                zoneID: calendar.zoneID, components: parts.map { MealComponent(food: $0.food, portion: $0.portion) }
            )
        }
        @Sendable func time(_ hour: Int, _ minute: Int) -> LocalTime { LocalTime(hour: hour, minute: minute)! }
        let breakfast = [reference("oatmeal_cooked_water", 300), reference("banana_raw", 110), reference("egg_hard_boiled", 100)]
        let bowl = [reference("chicken_breast_roasted", 180), reference("buckwheat_roasted_cooked", 220), reference("cucumber_raw", 120)]
        let dinner = [reference("salmon_atlantic_farmed_cooked", 170), reference("potatoes_boiled", 250), reference("olive_oil", 10)]
        let shake = [
            MealComponent(food: powder, quantity: EnteredQuantity(40, .gram)),
            MealComponent(food: milk, quantity: EnteredQuantity(500, .milliliter)),
        ]
        let toast = [reference("bread_rye", 80), reference("gouda", 50), reference("tomato_raw", 100)]
        try await database.update { engine in
            var meals: [MealEntry] = []
            for offset in [-6, -5, -4, -2, -1] {
                meals.append(meal(offset, time(8, 40), .breakfast, "Вівсянка з бананом і яйцями", breakfast))
                meals.append(meal(offset, time(13, 20), .lunch, "Гречка з куркою", bowl))
                if offset != -4 { meals.append(meal(offset, time(19, 10), .dinner, "Лосось із картоплею", dinner)) }
                if offset % 2 == 0 { meals.append(meal(offset, time(16, 30), .snack, "Протеїновий коктейль", shake)) }
            }
            meals.append(meal(0, time(8, 35), .breakfast, "Вівсянка з бананом і яйцями", breakfast))
            meals.append(meal(0, time(11, 0), .snack, "Бутерброди з сиром", toast))
            meals.append(meal(0, time(19, 0), .dinner, "Лосось із картоплею", dinner, state: .planned))
            var transaction = DiaryTransaction(action: .logMeal, isUserVisible: false)
            for meal in meals { try transaction.create(meal) }
            for food in [fish, powder, milk] { try transaction.create(FoodItem(snapshot: food, isFavorite: food == fish)) }
            try transaction.create(Recipe(name: "Протеїновий коктейль", ingredients: shake))
            try transaction.create(Batch(
                name: "Рагу з куркою", createdAt: calendar.instant(on: today.adding(days: -1), at: time(18, 0)), zoneID: calendar.zoneID,
                ingredients: bowl, yield: BatchYield(Measure(900, .gram), isMeasured: true)
            ))
            for offset in [-6, -5, -2, -1] {
                try transaction.create(DayReview(date: today.adding(days: offset), intakeComplete: true))
            }
            for (offset, kilograms) in [(-13, "83.9"), (-11, "83.6"), (-10, "83.8"), (-8, "83.5"), (-6, "83.4"), (-4, "83.5"),
                                        (-3, "83.1"), (-1, "83.0")] as [(Int, Rational)] {
                try transaction.create(WeightEntry(
                    kilograms: kilograms, instant: calendar.instant(on: today.adding(days: offset), at: time(7, 30)), zoneID: calendar.zoneID
                ))
            }
            return transaction
        }
    }
}
#endif
