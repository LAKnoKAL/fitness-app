import Foundation
import Observation
import TrackerDomain

/// One look at a menu: what it offers, what was turned down, and the dishes the person decided on.
/// Ranking happens on the phone. Nothing is eaten or planned until an entry is confirmed.
@Observable
final class OrderReview {
    private(set) var session: OrderSession
    private(set) var advice: OrderAdvice?
    /// `nil` lets the rest of the day decide.
    var size: OrderSize?
    var hoursToNextMeal: Rational?
    /// Grams of protein wanted in this meal. `nil` takes the share of the daily goal.
    var proteinGoal: Rational?
    /// What the draft had about this order was taken over.
    private var isRestored = false
    /// Food ruled out for this order only, as it was said: "риби".
    private(set) var without: [String] = []
    /// Dishes the person decided on, each with its own button.
    private(set) var entries: [MealReview] = []
    /// Names that fit the last words equally well.
    private(set) var unclear: [String] = []
    /// Food in the last words that is no dish of this menu, and parts to leave out that the dish does not seem to have.
    private(set) var notCounted: [String] = []
    private(set) var notApplied: [String] = []
    private(set) var problem: String?
    private let message: ConversationMessage
    private let draftID: UUID?
    /// Set when the pictures are older than this conversation. The dish belongs to that moment.
    private let takenAt: Date?
    /// Dish of each review.
    private var dishes: [UUID: UUID] = [:]
    /// Reviews of a mere "беру". The next one takes their place, unlike food that was eaten or taken along.
    private var orders: Set<UUID> = []
    /// Dishes whose values the person knows from before.
    private var records: [FoodSnapshot] = []

    init(_ images: [RecognizedImage], message: ConversationMessage, draftID: UUID?, takenAt: Date? = nil) {
        self.message = message
        self.draftID = draftID
        self.takenAt = takenAt
        // The same pictures give the same entries, also after the app was closed in between.
        var session = OrderSession(id: draftID ?? message.id)
        session.add(images)
        self.session = session
    }

    /// The same order to go on with beside this one, for an answer that waits until the person asks for it.
    init(copying other: OrderReview) {
        (session, message, draftID, takenAt) = (other.session, other.message, other.draftID, other.takenAt)
        (size, hoursToNextMeal, entries, advice) = (other.size, other.hoursToNextMeal, other.entries, other.advice)
        (dishes, orders, records) = (other.dishes, other.orders, other.records)
        (without, proteinGoal) = (other.without, other.proteinGoal)
    }

    /// Everything the ranking depends on besides the diary.
    struct Question: Hashable {
        let dishes: [UUID]
        let size: OrderSize?
        let hours: Rational?
        let protein: Rational?
        let without: [String]
        let revision: Int
    }
    func question(in app: AppModel) -> Question {
        Question(
            dishes: session.openDishes.map(\.id), size: size, hours: hoursToNextMeal, protein: proteinGoal, without: without,
            revision: app.changeCount
        )
    }

    /// Names of the ingredients are stored with an entry, so they are in the language of the app from the start.
    private func estimator(in app: AppModel) -> DishEstimator { DishEstimator(records: records, language: app.preferences.language) }

    func refresh(in app: AppModel) async {
        let dishes = session.openDishes, day = app.selectedDay, calendar = app.calendar, now = app.clock.now
        await restore(in: app)
        await remember(in: app)
        let size = size, hours = hoursToNextMeal, protein = proteinGoal, language = app.preferences.language
        var preferences = app.preferences.diet
        preferences.exclusions += without
        let avoided = preferences
        do {
            let (result, records) = try await app.load { store in
                let overview = try DayOverview.load(day, calendar: calendar, now: now, from: store)
                var request = OrderRequest(day: day, goals: overview.goals, intake: overview.intake, preferences: avoided)
                request.size = size
                request.hoursToNextMeal = hours
                request.proteinGoal = protein
                let quarter = RecordQuery(instants: now.addingTimeInterval(-90 * 86_400)..<now.addingTimeInterval(86_400))
                let records = DishEstimator.records(
                    library: try store.fetch(FoodItem.self).map(\.value), meals: try store.fetch(MealEntry.self, quarter).map(\.value)
                )
                let ranker = MenuRanker(estimator: DishEstimator(records: records, language: language))
                return (ranker.advise(dishes, for: request), records)
            }
            if !Task.isCancelled { (advice, self.records) = (result, records) }
        } catch {
            problem = UserMessage.text(for: error)
        }
    }

    /// The sheet was closed, and the draft is opened again: what taps decided still holds.
    private func restore(in app: AppModel) async {
        guard !isRestored else { return }
        isRestored = true
        guard let draftID, let notes = try? await app.load({ try $0.find(AssistantDraft.self, draftID)?.value.order }) else { return }
        for option in notes.declined where !session.declined.contains(option) { decline(option.name) }
        size = size ?? notes.size
        hoursToNextMeal = hoursToNextMeal ?? notes.hoursToNextMeal
        proteinGoal = proteinGoal ?? notes.proteinGoal
    }

