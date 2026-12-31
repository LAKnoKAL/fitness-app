import Foundation

/// Old messages about food that the person pasted, turned into dated drafts to choose from. It happens on the phone.
///
/// Only the person's own words become drafts. Answers of an assistant repeat the same food, so they are shown and left
/// out. Medicine is never read, whoever it is for. Nothing is stored before a line is ticked.
public struct PastMessages: Sendable, Equatable {
    public struct Draft: Sendable, Hashable, Identifiable {
        public enum Concern: String, Sendable, Hashable, CaseIterable {
            /// The diary has the same food in the same amount that day.
            case isInDiary
            /// The same food stands further up in the text.
            case isRepeated
            /// The text only says it was planned.
            case isPlan
            /// An amount or a composition is missing.
            case isIncomplete
            /// The text names no day, so it got the one chosen for the whole text.
            case isDayAssumed
            /// Written after midnight about the dinner before it.
            case isLastEvening
        }

        public var meal: MealEntry
        public let items: [ProposedItem]
        /// The person's words, with the corrections that followed.
        public let texts: [String]
        public let concerns: Set<Concern>
        public var id: UUID { meal.id }
        /// Ticked from the start: nothing speaks against it.
        public var isSuggested: Bool { concerns.isSubset(of: [.isDayAssumed, .isLastEvening]) }
    }

    public struct LeftOut: Sendable, Hashable, Identifiable {
        public enum Reason: String, Sendable, Hashable, CaseIterable {
            /// Written by an assistant.
            case assistant
            /// Written by somebody else in the same chat.
            case otherPerson
            /// Totals and budgets, which the diary works out itself.
            case summary
            case medicine
            case weight
            /// Taken back further down in the text.
            case withdrawn
            /// Several foods or entries fit the words.
            case unclear
            /// Food and what happened to it in one sentence.
            case severalActions
            case notFood
        }

        public let id: UUID
        public let text: String
        public let reason: Reason
        /// Only what was left out by its form can be read after all.
        public var canBeRead: Bool { reason == .assistant || reason == .summary }
    }

    /// Oldest first.
    public private(set) var drafts: [Draft] = []
    public private(set) var leftOut: [LeftOut] = []
    /// Names in a chat of several people. Until the person says which one is theirs, nothing is read.
    public private(set) var senders: [String] = []

    /// - Parameters:
    ///   - assumed: Day of messages that name none.
    ///   - sender: Name of the person in a chat of several people, one of `senders`.
    ///   - readAnyway: Lines that were left out by their form and that the person wants read.
    public static func read(
        _ text: String, day assumed: LocalDate, sender: String? = nil, readAnyway: Set<UUID> = [], now: Date,
        calendar: ReportingCalendar, language: AppLanguage, reader: RecordReading
    ) throws -> PastMessages {
        var result = PastMessages()
        let lines = PastLine.read(text, day: assumed, now: now, calendar: calendar)
        var names: [String] = []
        for case .named(let name) in lines.map(\.author) where !names.contains(name) { names.append(name) }
        // One name alone is the person's own. Next to "я" or "you" every name is somebody else's.
        let isMarked = lines.contains { $0.author == .person }
        if !isMarked, names.count > 1 {
            result.senders = names
            guard sender != nil else { return result }
        }
        let others = Set(isMarked ? names : names.count > 1 ? names.filter { $0 != sender } : [])
        let first = lines.compactMap(\.day).min() ?? assumed
        let diary = try ConversationContext.load(
            from: reader, now: now, calendar: calendar, language: language, selectedDay: min(first, assumed)
        )
        var pass = PastReading(diary: diary, assumed: assumed)
        var seen: [String: Int] = [:]
        for line in lines {
            // The same line on the same day keeps its identity, so pasting a text twice cannot double the diary.
            let key = "\((line.day ?? assumed).iso) \(TextNormalizer.normalize(line.text))"
            seen[key, default: 0] += 1
            let id = StableID.make("past-message", key, String(seen[key]!))
            try pass.read(line, id: id, isForced: readAnyway.contains(id), others: others)
        }
        (result.drafts, result.leftOut) = try pass.finish { try reader.find(MealEntry.self, $0) != nil }
        return result
    }
}

