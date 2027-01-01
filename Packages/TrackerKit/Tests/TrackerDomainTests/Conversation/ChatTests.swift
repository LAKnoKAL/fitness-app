import Foundation
import Testing
@testable import TrackerDomain

// MARK: The diary before a chat

private func part(_ food: FoodSnapshot, _ value: Rational, _ unit: MeasureUnit = .gram) -> MealComponent {
    MealComponent(food: food, quantity: EnteredQuantity(value, unit))
}

/// Invented foods with round values. Everything a chat needs is named here, so a new bundled food changes no result.
private enum Pantry {
    static let soup = Sample.food("Рибний суп", [55, 4, 2, 5])
    static let bass = Sample.food("Сібас на грилі", [124, "23.6", "2.6", 0])
    static let bread = Sample.food("Хліб житній", [250, 8, 3, 48], packaging: Packaging(pieceWeight: 30))
    static let chicken = Sample.food("Курка", [165, 31, "3.6", 0])
    static let buckwheat = Sample.food("Гречка", [90, "3.4", "0.6", 20])
    static let rice = Sample.food("Рис", [130, "2.7", "0.3", 28])
    static let oil = Sample.food("Олія", [900, 0, 100, 0])
    static let sauce = Sample.food("Соус часниковий", [300, 1, 30, 6])
    static let oats = Sample.food("Вівсянка", [70, "2.4", "1.4", 12])
    static let salmon = Sample.food("Лосось запечений", [206, 22, 12, 0])
    static let salmonDinner = [
        MealComponent(food: salmon, quantity: EnteredQuantity(170, .gram)),
        MealComponent(food: Sample.food("Картопля варена", [86, 2, 0, 20]), quantity: EnteredQuantity(250, .gram)),
    ]
    static let banana = Sample.food("Банан", [90, "1.1", "0.3", "22.8"])
    static let egg = Sample.food("Яйце варене", [155, 13, 11, 1])
    static let cutlet = Sample.food("Котлета", [200, 15, 14, 8])
    static let pancakes = Sample.food("Млинці з маком", [394, "6.3", "25.3", "35.3"])
    static let water = Sample.food("Вода", [0, 0, 0, 0], basis: .per100ml)
    static let apple = Sample.food("Яблуко", [50, 0, 0, 14])

    static let all = [
        soup, bass, bread, chicken, buckwheat, rice, oil, sauce, oats, banana, egg, cutlet, pancakes, water, apple, Sample.powder, Sample.milk,
        Sample.fish,
    ]
}

private enum Before: Sendable {
    /// Only the library.
    case nothing
    /// Soup, sea bass and bread at lunch: 165 + 223.2 + 150 kcal.
    case restaurant
    /// Bread at lunch, the sea bass planned for dinner.
    case breadAndPlan
    /// A shake of 330 kcal, drunk in the evening.
    case shake
    /// Half of that shake is drunk, the other half planned for the next day.
    case halfShake
    /// Powder, milk and a banana planned for the evening.
    case plannedShake
    /// Chicken and buckwheat at lunch, oatmeal at breakfast the day before.
    case chickenLunch
    /// The same with "Не снідав" said in the morning.
    case skippedBreakfast
    /// Fish in tomato sauce, rice and garlic sauce.
    case sauces
    /// The same in English.
    case englishSauces
    /// Rice and chicken planned for lunch.
    case plannedOrder
    /// Salmon and potatoes planned for dinner under a name of their own.
    case plannedDish
    /// The same meals day after day, as in a real diary. Today has breakfast and lunch, and dinner is planned.
    case week

    func bench(at now: Date) throws -> Workbench {
        let bench = Workbench(now: at("2026-12-20", "08:00"))
        for food in Pantry.all { try bench.save(food) }
        let lunch = at("2026-12-21", "13:00"), evening = at("2026-12-21", "19:00")
        let shake = [part(Sample.powder, 40), part(Sample.milk, 500, .milliliter)]
        bench.clock.now = now
        switch self {
        case .nothing: break
        case .restaurant: try bench.log([part(Pantry.soup, 300), part(Pantry.bass, 180), part(Pantry.bread, 2, .slice)], at: lunch)
        case .breadAndPlan:
            try bench.log([part(Pantry.bread, 2, .slice)], at: lunch)
            try bench.log([part(Pantry.bass, 180)], at: evening, slot: .dinner, state: .planned)
        case .shake: try bench.log(shake, at: evening, slot: .dinner, title: "Протеїновий коктейль")
        case .halfShake:
            bench.clock.now = min(now, at("2026-12-21", "20:00"))
            let whole = try bench.log(shake, at: evening, slot: .dinner, title: "Протеїновий коктейль")
            try bench.commit(try bench.editor.split(mealID: whole.id, into: PortionSplit(
                eaten: Rational(1, 2), rest: .init(instant: at("2026-12-22", "09:00"), slot: .breakfast)
            )))
        case .plannedShake: try bench.log(shake + [part(Pantry.banana, 120)], at: at("2026-12-21", "20:00"), slot: .dinner, state: .planned)
        case .chickenLunch, .skippedBreakfast:
            try bench.log([part(Pantry.oats, 250)], at: at("2026-12-20", "08:30"), slot: .breakfast)
            try bench.log([part(Pantry.chicken, 200), part(Pantry.buckwheat, 150)], at: lunch)
            if case .skippedBreakfast = self { try bench.confirm(try bench.reply(to: "не снідав")) }
        case .sauces: try bench.log([part(Sample.fish, 200), part(Pantry.rice, 150), part(Pantry.sauce, 30)], at: lunch)
        case .englishSauces:
            let fish = Sample.food("Fish in tomato sauce", [130, "5.2", "8.1", "8.3"]), garlic = Sample.food("Garlic sauce", [300, 1, 30, 6])
            try bench.log([part(fish, 200), part(Sample.food("Rice", [130, "2.7", "0.3", 28]), 150), part(garlic, 30)], at: lunch)
        case .plannedOrder:
            try bench.log([part(Pantry.rice, 200)], at: lunch, state: .planned, title: "Рис")
            try bench.log([part(Sample.food("Подвійна курка", [215, 21, 12, 6]), 420)], at: lunch, state: .planned, title: "Подвійна курка")
        case .plannedDish: try bench.log(Pantry.salmonDinner, at: evening, slot: .dinner, state: .planned, title: "Лосось із картоплею")
        case .week:
            for date in ["2026-12-17", "2026-12-18", "2026-12-19", "2026-12-20", "2026-12-21"] {
                let isToday = date == "2026-12-21"
                try bench.log([part(Pantry.oats, 250), part(Pantry.banana, 100)], at: at(date, "08:30"), slot: .breakfast, title: "Вівсянка з бананом")
                try bench.log([part(Pantry.chicken, 200), part(Pantry.buckwheat, 150)], at: at(date, "13:00"), title: "Гречка з куркою")
                if !isToday { try bench.log(shake, at: at(date, "16:30"), slot: .snack, title: "Протеїновий коктейль") }
                try bench.log(
                    Pantry.salmonDinner, at: at(date, "19:00"), slot: .dinner, state: isToday ? .planned : .consumed, title: "Лосось із картоплею"
                )
            }
        }
        bench.clock.now = now
        return bench
    }
}

// MARK: The chat itself

/// Leads a conversation the way the app does, without the screen. `[save]` presses the button, `[2]` taps an answer,
/// `[close]` opens a new conversation and `[next day]` lets a day pass.
private final class Chat {
    let bench: Workbench
    var selected: LocalDate?
    private var focus: UUID?
    private var reviews: [(review: PendingReview, plan: Versioned<MealEntry>?, repeats: Int)] = []
    private var change: ChangeProposal?
    /// Changes that something else was said after. They stay on screen, and saving takes the newest first.
    private var waiting: [ChangeProposal] = []
    private var question: ConversationQuestion?
    /// What the last sentence led to.
    private(set) var said = ""

    init(_ bench: Workbench) { self.bench = bench }

    private func context() throws -> ConversationContext {
        try .load(
            from: bench.engine, now: bench.clock.now, calendar: bench.calendar, language: .ukrainian,
            selectedDay: selected ?? bench.calendar.localDate(of: bench.clock.now), focusedMealID: change?.command.mealID ?? focus
        )
    }