    private func remember(in app: AppModel) async {
        guard let draftID else { return }
        var notes = AssistantDraft.OrderNotes()
        (notes.declined, notes.size, notes.hoursToNextMeal, notes.proteinGoal) = (session.declined, size, hoursToNextMeal, proteinGoal)
        let kept = notes
        await app.drafts.change(draftID, in: app) { draft in
            guard draft.order != nil || kept != AssistantDraft.OrderNotes() else { return }
            try draft.remember(kept)
        }
    }

    /// Dishes that came with an answer from outside.
    func add(_ dishes: [MenuDish]) { session.add(dishes) }

    /// Another page of the same menu. What was turned down or chosen stays.
    func add(_ images: [RecognizedImage]) { session.add(images) }

    // MARK: The person's words and taps

    /// Words that came with the pictures, such as "підбери обід, я дуже голодний". Once the person has decided something, the
    /// first words are not read again.
    func hearRequest(in app: AppModel) {
        guard entries.isEmpty, session.declined.isEmpty else { return }
        let answers = OrderAnswer.mentions(in: message.text, about: session, now: app.clock.now, calendar: app.calendar)
        // "Підбери обід без риби" is about the whole menu, "скляну курку без рису" about one dish.
        if !answers.contains(where: { if case .choose = $0 { true } else { false } }) { exclude(OrderAnswer.exclusions(in: message.text)) }
        for (index, answer) in answers.enumerated() {
            follow(answer, keepingOthers: index > 0, saying: answers.count == 1 ? message.text : "", in: app)
        }
    }

    /// False when the words are about something else.
    func hear(_ text: String, in app: AppModel) -> Bool {
        let answers = OrderAnswer.read(text, about: session, now: app.clock.now, calendar: app.calendar)
        guard !answers.isEmpty else {
            // With a dish on screen "без рису" is about that one.
            let exclusions = entries.contains { !$0.isSaved } ? [] : OrderAnswer.exclusions(in: text)
            exclude(exclusions)
            return !exclusions.isEmpty
        }
        (unclear, notCounted, notApplied, problem) = ([], [], [], nil)
        // "Юшку з'їв, сібас забрав на вечерю": with two dishes the time belongs to one of them.
        for (index, answer) in answers.enumerated() { follow(answer, keepingOthers: index > 0, saying: answers.count == 1 ? text : "", in: app) }
        return true
    }

    private func follow(_ answer: OrderAnswer, keepingOthers: Bool, saying words: String = "", in app: AppModel) {
        switch answer {
        case .decline(let name):
            // The title of an entry says more than the name: "2 × Скляна курка, без соусу".
            let last = entries.last.flatMap { review in session.dishes.first { $0.id == dishes[review.id] }?.name }
            guard let name = name ?? last ?? advice?.recommendation?.dish.name else { return }
            decline(name)
        case .choose(let choice): choose(choice, keepingOthers: keepingOthers, saying: words, in: app)
        case .unclear(let names): unclear = names
        case .size(let size): self.size = size
        case .hoursToNextMeal(let hours): hoursToNextMeal = hours
        case .another: if let offered = advice?.recommendation?.dish.name { decline(offered) }
        }
    }

    private func exclude(_ foods: [String]) { without += foods.filter { !without.contains($0) } }

    /// The person wants it after all.
    func allow(_ food: String) { without.removeAll { $0 == food } }

    func decline(_ name: String) {
        guard case .dish(_, let ids) = session.decline(name) else { return }
        // Also the half that was to be taken along.
        entries.removeAll { review in !review.isSaved && dishes[review.id].map(ids.contains) ?? false }
    }

    /// The person said that they did not have it.
    func drop(_ mealID: UUID) { entries.removeAll { $0.composer.meal.id == mealID } }

    /// Entries that were taken back leave the list, and the dish can be chosen again.
    func takeBack(_ operationID: UUID) { entries.removeAll { $0.composer.savedOperationID == operationID } }

    func restore(_ option: DeclinedOption) { session.restore(option) }

    func take(_ dish: MenuDish, keepingOthers: Bool = false, in app: AppModel) {
        choose(.init(name: dish.name, ids: [dish.id]), keepingOthers: keepingOthers, in: app)
    }