/// Goes through the lines with a diary of its own, so that a correction finds the entry it is about and never a real one.
private struct PastReading {
    let diary: ConversationContext
    let assumed: LocalDate
    private let scratch: StoreEngine
    private var items: [UUID: [ProposedItem]] = [:]
    private var texts: [UUID: [String]] = [:]
    private var assumedDays: Set<UUID> = []
    private var lastEvenings: Set<UUID> = []
    private var order: [UUID] = []
    private var leftOut: [PastMessages.LeftOut] = []

    init(diary: ConversationContext, assumed: LocalDate) {
        self.diary = diary
        self.assumed = assumed
        scratch = StoreEngine(backend: InMemoryBackend(), clock: FixedTimeSource(diary.now))
    }

    mutating func read(_ line: PastLine, id: UUID, isForced: Bool, others: Set<String>) throws {
        func leave(_ reason: PastMessages.LeftOut.Reason) { leftOut.append(.init(id: id, text: line.text, reason: reason)) }
        let day = line.day ?? assumed
        // Sent at that time, or at the end of the day it was written for.
        let instant = min(diary.now, diary.calendar.instant(on: day, at: line.time ?? LocalTime(hour: 23, minute: 59)!))
        let context = ConversationContext(
            now: instant, calendar: diary.calendar, language: diary.language, selectedDay: day,
            meals: try scratch.fetch(MealEntry.self, .all), foods: diary.foods, recipes: diary.recipes, habits: diary.habits,
            background: diary.meals.map(\.value)
        )
        var message = ConversationMessage(id: id, text: line.content)
        let note = ConversationNote(message, in: context)
        if note.isAboutMedicine { return leave(.medicine) }
        if case .named(let name) = line.author, others.contains(name) { return leave(.otherPerson) }
        if line.author == .assistant, !isForced { return leave(.assistant) }
        if !isForced, Self.isSummary(note) { return leave(.summary) }

        let engine = ConversationEngine(context)
        var reply = engine.reply(to: message)
        var isDayAssumed = line.day == nil && note.moments.allSatisfy { $0.day == nil }
        if case .question(let question) = reply, question.topic == .day {
            // Old messages mostly look back: "в понеділок" is the last one before the message.
            let days = question.options.compactMap { if case .day(let day) = $0.label { day } else { nil } }
            message.answers.day = days.filter { $0 <= day }.max() ?? days.min()
            isDayAssumed = true
            reply = engine.reply(to: message)
        }
        if case .question(let question) = reply, let open = question.options.first(where: { $0.label == .otherLiquid }) {
            // Nobody can be asked what the powder was mixed with, so the draft stays incomplete.
            reply = engine.reply(to: open.message)
        }
        switch reply {
        case .entries(let entries):
            for var entry in entries {
                if line.time == nil, entry.meal.timePrecision == .exact, note.moments.allSatisfy({ $0.time == nil }) {
                    // Nobody said when. The end of the day only served to place the message after everything before it.
                    entry.meal.instant = context.calendar.instant(on: context.day(of: entry.meal), at: .noon)
                        .addingTimeInterval(Double(order.count))
                    entry.meal.timePrecision = .dayOnly
                }
                let editor = DiaryEditor(reader: scratch, calendar: context.calendar, clock: FixedTimeSource(instant))
                if let plan = entry.plan {
                    // One of several meals in a line can be the plan of an earlier line.
                    let change = try editor.confirmPlan(
                        mealID: plan.id, at: entry.meal.instant, slot: entry.meal.slot, components: entry.meal.components,
                        operationID: StableID.make("past-confirm", id.uuidString, plan.id.uuidString)
                    )
                    _ = try scratch.apply(change.transaction)
                    texts[plan.id, default: []].append(line.text)
                    continue
                }
                let change = try editor.add(entry.meal, as: entry.isPlan ? .planned : .consumed, operationID: entry.id)
                _ = try scratch.apply(change.transaction)
                items[entry.id] = entry.items
                texts[entry.id] = [line.text]
                order.append(entry.id)
                if isDayAssumed { assumedDays.insert(entry.id) }
                if note.moments.contains(where: engine.isAboutLastEvening), context.day(of: entry.meal) < day { lastEvenings.insert(entry.id) }
            }
        case .change(let proposal):
            let editor = DiaryEditor(reader: scratch, calendar: context.calendar, clock: FixedTimeSource(instant))
            guard let change = try? proposal.command.preview(with: editor, operationID: id) else { return leave(.unclear) }
            _ = try scratch.apply(change.transaction)
            let changed = change.meals.compactMap { ($0.after ?? $0.before)?.id }
            let earlier = changed.lazy.compactMap { [texts] in texts[$0] }.first ?? []
            for meal in changed {
                // "Половину з'їв, решту завтра" makes a second entry from the first.
                if texts[meal] == nil { order.append(meal) }
                texts[meal] = (texts[meal] ?? earlier) + [line.text]
            }
        case .question: leave(.unclear)
        case .medicine: leave(.medicine)
        case .weight: leave(.weight)
        case .needsMenu, .needsPicture, .daySummary, .nothing:
            leave(note.foods.contains { $0.quantity != nil } ? .severalActions : .notFood)
        }
    }

