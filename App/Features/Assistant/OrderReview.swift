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
    /// Dishes the person decided on, each with its own button.
    private(set) var entries: [MealReview] = []
    /// Names that fit the last words equally well.
    private(set) var unclear: [String] = []
    private(set) var problem: String?
    private let message: ConversationMessage
    private let draftID: UUID?

    init(_ images: [RecognizedImage], message: ConversationMessage, draftID: UUID?) {
        self.message = message
        self.draftID = draftID
        // The same pictures give the same entries, also after the app was closed in between.
        var session = OrderSession(id: draftID ?? message.id)
        session.add(images)
        self.session = session
    }

    /// Everything the ranking depends on besides the diary.
    struct Question: Hashable {
        let dishes: [UUID]
        let size: OrderSize?
        let hours: Rational?
        let revision: Int
    }
    func question(in app: AppModel) -> Question {
        Question(dishes: session.openDishes.map(\.id), size: size, hours: hoursToNextMeal, revision: app.changeCount)
    }

    func refresh(in app: AppModel) async {
        let dishes = session.openDishes, day = app.selectedDay, calendar = app.calendar, now = app.clock.now
        let preferences = app.preferences.diet, size = size, hours = hoursToNextMeal
        do {
            let result = try await app.load { store in
                let overview = try DayOverview.load(day, calendar: calendar, now: now, from: store)
                var request = OrderRequest(day: day, goals: overview.goals, intake: overview.intake, preferences: preferences)
                request.size = size
                request.hoursToNextMeal = hours
                return MenuRanker().advise(dishes, for: request)
            }
            if !Task.isCancelled { advice = result }
        } catch {
            problem = UserMessage.text(for: error)
        }
    }

    /// Dishes that came with an answer from outside.
    func add(_ dishes: [MenuDish]) { session.add(dishes) }

    // MARK: The person's words and taps

    /// Words that came with the pictures, such as "підбери обід, я дуже голодний".
    func hearRequest(in app: AppModel) {
        for answer in OrderAnswer.mentions(in: message.text, about: session, now: app.clock.now, calendar: app.calendar) {
            follow(answer, in: app)
        }
    }

    /// False when the words are about something else.
    func hear(_ text: String, in app: AppModel) -> Bool {
        let answers = OrderAnswer.read(text, about: session, now: app.clock.now, calendar: app.calendar)
        guard !answers.isEmpty else { return false }
        unclear = []
        problem = nil
        for (index, answer) in answers.enumerated() { follow(answer, keepingOthers: index > 0, in: app) }
        return true
    }

    private func follow(_ answer: OrderAnswer, keepingOthers: Bool = false, in app: AppModel) {
        switch answer {
        case .decline(let name):
            guard let name = name ?? entries.last?.composer.meal.title ?? advice?.recommendation?.dish.name else { return }
            decline(name)
        case .choose(let choice): choose(choice, keepingOthers: keepingOthers, in: app)
        case .unclear(let names): unclear = names
        case .size(let size): self.size = size
        case .hoursToNextMeal(let hours): hoursToNextMeal = hours
        case .another: if let offered = advice?.recommendation?.dish.name { decline(offered) }
        }
    }

    func decline(_ name: String) {
        guard case .dish(_, let ids) = session.decline(name) else { return }
        let gone = Set(ids.map(session.entryID))
        entries.removeAll { gone.contains($0.composer.meal.id) && !$0.isSaved }
    }

    func restore(_ option: DeclinedOption) { session.restore(option) }

    func take(_ dish: MenuDish, keepingOthers: Bool = false, in app: AppModel) {
        choose(.init(name: dish.name, ids: [dish.id]), keepingOthers: keepingOthers, in: app)
    }

    func choose(_ choice: OrderAnswer.DishChoice, keepingOthers: Bool, in app: AppModel) {
        guard let id = choice.ids.first(where: { id in advice?.recommendation?.id == id }) ?? choice.ids.first else { return }
        do {
            var taken: [MealReview] = []
            if choice.eaten.isPositive {
                try session.choose(id, eaten: choice.eaten, keepingOthers: true)
                taken.append(review(try proposal(id, in: app), role: "eaten", isPlan: !choice.isEaten))
            }
            if choice.kept.isPositive {
                try session.choose(id, eaten: choice.kept, keepingOthers: true)
                var rest = try proposal(id, keptFor: choice.keptFor, in: app)
                // Half now and half later are two entries of one dish.
                if choice.eaten.isPositive { rest.id = StableID.make("menu-order-kept", session.id.uuidString, id.uuidString) }
                taken.append(review(rest, role: "kept", isPlan: true))
            }
            entries = (keepingOthers ? entries : entries.filter(\.isSaved)) + taken
        } catch {
            problem = tr("order.cannotChoose")
        }
    }

    private func review(_ meal: MealEntry, role: String, isPlan: Bool) -> MealReview {
        let review = MealReview(
            meal: meal, operationID: StableID.make("menu-order-save", meal.id.uuidString, role), draftID: draftID
        )
        review.composer.savesAsPlan = isPlan
        return review
    }

    private func proposal(_ id: UUID, keptFor slot: MealSlot? = nil, in app: AppModel) throws -> MealEntry {
        let blank = app.blankMeal(slot: MomentParser.parse(message.text, now: app.clock.now, calendar: app.calendar).slot)
        guard let slot else {
            return try session.proposal(
                for: id, slot: blank.slot, instant: blank.instant, zoneID: blank.zoneID, timePrecision: blank.timePrecision
            )
        }
        let day = app.calendar.localDate(of: blank.instant), time = app.calendar.instant(on: day, at: slot.typicalTime)
        return try session.proposal(
            for: id, slot: slot, instant: time > app.clock.now ? time : app.calendar.instant(on: day.adding(days: 1), at: slot.typicalTime),
            zoneID: blank.zoneID, timePrecision: .mealSlot
        )
    }

    /// Back to the list. Entries that are saved already stay.
    func reconsider() { entries.removeAll { !$0.isSaved } }
}