    func say(_ text: String) throws {
        if text == "[save]" { return try save() }
        if text == "[close]" { (focus, reviews, change, waiting, question, said) = (nil, [], nil, [], nil, ""); return }
        if text == "[next day]" {
            let today = bench.calendar.localDate(of: bench.clock.now)
            bench.clock.now = bench.calendar.instant(on: today.adding(days: 1), at: bench.calendar.localTime(of: bench.clock.now))
            return
        }
        if text.hasPrefix("["), let index = Int(text.dropFirst().dropLast()) {
            let options = try #require(question?.options)
            return try hear(try #require(options.indices.contains(index - 1) ? options[index - 1].message : nil))
        }
        if let answered = question?.answered(by: text, now: bench.clock.now, calendar: bench.calendar) { return try hear(answered) }
        try hear(ConversationMessage(text: text))
    }

    private func hear(_ message: ConversationMessage) throws {
        question = nil
        if reviews.isEmpty, let proposal = change {
            switch try context().reply(to: message, about: proposal) {
            case .confirm: try save()
            case .dismiss: (change, said) = (nil, "dismissed")
            case .unchanged: said = "shown again"
            case .changed(let changed): show(.change(changed))
            case .replaced(let reply): show(reply)
            case .other(let reply):
                waiting.append(proposal)
                show(reply)
            }
            return
        }
        switch try context().reply(to: message, about: reviews.map(\.review)) {
        case .confirm: try save()
        case .dismiss:
            reviews.removeFirst()
            said = "dismissed"
        case .dropped(let id):
            reviews.removeAll { $0.review.meal.id == id }
            said = "dismissed"
        case .changed(let changed, let unused):
            let index = reviews.firstIndex { $0.review.meal.id == changed.meal.id }!
            reviews[index].review = changed
            said = summary(changed.meal, isPlan: changed.isPlan) + (unused.isEmpty ? "" : " unused: " + unused.joined(separator: "; "))
        case .unchanged: said = "shown again"
        case .needsSaving: said = "save first"
        case .other(let reply): show(reply)
        }
    }

    private func show(_ reply: ConversationReply) {
        change = nil
        switch reply {
        case .entries(let entries):
            reviews = entries.map { (PendingReview(meal: $0.meal, isPlan: $0.isPlan), $0.plan, $0.possibleRepeats.count) }
            said = entries.map { entry in
                summary(entry.meal, isPlan: entry.isPlan) + (entry.possibleRepeats.isEmpty ? "" : " repeat?") + (entry.plan == nil ? "" : " from plan")
            }.joined(separator: " | ")
        case .change(let proposal):
            change = proposal
            let after = (try? proposal.command.preview(with: bench.editor, operationID: UUID()))?.meals.compactMap(\.after) ?? []
            said = "change " + (after.isEmpty ? "failed" : after.map { summary($0) }.joined(separator: " | "))
                + (proposal.leftOut.isEmpty ? "" : " left out: " + proposal.leftOut.map(\.food.name).joined(separator: ", "))
                + (proposal.possibleRepeats.isEmpty ? "" : " repeat? " + proposal.possibleRepeats.map(\.food.name).joined(separator: ", "))
                + (proposal.unused.isEmpty ? "" : " unused: " + proposal.unused.joined(separator: "; "))
        case .question(let asked):
            question = asked
            let topic = switch asked.topic {
            case .day: "day"
            case .entry: "entry"
            case .component: "component"
            case .amountScope: "scope"
            case .liquid: "liquid"
            case .leftover: "leftover"
            }
            said = "ask \(topic): " + asked.options.map { option in
                switch option.label {
                case .day(let day): "\(day.day)"
                case .entry(let meal): "\(bench.calendar.localDate(of: meal.instant).day) \(meal.slot.rawValue)"
                case .component(let component): component.food.name
                case .whole: "whole"
                case .portion(let share), .share(let share): share.canonicalText
                case .water: "water"
                case .liquid(let food): food.name
                case .otherLiquid: "other"
                }
            }.joined(separator: ", ")
        case .needsMenu: said = "needs menu"
        case .needsPicture: said = "needs picture"
        case .medicine: said = "medicine"
        case .weight(let kilograms, _): said = "weight \(kilograms.canonicalText)"
        case .daySummary(let day): said = "summary \(day.day)"
        case .nothing(.notUnderstood): said = "not understood"
        case .nothing(.notFound(let name)): said = "not found: \(name)"
        case .nothing(.batchFinished(let name)): said = "finished: \(name)"
        case .nothing(.unchanged(let name)): said = "unchanged: \(name)"
        }
    }

    private func save() throws {
        if !reviews.isEmpty {
            let (review, plan, _) = reviews.removeFirst()
            var meal = review.meal
            if let plan {
                try meal.transition(to: review.isPlan ? .planned : .consumed, at: bench.clock.now)
                try bench.commit(try bench.editor.replace(meal, expecting: plan.revision, action: .confirmPlan))
            } else {
                try bench.commit(try EntryConfirmation(meal: meal, isPlan: review.isPlan, operationID: UUID()).preview(with: bench.editor))
            }
            focus = meal.id
        } else if let proposal = change {
            let preview = try proposal.command.preview(with: bench.editor, operationID: UUID())
            try bench.commit(preview)
            focus = preview.meals.first.flatMap { ($0.after ?? $0.before)?.id }
            change = waiting.popLast()
        } else {
            Issue.record("Nothing to save after: \(said)")
        }
        said = "saved"
    }

    // MARK: In words

    /// "21 dinner: Рибний суп 300". `isPlan` is what a review will be saved as, whatever its entry was before.
    private func summary(_ meal: MealEntry, isPlan: Bool? = nil) -> String {
        let state = isPlan.map { $0 ? " planned" : "" } ?? (meal.state == .consumed ? "" : " \(meal.state.rawValue)")
        let foods = meal.components.map { component in
            component.food.name + " " + (component.portion.resolved?.amount.text(places: 1, trimmingZeros: true) ?? "?")
        }
        return "\(bench.calendar.localDate(of: meal.instant).day) \(meal.slot.rawValue)\(state)"
            + (foods.isEmpty ? "" : ": " + foods.joined(separator: ", "))
    }

    /// Every entry of the diary in the order of the days, without deleted ones.
    func diary() throws -> [String] {
        try bench.engine.fetch(MealEntry.self).map(\.value).filter { $0.state != .voided }
            .sorted { ($0.instant, $0.slot.rawValue, $0.displayName) < ($1.instant, $1.slot.rawValue, $1.displayName) }
            .map { summary($0) }
    }

    /// Eaten energy by day, rounded: "21: 330".
    func energy() throws -> String {
        try ["2026-12-20", "2026-12-21", "2026-12-22", "2026-12-23"].compactMap { iso in
            try bench.energy(.day, iso).map { "\(day(iso).day): \($0.text(places: 0))" }
        }.joined(separator: ", ")
    }
}

/// One conversation with its result.
private struct Talk: Sendable, CustomTestStringConvertible {
    /// The finding it comes from, or what it varies.
    let id: String
    var before = Before.nothing
    /// Day of December and time.
    var now = "21 21:00"
    /// Another day on screen.
    var on: String?
    let say: [String]
    /// What the last sentence leads to, before anything is pressed.
    let proposes: String
    /// Eaten energy by day once the proposal is saved. `nil` when nothing is there to save.
    var energy: String?
    /// The whole diary then, where energy alone would not show the mistake.
    var diary: [String]?

    var testDescription: String { id + ": " + say.joined(separator: " / ") }