    /// Everything that is left after the last line, oldest first.
    func finish(isSaved: (UUID) throws -> Bool) throws -> (drafts: [PastMessages.Draft], leftOut: [PastMessages.LeftOut]) {
        var drafts: [PastMessages.Draft] = [], leftOut = leftOut
        for id in order {
            guard let stored = try scratch.find(MealEntry.self, id)?.value, stored.state != .voided, !stored.components.isEmpty else {
                leftOut.append(.init(id: id, text: texts[id]?.joined(separator: "\n") ?? "", reason: .withdrawn))
                continue
            }
            var concerns: Set<PastMessages.Draft.Concern> = []
            let sameDay = diary.meals.map(\.value).filter { $0.state == .consumed && diary.day(of: $0) == diary.day(of: stored) }
            if try isSaved(id) || Self.repeats(stored, sameDay) { concerns.insert(.isInDiary) }
            if Self.repeats(stored, drafts.map(\.meal).filter { diary.day(of: $0) == diary.day(of: stored) }) { concerns.insert(.isRepeated) }
            if stored.state == .planned { concerns.insert(.isPlan) }
            if stored.totals[.energy].completeValue == nil { concerns.insert(.isIncomplete) }
            if assumedDays.contains(id) { concerns.insert(.isDayAssumed) }
            if lastEvenings.contains(id) { concerns.insert(.isLastEvening) }
            let draft = Self.draft(stored, components: try stored.components.flatMap(ownFood(of:)))
            drafts.append(.init(meal: draft, items: items[id] ?? [], texts: texts[id] ?? [], concerns: concerns))
        }
        return (drafts.sorted { ($0.meal.instant, $0.id.uuidString) < ($1.meal.instant, $1.id.uuidString) }, leftOut)
    }

    /// Half of a shake becomes half of what was in it, because the batch exists only while the text is read.
    private func ownFood(of component: MealComponent) throws -> [MealComponent] {
        guard let batchID = component.link?.batchID, let batch = try scratch.find(Batch.self, batchID)?.value else { return [component] }
        let share = component.portion.entered.value * component.portion.entered.fraction
        return batch.ingredients.map { ingredient in
            var entered = ingredient.portion.entered
            entered.fraction *= share
            return MealComponent(
                id: StableID.make("past-share", component.id.uuidString, ingredient.id.uuidString), food: ingredient.food,
                portion: ingredient.portion.problem == .missing(.amount) ? .unknown(for: ingredient.food) : Portion(entered, for: ingredient.food),
                link: ingredient.link, assumptions: ingredient.assumptions
            )
        }
    }

