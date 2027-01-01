import Foundation

/// What the conversation may look at. All of it is on the phone, and none of it is ever sent anywhere.
public struct ConversationContext: Sendable {
    public let now: Date
    public let calendar: ReportingCalendar
    /// Where the person is. On a trip the days are still those of `calendar`, and lunch is when it is noon outside.
    let zoneID: String
    public let language: AppLanguage
    /// Day on screen. Used when a message names no day.
    public let selectedDay: LocalDate
    /// Entries from the last weeks and plans ahead, newest first. Removed ones are left out.
    public let meals: [Versioned<MealEntry>]
    public let batches: [Versioned<Batch>]
    public let foods: [FoodItem]
    public let recipes: [Recipe]
    public let habits: [FoodHabit]
    /// Entries that only tell which foods this person eats. No message finds or changes them.
    let background: [MealEntry]
    /// Entry the person is talking about: the one they opened, or the last one this conversation changed.
    public var focusedMealID: UUID?
    /// Entries on screen that nobody has confirmed yet, looked at before everything that is saved.
    let reviewed: [UUID]

    /// Foods eaten in this time are recognised by name.
    static let memoryDays = 90
    static let daysAhead = 14

    public init(
        now: Date, calendar: ReportingCalendar, language: AppLanguage, selectedDay: LocalDate,
        meals: [Versioned<MealEntry>] = [], batches: [Versioned<Batch>] = [], foods: [FoodItem] = [],
        recipes: [Recipe] = [], habits: [FoodHabit] = [], background: [MealEntry] = [], focusedMealID: UUID? = nil,
        reviewed: [UUID] = [], zoneID: String? = nil
    ) {
        self.zoneID = zoneID ?? calendar.zoneID
        self.now = now
        self.calendar = calendar
        self.language = language
        self.selectedDay = selectedDay
        self.meals = meals.filter { $0.value.state != .voided && $0.value.state != .draft }
            .sorted { ($0.value.instant, $0.id.uuidString) > ($1.value.instant, $1.id.uuidString) }
        self.batches = batches
        self.foods = foods
        self.recipes = recipes
        self.habits = habits
        self.background = background
        self.focusedMealID = focusedMealID
        self.reviewed = reviewed
    }

    public static func load(
        from reader: RecordReading, now: Date, calendar: ReportingCalendar, language: AppLanguage,
        selectedDay: LocalDate, focusedMealID: UUID? = nil, zoneID: String? = nil
    ) throws -> ConversationContext {
        let today = calendar.localDate(of: now)
        let window = calendar.interval(of: DayRange(
            start: min(today, selectedDay).adding(days: -memoryDays), end: max(today, selectedDay).adding(days: daysAhead)
        ))
        return ConversationContext(
            now: now, calendar: calendar, language: language, selectedDay: selectedDay,
            meals: try reader.fetch(MealEntry.self, RecordQuery(instants: window)),
            batches: try reader.fetch(Batch.self, RecordQuery(instants: window)),
            foods: try reader.fetch(FoodItem.self, .all).map(\.value),
            recipes: try reader.fetch(Recipe.self, .all).map(\.value),
            habits: try reader.fetch(FoodHabit.self, .all).map(\.value), focusedMealID: focusedMealID, zoneID: zoneID
        )
    }

    var today: LocalDate { calendar.localDate(of: now) }
    /// The hour outside, which decides what meal it is.
    var clockTime: LocalTime { ReportingCalendar(zoneID: zoneID).localTime(of: now) }
    var focusedMeal: Versioned<MealEntry>? { focusedMealID.flatMap { id in meals.first { $0.id == id } } }
    var isReviewing: Bool { !reviewed.isEmpty }

    func day(of meal: MealEntry) -> LocalDate { calendar.localDate(of: meal.instant) }
}