    func choose(_ choice: OrderAnswer.DishChoice, keepingOthers: Bool, saying words: String = "", in app: AppModel) {
        guard let id = choice.ids.first(where: { id in advice?.recommendation?.id == id }) ?? choice.ids.first else { return }
        let isOrder = !choice.isEaten && !choice.kept.isPositive
        let others = keepingOthers ? entries : entries.filter { review in
            review.isSaved || (dishes[review.id] != id && !(isOrder && orders.contains(review.id)))
        }
        // A dish has one entry, however often it is asked for. Only "Додати ще страву" makes a second portion of it.
        let number = keepingOthers ? others.count { dishes[$0.id] == id } : 0
        do {
            var taken: [MealReview] = []
            if choice.eaten.isPositive {
                try session.choose(id, eaten: choice.eaten, count: choice.count, without: choice.without, keepingOthers: true)
                // "Половину заберу на вечерю" says when the other half is for.
                let (meal, isPlan) = dated(try proposal(id, in: app), choice, by: choice.kept.isPositive ? "" : words, in: app)
                taken.append(review(numbered(meal, number), of: id, isPlan: isPlan))
            }
            if choice.kept.isPositive {
                try session.choose(id, eaten: choice.kept, count: choice.count, without: choice.without, keepingOthers: true)
                var rest = try proposal(id, keptFor: choice.keptFor, on: choice.keptOn, in: app)
                // Half now and half later are two entries of one dish.
                if choice.eaten.isPositive { rest.id = StableID.make("menu-order-kept", session.id.uuidString, id.uuidString) }
                taken.append(review(numbered(rest, number), of: id, isPlan: true))
            }
            if isOrder { orders.formUnion(taken.map(\.id)) }
            entries = others + taken
            notCounted += choice.notCounted
            notApplied += session.unknownParts(of: id, estimator: estimator(in: app))
        } catch {
            problem = tr("order.cannotChoose")
        }
    }

    private func numbered(_ meal: MealEntry, _ number: Int) -> MealEntry {
        guard number > 0 else { return meal }
        var copy = meal
        copy.id = StableID.make("menu-order-again", meal.id.uuidString, String(number))
        copy.components = meal.components.map { component in
            var again = component
            again.id = StableID.make("menu-order-again", component.id.uuidString, String(number))
            return again
        }
        return copy
    }

    /// "Порахуй як обід тільки скляну курку": the words that chose the dish say when, then those that came with the pictures.
    private func dated(_ meal: MealEntry, _ choice: OrderAnswer.DishChoice, by words: String, in app: AppModel) -> (MealEntry, isPlan: Bool) {
        // "Підбери обід" is about whatever is chosen later. Words that chose a dish themselves were about that dish.
        let isRequest = !OrderAnswer.mentions(in: message.text, about: session, now: app.clock.now, calendar: app.calendar)
            .contains { if case .choose = $0 { true } else { false } }
        // "Скляну курку і рис на обід": of several dishes each knows its own meal.
        var meal = meal
        let own = words.isEmpty ? choice.slot : nil
        if let slot = own ?? (words.isEmpty && choice.day != nil ? meal.slot : nil) {
            let day = choice.day ?? app.calendar.localDate(of: meal.instant)
            (meal.slot, meal.timePrecision) = (slot, .mealSlot)
            meal.instant = slot.instant(on: day, isPlan: !choice.isEaten, now: app.clock.now, in: app.calendar)
        }
        let isStated = own != nil || choice.day != nil && words.isEmpty
        let said = [words, isRequest && !isStated ? message.text : ""].lazy.compactMap {
            meal.dated(by: $0, now: app.clock.now, calendar: app.calendar, selectedDay: app.selectedDay)
        }.first
        let day = app.calendar.localDate(of: (said?.meal ?? meal).instant)
        let isPlan = day > app.today || (day == app.today && (said?.isPlan == true || !choice.isEaten))
        return (said?.meal ?? meal, isPlan)
    }

    /// The entry has the same identity whenever the dish is chosen, so it is never there twice. The operation is a new one each
    /// time, or an entry that was taken back could not be stored again.
    private func review(_ meal: MealEntry, of dish: UUID, isPlan: Bool) -> MealReview {
        let review = MealReview(meal: meal, isPlan: isPlan, operationID: UUID(), draftID: draftID)
        dishes[review.id] = dish
        return review
    }

    private func proposal(_ id: UUID, keptFor slot: MealSlot? = nil, on stated: LocalDate? = nil, in app: AppModel) throws -> MealEntry {
        let blank = app.blankMeal(at: takenAt), estimator = estimator(in: app)
        guard slot != nil || stated != nil else {
            return try session.proposal(
                for: id, slot: blank.slot, instant: blank.instant, zoneID: blank.zoneID, timePrecision: blank.timePrecision, estimator: estimator
            )
        }
        let slot = slot ?? blank.slot, day = stated ?? app.calendar.localDate(of: blank.instant)
        let time = app.calendar.instant(on: day, at: slot.typicalTime), isAhead = stated != nil || time > app.clock.now
        return try session.proposal(
            for: id, slot: slot, instant: isAhead ? time : app.calendar.instant(on: day.adding(days: 1), at: slot.typicalTime),
            zoneID: blank.zoneID, timePrecision: .mealSlot, estimator: estimator
        )
    }

    /// Back to the list. Entries that are saved already stay.
    func reconsider() { entries.removeAll { !$0.isSaved } }
}