    /// Back to a proposal: what happened in the scratch diary is not part of the person's history.
    private static func draft(_ meal: MealEntry, components: [MealComponent]) -> MealEntry {
        var draft = MealEntry(
            id: meal.id, title: meal.title, slot: meal.slot, state: .proposed, instant: meal.instant, zoneID: meal.zoneID,
            timePrecision: meal.timePrecision, components: components, origin: EntryOrigin(.imported, requestID: meal.origin.requestID)
        )
        draft.note = meal.note
        return draft
    }

    /// Every food of the entry is in one of the others, in the same amount.
    private static func repeats(_ meal: MealEntry, _ others: [MealEntry]) -> Bool {
        let known = others.flatMap(\.components)
        return meal.components.allSatisfy { component in
            known.contains { other in
                // "Рис" in one line may be "Рис білий, варений" in the other.
                max(ConversationEngine.score(component.food.name, other), ConversationEngine.score(other.food.name, component)) >= 0.9
                    && component.portion.resolved?.amount == other.portion.resolved?.amount
            }
        }
    }

    // MARK: Totals

    private static let totals = Set("""
        разом всього усього загалом підсумок підсумки підсумком залишилось залишилося лишилось лишилося залишок ціль норма ліміт \
        баланс дефіцит бюджет спожито з'їдено калорії калорій калорійність ккал кбжу бжу білок білка білки білків жир жиру жири \
        жирів вуглеводи вуглеводів вуглеводів клітковина клітковини за на про день дня сьогодні із з до ще є було та і й \
        total totals sum summary remaining left goal target limit budget balance deficit eaten calories kcal protein fat fats carbs \
        carbohydrates fiber of the for today day and is was \
        razem łącznie podsumowanie zostało cel limit bilans białko białka tłuszcz tłuszcze węglowodany błonnik
        """.split(whereSeparator: \.isWhitespace).flatMap { TextNormalizer.words(String($0)) })

    /// "Разом: 1 450 ккал, 98 г білка". Names nothing but totals and their units.
    private static func isSummary(_ note: ConversationNote) -> Bool {
        let named = note.foods.flatMap { TextNormalizer.words($0.name) }.filter { $0.contains(where: \.isLetter) }
        let isAboutTotals = note.words.contains { totals.contains($0) && !["за", "на", "і", "з", "the", "of"].contains($0) }
        return isAboutTotals && named.allSatisfy(totals.contains) && !note.has(IntentWords.mealVerbs)
    }
}

extension DiaryEditor {
    /// Stores the drafts the person ticked, as one operation that can be taken back as a whole.
    /// What lies ahead becomes a plan, everything else was eaten.
    public func importPast(_ drafts: [PastMessages.Draft], operationID: UUID) throws -> ChangePreview {
        let new = try drafts.filter { try reader.find(MealEntry.self, $0.id) == nil }
        guard !new.isEmpty else { throw DiaryError.nothingToChange }
        let meals = try new.map { draft in
            var meal = draft.meal
            try meal.transition(to: meal.instant > clock.now ? .planned : .consumed, at: clock.now)
            return meal
        }
        // What the words mean today was confirmed later than these messages, so it stays.
        let phrases = try new.flatMap { draft in
            draft.items.compactMap { item in
                draft.meal.components.first { $0.id == item.id }.map { ConfirmedPhrase(text: item.phrase, component: $0) }
            }
        }.filter { item in
            try FoodHabit.phrase(item.text).map { try reader.find(FoodHabit.self, FoodHabit.id(forPhrase: $0)) == nil } ?? false
        }
        return try add(meals, operationID: operationID, action: .importData)
            .learning(phrases, at: clock.now, reader: reader)
    }
}