    func check() throws {
        let parts = now.split(separator: " ").map(String.init)
        let chat = Chat(try before.bench(at: at("2026-12-\(parts[0])", parts[1])))
        chat.selected = on.map { day("2026-12-\($0)") }
        for text in say { try chat.say(text) }
        #expect(chat.said == proposes)
        guard energy != nil || diary != nil else { return }
        if proposes != "saved" { try chat.say("[save]") }
        if let energy { #expect(try chat.energy() == energy) }
        if let diary { #expect(try chat.diary() == diary) }
    }
}

// MARK: - The chats

/// Whole conversations: the diary before, what is said, what is proposed, and what the day holds after saving.
@Suite struct ChatTests {
    // MARK: The answer to the app's question

    @Test(arguments: [
        Talk(id: "diary-3a", say: ["2 млинці з маком, по 3 в упаковці", "300 г"], proposes: "21 dinner: Млинці з маком 200", energy: "21: 788"),
        Talk(id: "diary-3b", say: ["2 варених яйця", "60 г"], proposes: "21 dinner: Яйце варене 120", energy: "21: 186"),
        Talk(id: "diary-3b", say: ["2 варених яйця", "одне 60 г"], proposes: "21 dinner: Яйце варене 120"),
        Talk(id: "diary-3b", say: ["2 варених яйця", "по 60 г"], proposes: "21 dinner: Яйце варене 120"),
        Talk(id: "a bare number", say: ["2 варених яйця", "60"], proposes: "21 dinner: Яйце варене 120"),
        Talk(id: "diary-3c", say: ["3 котлети", "кожна 80 г"], proposes: "21 dinner: Котлета 240", energy: "21: 480"),
        Talk(id: "diary-3c", say: ["3 cutlets", "80 g each"], proposes: "21 dinner: Cutlets 240"),
        Talk(id: "diary-3d", say: ["2 порції рибного супу", "250 г"], proposes: "21 dinner: Рибний суп 500", energy: "21: 275"),
        Talk(id: "diary-3e", say: ["2 млинці з маком", "упаковка 300 г, 3 штуки"], proposes: "21 dinner: Млинці з маком 200", energy: "21: 788"),
        Talk(id: "diary-3e", say: ["2 млинці з маком", "упаковка 300 г"], proposes: "21 dinner: Млинці з маком ?"),
        Talk(id: "in two steps", say: ["2 млинці з маком", "упаковка 300 г", "3 штуки"], proposes: "21 dinner: Млинці з маком 200"),
        Talk(id: "only a total is a total", say: ["2 варених яйця", "разом 110 г"], proposes: "21 dinner: Яйце варене 110"),
        Talk(id: "eaten is a total", say: ["2 варених яйця", "з'їв 110 г"], proposes: "21 dinner: Яйце варене 110"),
        Talk(id: "after saving", say: ["2 варених яйця", "[save]", "яйця по 60 г"], proposes: "change 21 dinner: Яйце варене 120", energy: "21: 186"),
        Talk(id: "after saving", say: ["2 варених яйця", "[save]", "по 60 г"], proposes: "change 21 dinner: Яйце варене 120", energy: "21: 186"),
        Talk(id: "each of two foods", say: ["курка і рис", "по 150 г"], proposes: "21 dinner: Курка 150, Рис 150"),
        Talk(id: "one of two foods", say: ["курка і рис", "150 г"], proposes: "ask component: Курка, Рис"),
        Talk(id: "which one, in words", say: ["курка і рис", "150 г", "рис"], proposes: "21 dinner: Курка ?, Рис 150"),
    ])
    fileprivate func anAnswerFillsInWhatWasAsked(_ talk: Talk) throws { try talk.check() }

    @Test(arguments: [
        Talk(id: "photos-15", say: ["риба в томатному соусі", "все"], proposes: "21 dinner: Риба в томатному соусі 500", energy: "21: 650"),
        Talk(id: "photos-15", say: ["риба в томатному соусі", "усе"], proposes: "21 dinner: Риба в томатному соусі 500"),
        Talk(id: "photos-15", say: ["риба в томатному соусі", "повністю"], proposes: "21 dinner: Риба в томатному соусі 500"),
        Talk(id: "photos-15", say: ["риба в томатному соусі", "майже все"], proposes: "shown again"),
        Talk(id: "photos-16", say: ["риба в томатному соусі", "all of it"], proposes: "21 dinner: Риба в томатному соусі 500"),
        Talk(id: "photos-16", say: ["риба в томатному соусі", "everything"], proposes: "21 dinner: Риба в томатному соусі 500"),
        Talk(id: "photos-16", say: ["риба в томатному соусі", "the whole thing"], proposes: "21 dinner: Риба в томатному соусі 500"),
        Talk(id: "photos-16", say: ["риба в томатному соусі", "I ate half"], proposes: "21 dinner: Риба в томатному соусі 250"),
        Talk(id: "photos-16", say: ["риба в томатному соусі", "ate half of it"], proposes: "21 dinner: Риба в томатному соусі 250"),
        Talk(id: "photos-16", say: ["риба в томатному соусі", "I had 200 g"], proposes: "21 dinner: Риба в томатному соусі 200"),
        Talk(id: "photos-16", say: ["риба в томатному соусі", "don't know"], proposes: "shown again"),
        Talk(id: "the rest is gone", say: ["риба в томатному соусі", "половину, решту викинув"], proposes: "21 dinner: Риба в томатному соусі 250"),
        Talk(id: "taken back", say: ["риба в томатному соусі", "половину", "третину"], proposes: "21 dinner: Риба в томатному соусі 166.7"),
        // Nobody knows how big the bowl was, so "все" leaves the next question: the size of one serving.
        Talk(id: "diary-24", say: ["рибний суп", "все"], proposes: "21 dinner: Рибний суп ?"),
        Talk(id: "diary-24", say: ["рибний суп", "все", "300 г"], proposes: "21 dinner: Рибний суп 300", energy: "21: 165"),
        Talk(id: "diary-24", say: ["рибний суп", "точно?"], proposes: "shown again"),
        Talk(id: "diary-24", say: ["рибний суп", "треба"], proposes: "shown again"),
        Talk(id: "photos-15", say: ["рибний суп", "так"], proposes: "shown again"),
        Talk(id: "diary-24", say: ["рибний суп 300 г", "точно?"], proposes: "shown again"),
        Talk(id: "refused", say: ["рибний суп 300 г", "не треба"], proposes: "dismissed"),
        Talk(id: "refused", say: ["рибний суп 300 г", "не записуй"], proposes: "dismissed"),
        Talk(id: "that is all", say: ["рибний суп 300 г", "все"], proposes: "saved", energy: "21: 165"),
    ])
    fileprivate func aShortReplyNeverSavesByMistake(_ talk: Talk) throws { try talk.check() }

    @Test(arguments: [
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "вчора 200 г"], proposes: "20 lunch: Риба в томатному соусі 200", energy: "20: 260"),
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "вчора на вечерю 200 г"], proposes: "20 dinner: Риба в томатному соусі 200"),
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "yesterday 200 g"], proposes: "20 lunch: Риба в томатному соусі 200"),
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "завтра 200 г"], proposes: "22 lunch planned: Риба в томатному соусі 200", energy: ""),
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "200 г на вечерю"], proposes: "21 dinner planned: Риба в томатному соусі 200"),
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "200 g for dinner"], proposes: "21 dinner planned: Риба в томатному соусі 200"),
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "200 г о 9:30"], proposes: "21 breakfast: Риба в томатному соусі 200"),
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "план 200 г"], proposes: "21 lunch planned: Риба в томатному соусі 200"),
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "ще не їв"], proposes: "21 lunch planned: Риба в томатному соусі ?"),
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "залишив 200 г на вечерю"], proposes: "21 dinner planned: Риба в томатному соусі 200"),
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "200 г, решту завтра"],
             proposes: "21 lunch: Риба в томатному соусі 200 unused: решту завтра"),
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "200 г риби і хліб 40 г"],
             proposes: "21 lunch: Риба в томатному соусі 200, Хліб житній 40"),
        Talk(id: "photos-18", now: "21 14:00", say: ["риба в томатному соусі", "половину зараз, половину ввечері"], proposes: "save first"),
        Talk(id: "another food", now: "21 14:00", say: ["риба в томатному соусі", "банан 100 г"], proposes: "21 lunch: Банан 100"),
        Talk(id: "another meal", now: "21 14:00", say: ["риба в томатному соусі 200 г", "на вечерю риба в томатному соусі 150 г"],
             proposes: "21 dinner planned: Риба в томатному соусі 150"),
    ])
    fileprivate func wordsAboutAReviewAlsoSayWhen(_ talk: Talk) throws { try talk.check() }

    // MARK: Plans

    @Test(arguments: [
        Talk(id: "diary-12", before: .breadAndPlan, now: "21 19:30", say: ["на вечерю сібас і 2 скибки хліба"],
             proposes: "change 21 dinner: Сібас на грилі 180, Хліб житній 60 repeat? Хліб житній"),
        Talk(id: "the same bread", before: .breadAndPlan, now: "21 19:30", say: ["на вечерю сібас і 2 скибки хліба", "так, ті самі"],
             proposes: "change 21 dinner: Сібас на грилі 180", energy: "21: 373"),
        Talk(id: "more bread", before: .breadAndPlan, now: "21 19:30", say: ["на вечерю сібас і 2 скибки хліба", "ні, ще"],
             proposes: "change 21 dinner: Сібас на грилі 180, Хліб житній 60", energy: "21: 523"),
        Talk(id: "asked again", before: .breadAndPlan, now: "21 19:30", say: ["на вечерю сібас і 2 скибки хліба", "записуй"], proposes: "shown again"),
        Talk(id: "without the bread", before: .breadAndPlan, now: "21 19:30", say: ["на вечерю сібас"], proposes: "change 21 dinner: Сібас на грилі 180",
             energy: "21: 373", diary: ["21 lunch: Хліб житній 60", "21 dinner: Сібас на грилі 180"]),
        Talk(id: "by its kind", before: .breadAndPlan, now: "21 19:30", say: ["на вечерю риба 150 г"], proposes: "change 21 dinner: Сібас на грилі 150",
             energy: "21: 336"),
        Talk(id: "half of the plan", before: .breadAndPlan, now: "21 19:30", say: ["з'їв половину сібаса"], proposes: "change 21 dinner: Сібас на грилі 90"),
        Talk(id: "eaten earlier", before: .breadAndPlan, now: "21 14:00", say: ["на обід з'їв сібас"], proposes: "change 21 lunch: Сібас на грилі 180"),
        Talk(id: "one of two meals", before: .breadAndPlan, now: "21 20:00", say: ["на сніданок вівсянка 250 г, на вечерю сібас 150 г"],
             proposes: "21 breakfast: Вівсянка 250 | 21 dinner: Сібас на грилі 150 from plan"),
        Talk(id: "by its title", before: .plannedDish, now: "21 20:00", say: ["з'їв лосось з картоплею"],
             proposes: "change 21 dinner: Лосось запечений 170, Картопля варена 250"),
        Talk(id: "by its title, with more", before: .plannedDish, now: "21 20:00", say: ["з'їв лосось з картоплею і банан 100 г"],
             proposes: "change 21 dinner: Лосось запечений 170, Картопля варена 250, Банан 100", energy: "21: 655"),
        Talk(id: "S06", before: .plannedShake, now: "22 09:00", say: ["вчора випив протеїн"],
             proposes: "change 21 dinner: Протеїн 40, Молоко безлактозне 0,2% 500 left out: Банан", energy: "21: 330"),
        Talk(id: "diary-15", before: .plannedShake, now: "22 09:00", say: ["вчора випив протеїн, банан не їв"],
             proposes: "change 21 dinner: Протеїн 40, Молоко безлактозне 0,2% 500 left out: Банан", energy: "21: 330"),
        Talk(id: "two plans fit", now: "21 14:00", say: [
                "на обід завтра сібас 180 г", "[save]", "[close]", "на вечерю завтра сібас 180 г", "[save]", "[close]", "[next day]", "з'їв сібаса",
             ], proposes: "ask entry: 22 dinner, 22 lunch"),
        Talk(id: "one of the two", now: "21 14:00", say: [
                "на обід завтра сібас 180 г", "[save]", "[close]", "на вечерю завтра сібас 180 г", "[save]", "[close]", "[next day]", "з'їв сібаса", "[2]",
             ], proposes: "change 22 lunch: Сібас на грилі 180", energy: "22: 223"),
        Talk(id: "another dish of that kind", before: .plannedOrder, now: "21 13:20", say: ["на обід скляна курка 300 г"], proposes: "21 lunch: Скляна курка 300"),
    ])
    fileprivate func whatWasPlannedIsConfirmedOnce(_ talk: Talk) throws { try talk.check() }

    @Test(arguments: [
        Talk(id: "diary-14", now: "21 12:00", say: ["на вечерю сібас 200 г"], proposes: "21 dinner planned: Сібас на грилі 200", energy: ""),
        Talk(id: "diary-14", now: "21 12:00", say: ["о 19:00 сібас 200 г"], proposes: "21 dinner planned: Сібас на грилі 200", energy: ""),
        Talk(id: "diary-14", now: "21 14:00", say: ["for dinner tonight sea bass 200 g"], proposes: "21 dinner planned: Сибас запечений 200"),
        Talk(id: "diary-14", now: "21 12:00", on: "22", say: ["вівсянка 250 г"], proposes: "22 snack planned: Вівсянка 250", energy: ""),
        Talk(id: "eaten is eaten", now: "21 12:00", on: "22", say: ["з'їв вівсянку 250 г"], proposes: "21 lunch: Вівсянка 250", energy: "21: 175"),
        Talk(id: "the meal has begun", now: "21 12:30", say: ["на обід гречка 200 г"], proposes: "21 lunch: Гречка 200", energy: "21: 180"),
        Talk(id: "the meal has begun", now: "21 17:30", say: ["на вечерю сібас 200 г"], proposes: "21 dinner: Сібас на грилі 200"),
        Talk(id: "one now, one later", now: "21 14:00", say: ["з'їв яблуко 150 г, на вечерю буде сібас 180 г"],
             proposes: "21 lunch: Яблуко 150 | 21 dinner planned: Сібас на грилі 180"),
        Talk(id: "tomorrow's breakfast", now: "21 21:00", say: ["на сніданок з'їм вівсянку 250 г"], proposes: "22 breakfast planned: Вівсянка 250"),
        Talk(id: "tomorrow at eight", now: "21 21:00", say: ["о 8:30 з'їм вівсянку 250 г"], proposes: "22 breakfast planned: Вівсянка 250"),
        Talk(id: "a late lunch", now: "21 14:30", say: ["на обід з'їм рис 200 г"], proposes: "21 lunch planned: Рис 200"),
        Talk(id: "will eat", now: "21 12:30", say: ["з'їм гречку 200 г"], proposes: "21 lunch planned: Гречка 200"),
    ])
    fileprivate func foodThatLiesAheadIsAPlan(_ talk: Talk) throws { try talk.check() }

    @Test(arguments: [
        Talk(id: "diary-13", now: "22 00:30", say: ["о 23:30 з'їв гречку 200 г"], proposes: "21 snack: Гречка 200", energy: "21: 180"),
        Talk(id: "diary-13", now: "22 09:00", say: ["о 22:00 з'їв яблуко 150 г"], proposes: "21 dinner: Яблуко 150", energy: "21: 75"),
        Talk(id: "diary-13", now: "22 09:00", say: ["повечеряв рисом 200 г"], proposes: "21 dinner: Рис 200", energy: "21: 260"),
        Talk(id: "diary-13", now: "22 09:00", say: ["на вечерю був рис 200 г"], proposes: "21 dinner: Рис 200", energy: "21: 260"),
        Talk(id: "after midnight", now: "22 00:30", say: ["на вечерю сібас 200 г"], proposes: "21 dinner: Сібас на грилі 200"),
        Talk(id: "after midnight", now: "22 00:30", say: ["о 23:30 банан 100 г"], proposes: "21 snack: Банан 100"),
        Talk(id: "an early dinner?", now: "22 15:00", say: ["повечеряв рисом 200 г"], proposes: "ask day: 21, 22"),
        Talk(id: "an early dinner", now: "22 15:00", say: ["повечеряв рисом 200 г", "[2]"], proposes: "22 dinner: Рис 200", energy: "22: 260"),
        Talk(id: "the day in words", now: "22 15:00", say: ["повечеряв рисом 200 г", "вчора"], proposes: "21 dinner: Рис 200"),
        Talk(id: "an early lunch?", now: "22 10:30", say: ["пообідав рисом 200 г"], proposes: "ask day: 21, 22"),
        Talk(id: "in the evening", now: "22 19:30", say: ["повечеряв рисом 200 г"], proposes: "22 dinner: Рис 200"),
        Talk(id: "said first", now: "22 09:00", say: ["зараз запишу, вчора на вечерю був рис 200 г"], proposes: "21 dinner: Рис 200"),
        Talk(id: "not eaten either", now: "22 09:00", say: ["не вечеряв"], proposes: "change 21 dinner skipped"),
    ])
    fileprivate func foodToldLateKeepsItsDay(_ talk: Talk) throws { try talk.check() }

    // MARK: Nobody ate it

    @Test(arguments: [
        Talk(id: "diary-15", before: .halfShake, now: "22 21:00", say: ["решту не допив"], proposes: "change 22 breakfast skipped: Протеїновий коктейль 0.5",
             energy: "21: 165"),
        Talk(id: "diary-15", before: .halfShake, now: "22 21:00", say: ["I didn't drink the rest"],
             proposes: "change 22 breakfast skipped: Протеїновий коктейль 0.5", energy: "21: 165"),
        Talk(id: "diary-15", before: .halfShake, now: "22 21:00", say: ["решту коктейлю вилив"],
             proposes: "change 22 breakfast skipped: Протеїновий коктейль 0.5", energy: "21: 165"),
        Talk(id: "what was poured out is gone", before: .halfShake, now: "22 21:00", say: ["решту коктейлю вилив", "[save]", "допив решту коктейлю"],
             proposes: "finished: Протеїновий коктейль"),
        Talk(id: "what was not drunk is still there", before: .halfShake, now: "22 21:00", say: ["решту не допив", "[save]", "допив решту"],
             proposes: "22 dinner: Протеїновий коктейль 0.5", energy: "21: 165, 22: 165"),
        Talk(id: "diary-15", say: ["з'їв рис 200 г, банан не їв"], proposes: "21 dinner: Рис 200", energy: "21: 260"),
        Talk(id: "at lunch", before: .restaurant, say: ["хліб не їв"], proposes: "change 21 lunch: Рибний суп 300, Сібас на грилі 180", energy: "21: 388"),
        Talk(id: "at lunch", before: .restaurant, say: ["I didn't eat the bread"], proposes: "change 21 lunch: Рибний суп 300, Сібас на грилі 180"),
        Talk(id: "not in the diary", before: .restaurant, say: ["борщ не їв"], proposes: "not found: борщ"),
        Talk(id: "photos-12", before: .plannedOrder, now: "21 13:20", say: ["Подвійну курку відмовили"], proposes: "change 21 lunch voided",
             energy: "", diary: ["21 lunch planned: Рис 200"]),
        Talk(id: "photos-12", before: .plannedOrder, now: "21 13:20", say: ["подвійну курку не привезли"], proposes: "change 21 lunch voided"),
        Talk(id: "photos-12", before: .plannedOrder, now: "21 13:20", say: ["подвійної курки немає"], proposes: "change 21 lunch voided"),
        Talk(id: "photos-12", before: .plannedOrder, now: "21 13:20", say: ["they didn't bring the rice"], proposes: "change 21 lunch voided"),
        Talk(id: "photos-12", before: .plannedOrder, now: "21 13:20", say: ["ryżu nie przywieźli"], proposes: "change 21 lunch voided"),
        Talk(id: "eaten at lunch", before: .restaurant, say: ["хліба немає"], proposes: "not found: хліба"),
        Talk(id: "still ahead", before: .breadAndPlan, now: "21 18:00", say: ["сібаса ще не їв"], proposes: "unchanged: Сібас на грилі"),
        Talk(id: "something else instead", say: ["не хліб, а рис 200 г"], proposes: "21 dinner: Рис 200"),
        Talk(id: "something else instead", before: .restaurant, say: ["не хліб, а рис 200 г"],
             proposes: "change 21 lunch: Рибний суп 300, Сібас на грилі 180, Рис 200"),
        Talk(id: "not ordered", before: .plannedOrder, now: "21 13:20", say: ["борщ відмовили"], proposes: "not found: борщ"),
    ])
    fileprivate func whatNobodyAteIsNotCounted(_ talk: Talk) throws { try talk.check() }

    @Test(arguments: [
        Talk(id: "diary-11", before: .sauces, say: ["половину рису викинув"], proposes: "change 21 lunch: Риба в томатному соусі 200, Рис 75, Соус часниковий 30",
             energy: "21: 448"),
        Talk(id: "diary-11", before: .sauces, say: ["залишив 50 г рису"], proposes: "change 21 lunch: Риба в томатному соусі 200, Рис 100, Соус часниковий 30",
             energy: "21: 480"),
        Talk(id: "diary-11", before: .sauces, say: ["не доїв 50 г рису"], proposes: "change 21 lunch: Риба в томатному соусі 200, Рис 100, Соус часниковий 30"),
        Talk(id: "diary-11", before: .sauces, say: ["threw away half of the rice"], proposes: "change 21 lunch: Риба в томатному соусі 200, Рис 75, Соус часниковий 30"),
        Talk(id: "how much was left?", before: .sauces, say: ["рис не доїв"], proposes: "ask leftover: 0.25, 0.5, 0.75, 1"),
        Talk(id: "how much was left?", before: .sauces, say: ["рис не доїв", "[2]"], proposes: "change 21 lunch: Риба в томатному соусі 200, Рис 75, Соус часниковий 30"),
        Talk(id: "answered in words", before: .sauces, say: ["рис не доїв", "половину"], proposes: "change 21 lunch: Риба в томатному соусі 200, Рис 75, Соус часниковий 30"),
        Talk(id: "by weight", before: .sauces, say: ["рис не доїв", "50 г"], proposes: "change 21 lunch: Риба в томатному соусі 200, Рис 100, Соус часниковий 30"),
        Talk(id: "nothing of it", before: .sauces, say: ["рис не доїв", "все"], proposes: "change 21 lunch: Риба в томатному соусі 200, Соус часниковий 30",
             energy: "21: 350"),
        Talk(id: "new food", say: ["курка 300 г, залишив 100 г"], proposes: "21 dinner: Курка 200", energy: "21: 330"),
        Talk(id: "new food", say: ["залишив 100 г з 300 г курки"], proposes: "21 dinner: Курка 200"),
        Talk(id: "new food", say: ["chicken 300 g, left 100 g"], proposes: "21 dinner: Куряча грудка запечена, без шкіри 200"),
        Talk(id: "diary-11", say: ["рис 300 г, не доїв 50 г"], proposes: "21 dinner: Рис 250"),
        Talk(id: "diary-11", say: ["курка 300 г, половину залишив"], proposes: "21 dinner: Курка 150"),
        Talk(id: "diary-11", say: ["rice 300 g, 100 g left"], proposes: "21 dinner: Рис білий довгозернистий, варений 200"),
        Talk(id: "diary-11", say: ["rice 300 g, threw away 100 g"], proposes: "21 dinner: Рис білий довгозернистий, варений 200"),
        Talk(id: "diary-11", now: "21 14:00", say: ["пообідав рисом 300 г, залишив 100 г"], proposes: "21 lunch: Рис 200", energy: "21: 260"),
        Talk(id: "diary-11", say: ["на вечерю рис 200 г, решту залишив"], proposes: "21 dinner: Рис 200", energy: "21: 260"),
        Talk(id: "diary-11", say: ["for dinner sea bass 200 g, left 50 g"], proposes: "21 dinner: Сибас запечений 150"),
        Talk(id: "diary-11", say: ["курка 200 г, з них 50 г кістки"], proposes: "21 dinner: Курка 150", energy: "21: 248"),
        Talk(id: "diary-11", say: ["цілий сібас 400 г"], proposes: "21 dinner: Сібас на грилі ?"),
        Talk(id: "diary-11", say: ["цілий сібас 400 г", "250 г"], proposes: "21 dinner: Сібас на грилі 250", energy: "21: 310"),
        Talk(id: "named twice", say: ["курка 300 г і рис 200 г, залишив 50 г рису"], proposes: "21 dinner: Курка 300, Рис 150"),
        Talk(id: "named twice", say: ["курка 300 г і рис 200 г, рис не доїв"], proposes: "21 dinner: Курка 300, Рис ?"),
        Talk(id: "named twice", say: ["рис 200 г і курка 300 г, з'їв половину рису"], proposes: "21 dinner: Рис 100, Курка 300"),
        Talk(id: "two portions", say: ["рис 200 г, потім ще рис 100 г"], proposes: "21 dinner: Рис 200, Рис 100"),
        Talk(id: "of what was eaten, not of the plan", now: "21 14:00", say: [
                "рис 200 г, половину залишив на вечерю", "[save]", "[save]", "[close]", "рис не доїв",
             ], proposes: "ask leftover: 0.25, 0.5, 0.75, 1"),
        Talk(id: "new food, how much?", say: ["з'їв рис 200 г, не доїв"], proposes: "21 dinner: Рис ?"),
        Talk(id: "new food, how much?", say: ["з'їв рис 200 г, не доїв", "150 г"], proposes: "21 dinner: Рис 150", energy: "21: 195"),
        Talk(id: "served more", say: ["курка 300 г, залишив 100 г", "[save]", "курки було 350 г"], proposes: "change 21 dinner: Курка 250"),
        Talk(id: "eaten in the end", say: ["курка 300 г, залишив 100 г", "[save]", "з'їв 250 г"], proposes: "change 21 dinner: Курка 250"),
        // What was left on the plate was served, so the plan came true.
        Talk(id: "of a plan", before: .breadAndPlan, now: "21 20:00", say: ["з'їв сібас 180 г, залишив 50 г"], proposes: "change 21 dinner: Сібас на грилі 130",
             energy: "21: 311"),
        Talk(id: "of a plan", before: .breadAndPlan, now: "21 20:00", say: ["з'їв сібаса, 50 г залишив"], proposes: "change 21 dinner: Сібас на грилі 130",
             diary: ["21 lunch: Хліб житній 60", "21 dinner: Сібас на грилі 130"]),
        Talk(id: "of a plan", before: .breadAndPlan, now: "21 20:00", say: ["ate the sea bass, left 50 g"], proposes: "change 21 dinner: Сібас на грилі 130"),
        Talk(id: "of a plan", before: .breadAndPlan, now: "21 20:00", say: ["сібаса не доїв", "[2]"], proposes: "change 21 dinner: Сібас на грилі 90",
             energy: "21: 262"),
        Talk(id: "the whole lunch", before: .sauces, say: ["половину обіду не доїв"], proposes: "change 21 lunch: Риба в томатному соусі 100, Рис 75, Соус часниковий 15",
             energy: "21: 273"),
    ])
    fileprivate func whatWasLeftIsTakenOff(_ talk: Talk) throws { try talk.check() }

    // MARK: Parts

    @Test(arguments: [
        Talk(id: "diary-16", say: ["рибний суп 300 г", "[save]", "з'їв половину"], proposes: "change 21 dinner: Рибний суп 150", energy: "21: 83"),
        Talk(id: "taken back", say: ["рибний суп 300 г", "[save]", "з'їв половину", "[save]", "ні, третину"], proposes: "change 21 dinner: Рибний суп 100"),
        Talk(id: "after a colon", say: ["випив половину: протеїн 40 г, молоко 500 мл"], proposes: "21 dinner: Протеїн 20, Молоко безлактозне 0,2% 250"),
        Talk(id: "of one food", before: .chickenLunch, say: ["з'їв половину курки"], proposes: "change 21 lunch: Курка 100, Гречка 150", energy: "20: 175, 21: 300"),
        Talk(id: "of one food", before: .chickenLunch, say: ["ate half of the chicken"], proposes: "change 21 lunch: Курка 100, Гречка 150"),
        Talk(id: "of new food", before: .chickenLunch, say: ["з'їв половину банана"], proposes: "21 dinner: Банан ?"),
        Talk(id: "every food", before: .chickenLunch, say: ["з'їв половину"], proposes: "change 21 lunch: Курка 100, Гречка 75", energy: "20: 175, 21: 233"),
        Talk(id: "diary-16", say: ["протеїн 40 г, молоко 500 мл, випив половину"], proposes: "21 dinner: Протеїн 20, Молоко безлактозне 0,2% 250", energy: "21: 165"),
        Talk(id: "diary-16", before: .shake, say: ["Половину випив"], proposes: "change 21 dinner: Протеїновий коктейль 0.5", energy: "21: 165"),
        Talk(id: "the rest in a message of its own", before: .shake, say: ["Половину випив", "[save]", "решту доп'ю завтра"],
             proposes: "22 dinner planned: Протеїновий коктейль 0.5", energy: "21: 165",
             diary: ["21 dinner: Протеїновий коктейль 0.5", "22 dinner planned: Протеїновий коктейль 0.5"]),
        Talk(id: "diary-16", before: .shake, say: ["половину залишив на завтра"],
             proposes: "change 21 dinner: Протеїновий коктейль 0.5 | 22 dinner planned: Протеїновий коктейль 0.5", energy: "21: 165"),
        Talk(id: "diary-39", before: .shake, say: ["Половину випив ввечері, решту доп'ю завтра"],
             proposes: "change 21 dinner: Протеїновий коктейль 0.5 | 22 dinner planned: Протеїновий коктейль 0.5", energy: "21: 165"),
        Talk(id: "new and divided at once", say: ["зробив протеїн 40 г і молоко 500 мл, половину випив, решту доп'ю завтра"],
             proposes: "21 dinner: Протеїн 20, Молоко безлактозне 0,2% 250 | 22 dinner planned: Протеїн 20, Молоко безлактозне 0,2% 250", energy: "21: 165"),
        Talk(id: "kept for later", now: "21 14:00", say: ["курка 300 г, половину залишив на вечерю"],
             proposes: "21 lunch: Курка 150 | 21 dinner planned: Курка 150", energy: "21: 248"),
        Talk(id: "kept for later", now: "21 14:00", say: ["курка 300 г, 100 г залишив на вечерю"],
             proposes: "21 lunch: Курка 200 | 21 dinner planned: Курка 100"),
        Talk(id: "kept for later", now: "21 14:00", say: ["chicken 300 g, saved half for dinner"],
             proposes: "21 lunch: Куряча грудка запечена, без шкіри 150 | 21 dinner planned: Куряча грудка запечена, без шкіри 150"),
        Talk(id: "with its bones", now: "21 14:00", say: ["курка 300 г, з них 100 г кістки, половину залишив на вечерю"],
             proposes: "21 lunch: Курка 100 | 21 dinner planned: Курка 100", energy: "21: 165"),
        Talk(id: "with its bones", now: "21 14:00", say: ["курка 300 г, з них 100 г кістки", "[save]", "половину курки забрав на вечерю"],
             proposes: "change 21 lunch: Курка 100 | 21 dinner planned: Курка 100"),
        Talk(id: "with its bones", say: ["курка 300 г, з них 100 г кістки", "[save]", "з'їв половину"], proposes: "change 21 dinner: Курка 100"),
        Talk(id: "one of two", now: "21 14:00", say: ["рис 200 г і курка 300 г, половину курки залишив на вечерю"],
             proposes: "21 lunch: Рис 200, Курка 150 | 21 dinner planned: Курка 150", energy: "21: 508"),
        Talk(id: "what was named last", now: "21 14:00", say: ["рис 200 г і курка 300 г, 100 г залишив на вечерю"],
             proposes: "21 lunch: Рис 200, Курка 200 | 21 dinner planned: Курка 100"),
        Talk(id: "eaten by weight", now: "21 14:00", say: ["купив курку 500 г, з'їв 200 г, решту на завтра"],
             proposes: "21 lunch: Курка 200 | 22 lunch planned: Курка 300", energy: "21: 330"),
        Talk(id: "how much is left is not known", now: "21 14:00", say: ["рис 200 г, решту доїм завтра"], proposes: "21 lunch: Рис 200 | 22 lunch planned: Рис ?",
             energy: "21: 260"),
        Talk(id: "litres and grams", now: "21 14:00", say: ["зварив суп 2 л, з'їв 300 г, решту на завтра"],
             proposes: "21 lunch: Рибний суп 300 | 22 lunch planned: Рибний суп ?", energy: "21: 165"),
        Talk(id: "all of it", now: "21 14:00", say: ["курка 300 г, залишив на вечерю"], proposes: "21 dinner planned: Курка 300", energy: ""),
        Talk(id: "each its own verb", now: "21 14:00", say: ["суп 300 г з'їв, сібас 200 г забрав на вечерю"],
             proposes: "21 lunch: Рибний суп 300 | 21 dinner planned: Сібас на грилі 200", energy: "21: 165"),
        Talk(id: "powder with milk", say: ["випив протеїн 40 г, половину залишив на завтра", "[2]"],
             proposes: "21 dinner: Протеїн 20, Молоко безлактозне 0,2% ? | 22 dinner planned: Протеїн 20, Молоко безлактозне 0,2% ?"),
        Talk(id: "new and divided at once", now: "21 14:00", say: ["рибний суп 300 г, третину з'їв, решту на вечерю"],
             proposes: "21 lunch: Рибний суп 100 | 21 dinner planned: Рибний суп 200", energy: "21: 55"),
        Talk(id: "diary-16", before: .halfShake, now: "22 21:00", say: ["випив половину решти"], proposes: "change 22 breakfast: Протеїновий коктейль 0.3",
             energy: "21: 165, 22: 83"),
        Talk(id: "never more than the whole", before: .halfShake, now: "22 21:00", say: ["випив половину решти", "[save]", "допив решту"],
             proposes: "22 dinner: Протеїновий коктейль 0.3", energy: "21: 165, 22: 165"),
        Talk(id: "diary-16", before: .restaurant, now: "21 14:00", say: ["половину сібаса забрав на вечерю"],
             proposes: "change 21 lunch: Рибний суп 300, Сібас на грилі 90, Хліб житній 60 | 21 dinner planned: Сібас на грилі 90", energy: "21: 427"),
        Talk(id: "diary-16", before: .restaurant, now: "21 14:00", say: ["took half of the sea bass for dinner"],
             proposes: "change 21 lunch: Рибний суп 300, Сібас на грилі 90, Хліб житній 60 | 21 dinner planned: Сібас на грилі 90"),
        Talk(id: "one of three foods", before: .restaurant, now: "21 14:00", say: ["половину супу з'їв, решту доїм ввечері"],
             proposes: "change 21 lunch: Рибний суп 150, Сібас на грилі 180, Хліб житній 60 | 21 dinner planned: Рибний суп 150", energy: "21: 456"),
        Talk(id: "by weight", before: .restaurant, now: "21 14:00", say: ["50 г сібаса забрав на вечерю"],
             proposes: "change 21 lunch: Рибний суп 300, Сібас на грилі 130, Хліб житній 60 | 21 dinner planned: Сібас на грилі 50"),
        Talk(id: "diary-16", before: .chickenLunch, say: ["гречки було на 50 г більше"], proposes: "change 21 lunch: Курка 200, Гречка 200", energy: "20: 175, 21: 510"),
        Talk(id: "less", before: .chickenLunch, say: ["гречки було на 50 г менше"], proposes: "change 21 lunch: Курка 200, Гречка 100"),
        Talk(id: "more", before: .chickenLunch, say: ["there was 50 g more buckwheat"], proposes: "change 21 lunch: Курка 200, Гречка 200"),
        Talk(id: "diary-16", before: .chickenLunch, say: ["курка була на 10 г олії"], proposes: "change 21 lunch: Курка 200, Гречка 150, Олія 10", energy: "20: 175, 21: 555"),
    ])
    fileprivate func aPartIsAPartOfTheRightThing(_ talk: Talk) throws { try talk.check() }

    @Test(arguments: [
        Talk(id: "diary-33", before: .halfShake, say: ["решту доп'ю післязавтра"], proposes: "change 23 breakfast planned: Протеїновий коктейль 0.5",
             energy: "21: 165", diary: ["21 dinner: Протеїновий коктейль 0.5", "23 breakfast planned: Протеїновий коктейль 0.5"]),
        Talk(id: "diary-33", before: .halfShake, say: ["решту випив сьогодні"], proposes: "change 21 dinner: Протеїновий коктейль 0.5", energy: "21: 330",
             diary: ["21 dinner: Протеїновий коктейль 0.5", "21 dinner: Протеїновий коктейль 0.5"]),
        Talk(id: "diary-33", before: .halfShake, say: ["drank the rest today"], proposes: "change 21 dinner: Протеїновий коктейль 0.5"),
        Talk(id: "planned for then already", before: .halfShake, say: ["решту доп'ю завтра"], proposes: "unchanged: Протеїновий коктейль"),
        Talk(id: "said again", before: .halfShake, say: ["половину коктейлю залишив на завтра"], proposes: "unchanged: Протеїновий коктейль"),
        Talk(id: "no shared dish", now: "21 14:00", say: ["рис 200 г, половину залишив на вечерю", "[save]", "[save]", "решту рису доїм завтра"],
             proposes: "change 22 dinner planned: Рис 100", diary: ["21 lunch: Рис 100", "22 dinner planned: Рис 100"]),
        Talk(id: "no shared dish", now: "21 14:00", say: ["рис 200 г, половину залишив на вечерю", "[save]", "[save]", "[close]", "доїв решту рису"],
             proposes: "change 21 lunch: Рис 100", energy: "21: 260"),
        Talk(id: "late", before: .halfShake, now: "22 21:00", say: ["решту доп'ю післязавтра"], proposes: "change 24 breakfast planned: Протеїновий коктейль 0.5"),
    ])
    fileprivate func theRestHasOnePlan(_ talk: Talk) throws { try talk.check() }

    // MARK: Taken along

    @Test(arguments: ["Сібас забрав на вечерю", "Сібас забрав додому на вечерю", "Сібас забрав з собою на вечерю", "took the sea bass home for dinner", "сібас взяв на вечерю"])
    func foodTakenAlongLeavesLunch(_ text: String) throws {
        try Talk(
            id: "diary-23", before: .restaurant, now: "21 14:00", say: [text],
            proposes: "change 21 lunch: Рибний суп 300, Хліб житній 60 | 21 dinner planned: Сібас на грилі 180", energy: "21: 315"
        ).check()
    }

    @Test(arguments: [
        Talk(id: "diary-23", before: .restaurant, now: "21 14:00", say: ["сібас і хліб забрав на вечерю"],
             proposes: "change 21 lunch: Рибний суп 300 | 21 dinner planned: Сібас на грилі 180, Хліб житній 60", energy: "21: 165"),
        Talk(id: "only the fish", before: .restaurant, now: "21 14:00", say: ["суп доїв, сібас забрав на вечерю"],
             proposes: "change 21 lunch: Рибний суп 300, Хліб житній 60 | 21 dinner planned: Сібас на грилі 180", energy: "21: 315"),
        Talk(id: "without a word about when", before: .restaurant, now: "21 14:00", say: ["сібас забрав додому"],
             proposes: "change 21 lunch: Рибний суп 300, Хліб житній 60 | 21 dinner planned: Сібас на грилі 180"),
        Talk(id: "how much is the rest?", before: .restaurant, now: "21 14:00", say: ["решту забрав на вечерю"], proposes: "ask leftover: 0.25, 0.5, 0.75, 1"),
        Talk(id: "how much is the rest?", before: .restaurant, now: "21 14:00", say: ["решту забрав на вечерю", "половину"],
             proposes: "change 21 lunch: Рибний суп 150, Сібас на грилі 90, Хліб житній 30 | 21 dinner planned: Рибний суп 150, Сібас на грилі 90, Хліб житній 30",
             energy: "21: 269"),
        Talk(id: "a coffee to go", before: .restaurant, now: "21 14:00", say: ["забрав банан 100 г"], proposes: "21 lunch: Банан 100"),
        Talk(id: "not yet", before: .restaurant, now: "21 14:00", say: ["сібаса ще не їв"],
             proposes: "change 21 lunch: Рибний суп 300, Хліб житній 60 | 21 dinner planned: Сібас на грилі 180"),
        Talk(id: "two fit", before: .restaurant, now: "21 14:00", say: ["рибу забрав на вечерю"], proposes: "ask component: Рибний суп, Сібас на грилі"),
        Talk(id: "never logged", before: .restaurant, now: "21 14:00", say: ["борщ забрав на вечерю"], proposes: "21 dinner planned: Борщ ?"),
        Talk(id: "taken along, never logged", now: "21 14:00", say: ["взяв з собою рис 200 г"], proposes: "21 dinner planned: Рис 200"),
        Talk(id: "taken along, never logged", now: "21 14:00", say: ["took rice 200 g with me"],
             proposes: "21 dinner planned: Рис білий довгозернистий, варений 200"),
        Talk(id: "taken from the shelf", before: .restaurant, now: "21 14:00", say: ["на обід взяв рис 200 г"], proposes: "21 lunch: Рис 200"),
    ])
    fileprivate func whatIsTakenAlongIsFound(_ talk: Talk) throws { try talk.check() }

    // MARK: Corrections

    @Test(arguments: [
        "не 200, а 180 г курки", "not 200 but 180 g chicken", "курки 180 г, не 200", "180 г курки, а не 200", "180 г курки замість 200",
        "nie 200, tylko 180 g kurczaka", "не 200, а 180", "курки було не 200, а 180 г", "зменш курку до 180 г", "reduce the chicken to 180 g",
    ])
    func aWrongAmountIsReplacedAndNotAdded(_ text: String) throws {
        try Talk(
            id: "diary-26", before: .chickenLunch, say: [text], proposes: "change 21 lunch: Курка 180, Гречка 150", energy: "20: 175, 21: 432"
        ).check()
    }

    @Test(arguments: [
        Talk(id: "diary-26", before: .chickenLunch, say: ["не 200, а 180 г курки", "так"], proposes: "saved", energy: "20: 175, 21: 432"),
        Talk(id: "nothing to correct", say: ["не 200, а 180 г курки"], proposes: "not found: курки"),
        Talk(id: "two could be meant", before: .chickenLunch, say: ["а ні, 170"], proposes: "ask component: Курка, Гречка"),
        Talk(id: "diary-26", before: .chickenLunch, say: ["заміни гречку на рис"], proposes: "change 21 lunch: Курка 200, Рис 150", energy: "20: 175, 21: 525"),
        Talk(id: "diary-26", before: .chickenLunch, say: ["заміни гречку на рис 200 г"], proposes: "change 21 lunch: Курка 200, Рис 200"),
        Talk(id: "what was left stays left", say: ["гречка 200 г, залишив 50 г", "[save]", "заміни гречку на рис"], proposes: "change 21 dinner: Рис 150"),
        Talk(id: "unknown stays unknown", say: ["борщ", "[save]", "заміни борщ на рибний суп"], proposes: "change 21 dinner: Рибний суп ?"),
        Talk(id: "not in the diary", before: .chickenLunch, say: ["заміни борщ на рис"], proposes: "not found: борщ"),
        Talk(id: "diary-26", before: .chickenLunch, say: ["збільш гречку до 200 г"], proposes: "change 21 lunch: Курка 200, Гречка 200"),
        Talk(id: "by an amount", before: .chickenLunch, say: ["збільш гречку на 50 г"], proposes: "change 21 lunch: Курка 200, Гречка 200"),
        Talk(id: "by an amount", before: .chickenLunch, say: ["increase buckwheat by 50 g"], proposes: "change 21 lunch: Курка 200, Гречка 200"),
        Talk(id: "ой", before: .chickenLunch, say: ["ой, гречки було 100 г"], proposes: "change 21 lunch: Курка 200, Гречка 100"),
        Talk(id: "diary-45", say: ["рибний суп 300 г", "[save]", "рибний суп 300 г"], proposes: "21 dinner: Рибний суп 300 repeat?", energy: "21: 330"),
        Talk(id: "another amount right after", say: ["рибний суп 300 г", "[save]", "рибний суп 250 г"], proposes: "change 21 dinner: Рибний суп 250"),
        Talk(id: "eaten as well", say: ["рибний суп 300 г", "[save]", "з'їв рибний суп 250 г"], proposes: "21 dinner: Рибний суп 250"),
    ])
    fileprivate func aCorrectionFindsItsEntry(_ talk: Talk) throws { try talk.check() }

    @Test(arguments: [Before.sauces, .englishSauces], ["Відміни соус", "прибери соус", "прибери sauce", "remove the sauce", "no sauce", "usuń sos"])
    fileprivate func theSauceGoesAndTheFishStays(_ before: Before, _ text: String) throws {
        let chat = Chat(try before.bench(at: at("2026-12-21", "21:00")))
        try chat.say(text)
        try chat.say("[save]")
        #expect(try chat.energy() == "21: 455", "diary-27")
    }

    /// Without a sauce of its own the word names no food, and the fish is not removed in its place.
    @Test func whatAFoodComesInIsNotTheFood() throws {
        try Talk(id: "diary-27", say: ["риба в томатному соусі 200 г", "[save]", "прибери соус"], proposes: "not found: соус").check()
    }

    @Test(arguments: [
        "вчорашній сніданок перенеси на сьогодні", "перенеси вчорашній сніданок на сьогодні", "move yesterday's breakfast to today",
        "przenieś wczorajsze śniadanie na dziś",
    ])
    func yesterdaysMealMovesAndTodaysStays(_ text: String) throws {
        try Talk(
            id: "diary-28", before: .chickenLunch, say: [text], proposes: "change 21 breakfast: Вівсянка 250", energy: "21: 640",
            diary: ["21 breakfast: Вівсянка 250", "21 lunch: Курка 200, Гречка 150"]
        ).check()
    }

    @Test(arguments: [
        Talk(id: "diary-28", before: .chickenLunch, say: ["вчорашню вечерю перенеси на сьогодні"], proposes: "not found: вчорашню вечерю"),
        Talk(id: "back", before: .chickenLunch, say: ["перенеси обід на вчора"], proposes: "change 20 lunch: Курка 200, Гречка 150", energy: "20: 640"),
        Talk(id: "ahead", before: .chickenLunch, say: ["перенеси обід на завтра"], proposes: "change 22 lunch planned: Курка 200, Гречка 150", energy: "20: 175"),
        Talk(id: "the wrong meal first", before: .chickenLunch, say: ["це не обід, а вечеря"], proposes: "change 21 dinner: Курка 200, Гречка 150"),
        Talk(id: "the wrong meal last", before: .chickenLunch, say: ["вечеря, а не обід"], proposes: "change 21 dinner: Курка 200, Гречка 150"),
    ])
    fileprivate func anEntryMovesFromWhereItIs(_ talk: Talk) throws { try talk.check() }

    // MARK: In a diary with the same meals every day

    /// Yesterday had the same chicken, and dinner is planned. Neither may be taken for today's lunch.
    @Test(arguments: [
        Talk(id: "new food", before: .week, now: "21 14:00", say: ["курка 300 г, половину залишив на вечерю"],
             proposes: "21 lunch: Курка 150 | 21 dinner planned: Курка 150"),
        Talk(id: "today's lunch", before: .week, now: "21 14:00", say: ["половину курки залишив на вечерю"],
             proposes: "change 21 lunch: Курка 100, Гречка 150 | 21 dinner planned: Курка 100"),
        Talk(id: "today's lunch", before: .week, now: "21 14:00", say: ["залишив 50 г гречки"], proposes: "change 21 lunch: Курка 200, Гречка 100"),
        Talk(id: "today's lunch", before: .week, now: "21 14:00", say: ["з'їв половину обіду"], proposes: "change 21 lunch: Курка 100, Гречка 75"),
        Talk(id: "today's lunch", before: .week, now: "21 14:00", say: ["ate half of my lunch"], proposes: "change 21 lunch: Курка 100, Гречка 75"),
        Talk(id: "today's lunch", before: .week, now: "21 14:00", say: ["з'їв половину"], proposes: "change 21 lunch: Курка 100, Гречка 75"),
        Talk(id: "today's lunch", before: .week, now: "21 14:00", say: ["половину обіду забрав на вечерю"],
             proposes: "change 21 lunch: Курка 100, Гречка 75 | 21 dinner planned: Курка 100, Гречка 75"),
        Talk(id: "today's lunch", before: .week, now: "21 14:00", say: ["гречку забрав додому"],
             proposes: "change 21 lunch: Курка 200 | 21 dinner planned: Гречка 150"),
        Talk(id: "nothing was drunk today", before: .week, now: "21 14:00", say: ["половину випив"], proposes: "not understood"),
        Talk(id: "yesterday's shake is finished", before: .week, now: "21 14:00", say: ["половину коктейлю залишив на завтра"], proposes: "not found: коктейлю"),
        Talk(id: "the evening before", before: .week, now: "22 00:30", say: ["лосось не доїв"], proposes: "ask leftover: 0.25, 0.5, 0.75, 1"),
        Talk(id: "a correction can reach back", before: .week, now: "21 14:00", say: ["вчора курки було 150 г"], proposes: "change 20 lunch: Курка 150, Гречка 150"),
        Talk(id: "planned already", before: .week, now: "21 14:00", say: ["на вечерю лосось"], proposes: "unchanged: Лосось із картоплею"),
        Talk(id: "planned already", before: .week, now: "21 14:00", say: ["на вечерю лосось з картоплею"], proposes: "unchanged: Лосось із картоплею"),
        Talk(id: "planned already", before: .week, now: "21 14:00", say: ["повтори вчорашню вечерю"], proposes: "unchanged: Лосось із картоплею"),
        Talk(id: "planned already", before: .week, now: "21 14:00", say: ["на обід рис 200 г, на вечерю лосось"], proposes: "21 lunch: Рис 200"),
        Talk(id: "another amount", before: .week, now: "21 14:00", say: ["на вечерю риба 150 г"],
             proposes: "change 21 dinner planned: Лосось запечений 150, Картопля варена 250"),
        Talk(id: "one more dish", before: .week, now: "21 14:00", say: ["на вечерю лосось і рис 150 г"],
             proposes: "change 21 dinner planned: Лосось запечений 170, Картопля варена 250, Рис 150"),
        Talk(id: "another day", before: .week, now: "21 14:00", say: ["завтра на вечерю лосось 200 г"], proposes: "22 dinner planned: Лосось запечений 200"),
        Talk(id: "without a word about food", before: .week, now: "21 20:00", say: ["повечеряв"],
             proposes: "change 21 dinner: Лосось запечений 170, Картопля варена 250"),
        Talk(id: "without a word about food", before: .week, now: "21 20:00", say: ["had dinner"],
             proposes: "change 21 dinner: Лосось запечений 170, Картопля варена 250"),
        Talk(id: "without a word about food", before: .week, now: "21 20:00", say: ["вечеря була така, як планував"],
             proposes: "change 21 dinner: Лосось запечений 170, Картопля варена 250"),
        Talk(id: "without a word about food", before: .week, now: "21 20:00", say: ["вечеря була о 19"],
             proposes: "change 21 dinner: Лосось запечений 170, Картопля варена 250"),
        Talk(id: "without a word about food", before: .week, now: "21 20:00", say: ["з'їв усе, як планував"],
             proposes: "change 21 dinner: Лосось запечений 170, Картопля варена 250"),
        Talk(id: "without a word about food", before: .week, now: "21 20:00", say: ["усе за планом"],
             proposes: "change 21 dinner: Лосось запечений 170, Картопля варена 250"),
        Talk(id: "too early for that plan", before: .week, now: "21 14:00", say: ["усе за планом"], proposes: "not understood"),
        Talk(id: "nothing was planned", before: .chickenLunch, now: "21 20:00", say: ["повечеряв"], proposes: "not understood"),
        // The part of a plan that was eaten counts, and only the rest stays a plan.
        Talk(id: "one part came true", before: .week, now: "21 20:00", say: ["з'їв лосось, картоплю залишив на завтра"],
             proposes: "change 21 dinner: Лосось запечений 170 | 22 dinner planned: Картопля варена 250"),
        Talk(id: "one half came true", before: .week, now: "21 20:00", say: ["половину вечері з'їв, решту доїм завтра"],
             proposes: "change 21 dinner: Лосось запечений 85, Картопля варена 125 | 22 dinner planned: Лосось запечений 85, Картопля варена 125"),
        Talk(id: "with something else", before: .week, now: "21 20:00", say: ["замість лосося був рис 200 г"], proposes: "change 21 dinner: Рис 200, Картопля варена 250"),
        Talk(id: "with another amount", before: .week, now: "21 20:00", say: ["лосося було 200 г"],
             proposes: "change 21 dinner: Лосось запечений 200, Картопля варена 250"),
        Talk(id: "it did not come true", before: .week, now: "21 14:00", say: ["не буду вечеряти"],
             proposes: "change 21 dinner skipped: Лосось запечений 170, Картопля варена 250"),
        Talk(id: "logged already", before: .week, now: "21 14:00", say: ["на обід була гречка з куркою"], proposes: "unchanged: Гречка з куркою"),
        // Meals have no hour that anybody could see.
        Talk(id: "only the hour", before: .week, now: "21 14:00", say: ["сніданок був о 9"], proposes: "unchanged: Вівсянка з бананом"),
        Talk(id: "a question", before: .week, now: "21 14:00", say: ["скільки я сьогодні з'їв?"], proposes: "summary 21"),
        Talk(id: "a question", before: .week, now: "21 14:00", say: ["що було вчора на вечерю?"], proposes: "summary 20"),
        Talk(id: "a question", before: .week, now: "21 14:00", say: ["що на вечерю?"], proposes: "needs menu"),
    ])
    fileprivate func theRightMealOfManyIsFound(_ talk: Talk) throws { try talk.check() }

    // MARK: Before a change is saved

    /// What is said next is about the entry as the proposed change leaves it. Nothing that waits is lost on the way.
    @Test(arguments: [
        Talk(id: "talk-second-change", before: .plannedDish, now: "21 20:00", say: ["з'їв лосось з картоплею", "картоплі було 100 г"],
             proposes: "change 21 dinner: Лосось запечений 170, Картопля варена 100", energy: "21: 436"),
        Talk(id: "talk-second-change", before: .restaurant, say: ["супу було 200 г", "а хліба 30 г"],
             proposes: "change 21 lunch: Рибний суп 200, Сібас на грилі 180, Хліб житній 30", energy: "21: 408"),
        Talk(id: "a new value for the same food", before: .chickenLunch, say: ["курки було 180 г", "ні, 150 г"],
             proposes: "change 21 lunch: Курка 150, Гречка 150"),
        Talk(id: "the day as well", before: .chickenLunch, say: ["курки було 180 г", "це було вчора"], proposes: "change 20 lunch: Курка 180, Гречка 150"),
        Talk(id: "talk-second-change", now: "21 21:00", say: ["обід пропустив", "і вечерю пропустив", "[save]", "[save]"], proposes: "saved",
             diary: ["21 lunch skipped", "21 dinner skipped"]),
        Talk(id: "divided another way", before: .restaurant, now: "21 14:00", say: ["половину сібаса забрав на вечерю", "ні, третину сібаса забрав на вечерю"],
             proposes: "change 21 lunch: Рибний суп 300, Сібас на грилі 120, Хліб житній 60 | 21 dinner planned: Сібас на грилі 60"),
        Talk(id: "another meal", before: .week, now: "21 14:00", say: ["курки було 180 г", "а на сніданок банана було 50 г", "[save]", "[save]", "[close]", "видали вчорашню вечерю"],
             proposes: "change 20 dinner voided: Лосось запечений 170, Картопля варена 250"),
        Talk(id: "refused", before: .chickenLunch, say: ["курки було 180 г", "ні"], proposes: "dismissed", diary: nil),
    ])
    fileprivate func aChangeOnScreenTakesMoreWords(_ talk: Talk) throws { try talk.check() }

    /// "Сібас не їв" takes back one of two meals, and the other one still waits.
    @Test func takingOneMealBackKeepsTheOther() throws {
        let chat = Chat(try Before.nothing.bench(at: at("2026-12-21", "20:30")))
        for text in ["на обід борщ 300 г, на вечерю сібас 180 г", "сібас не їв", "[save]"] { try chat.say(text) }
        #expect(try chat.diary().map { $0.prefix(8) } == ["21 lunch"])
    }

    // MARK: Skipped and deleted

    @Test(arguments: [
        Talk(id: "diary-29", before: .skippedBreakfast, now: "21 14:00", say: ["видали сніданок"], proposes: "change 21 breakfast voided",
             diary: ["20 breakfast: Вівсянка 250", "21 lunch: Курка 200, Гречка 150"]),
        Talk(id: "diary-29", before: .skippedBreakfast, now: "21 14:00", say: ["прибери пропуск"], proposes: "change 21 breakfast voided"),
        Talk(id: "diary-29", before: .skippedBreakfast, now: "21 14:00", say: ["сніданок був о 9"], proposes: "change 21 breakfast voided"),
        Talk(id: "said twice", before: .skippedBreakfast, now: "21 14:00", say: ["не снідав"], proposes: "unchanged: не снідав"),
        Talk(id: "diary-47", say: ["didn't have dinner"], proposes: "change 21 dinner skipped", energy: ""),
        Talk(id: "diary-47", say: ["no dinner today"], proposes: "change 21 dinner skipped"),
        Talk(id: "diary-47", say: ["nie jadłem kolacji"], proposes: "change 21 dinner skipped"),
        Talk(id: "diary-47", say: ["bez śniadania"], proposes: "change 21 breakfast skipped"),
        Talk(id: "diary-47", before: .chickenLunch, now: "22 13:00", say: ["to samo co wczoraj na obiad"], proposes: "22 lunch: Курка 200, Гречка 150"),
        Talk(id: "diary-47", before: .chickenLunch, now: "22 13:00", say: ["same as yesterday for lunch"], proposes: "22 lunch: Курка 200, Гречка 150"),
        Talk(id: "nothing to copy", say: ["to samo co wczoraj na kolację"], proposes: "not found: to samo co wczoraj na kolację"),
        Talk(id: "nothing to copy", say: ["те саме, що вчора на вечерю"], proposes: "not found: те саме, що вчора на вечерю"),
        // What was served comes again, without its bones.
        Talk(id: "food-3", now: "21 14:00", say: ["курка 300 г, з них 100 г кістки", "[save]", "повтори обід"], proposes: "21 lunch: Курка 200 repeat?"),
        Talk(id: "a copy that lies ahead", before: .chickenLunch, now: "22 08:00", say: ["повтори вчорашній обід"], proposes: "22 lunch planned: Курка 200, Гречка 150"),
        Talk(id: "diary-48", say: ["рибний суп 300 г", "[save]", "видали"], proposes: "change 21 dinner voided: Рибний суп 300", energy: "", diary: []),
        Talk(id: "diary-48", say: ["рибний суп 300 г", "[save]", "видали це"], proposes: "change 21 dinner voided: Рибний суп 300"),
        Talk(id: "diary-48", say: ["рибний суп 300 г", "[save]", "видали останній запис"], proposes: "change 21 dinner voided: Рибний суп 300"),
        Talk(id: "diary-48", say: ["рибний суп 300 г", "[save]", "скасуй"], proposes: "change 21 dinner voided: Рибний суп 300"),
        Talk(id: "nothing in focus", before: .chickenLunch, say: ["видали"], proposes: "ask entry: 21 lunch"),
        Talk(id: "nothing there", say: ["видали"], proposes: "not understood"),
    ])
    fileprivate func skippedAndDeletedAreNotTheSame(_ talk: Talk) throws { try talk.check() }

    // MARK: Powder

    @Test(arguments: [
        Talk(id: "diary-31", now: "22 09:00", say: ["Вчора випив протеїн"], proposes: "ask liquid: water, Молоко безлактозне 0,2%, other"),
        Talk(id: "with milk", now: "22 09:00", say: ["Вчора випив протеїн", "[2]", "500 мл", "40 г"],
             proposes: "21 snack: Протеїн 40, Молоко безлактозне 0,2% 500", energy: "21: 330"),
        Talk(id: "typed", now: "22 09:00", say: ["Вчора випив протеїн 40 г", "з молоком 300 мл"],
             proposes: "21 snack: Протеїн 40, Молоко безлактозне 0,2% 300", energy: "21: 258"),
        Talk(id: "with water", now: "22 09:00", say: ["Вчора випив протеїн 40 г", "на воді"], proposes: "21 snack: Протеїн 40", energy: "21: 150"),
        Talk(id: "something else", now: "22 09:00", say: ["Вчора випив протеїн 40 г", "[3]"], proposes: "21 snack: Протеїн 40, Рідина ?"),
        Talk(id: "diary-15", say: ["випив протеїн 40 г, банан не їв", "[1]"], proposes: "21 dinner: Протеїн 40"),
        Talk(id: "said", say: ["випив протеїн 40 г, молоко 500 мл"], proposes: "21 dinner: Протеїн 40, Молоко безлактозне 0,2% 500"),
        Talk(id: "not drunk", say: ["протеїн 40 г"], proposes: "21 dinner: Протеїн 40"),
    ])
    fileprivate func powderIsDrunkWithSomething(_ talk: Talk) throws { try talk.check() }

    // MARK: Medicine

    @Test(arguments: [
        "D3 2000", "Д3 2000", "B12 1000", "K2 100", "Q10 100", "омега-3 2 шт", "мультивітаміни 1 шт", "парацетамол 500", "аспірин 1", "мелатонін 1 шт",
        "магній B6", "кальцій 500", "амоксицилін 500", "lisinopril 10",
    ])
    func supplementsAndMedicinesAreNoFood(_ text: String) throws {
        try Talk(id: "photos-27", say: [text], proposes: "medicine").check()
    }

    @Test(arguments: [
        Talk(id: "a part of a food", say: ["яйця з омега-3 100 г"], proposes: "21 dinner: Яйця з омега-3 100"),
        Talk(id: "A2 is a kind of milk", say: ["молоко A2 200 мл"], proposes: "21 dinner: Молоко безлактозне 0,2% 200"),
        Talk(id: "at twelve", say: ["обід в 12 рис 200 г"], proposes: "21 lunch: Рис 200"),
        Talk(id: "a juice", say: ["мультивітамінний сік 100 г"], proposes: "21 dinner: Мультивітамінний сік 100"),
    ])
    fileprivate func foodWithSuchAWordStaysFood(_ talk: Talk) throws { try talk.check() }
}
