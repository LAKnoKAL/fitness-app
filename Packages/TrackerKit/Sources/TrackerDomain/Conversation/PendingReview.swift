import Foundation

/// An entry on screen that nobody has confirmed yet. Messages that follow are about it first: after a label photo
/// "200 г" is the amount, "без соусу" takes the sauce out, "це було вчора" moves it.
public struct PendingReview: Sendable, Hashable {
    public var meal: MealEntry
    public var isPlan: Bool
    /// The assistant asked something about it in its own words, so a bare "так" answers that and confirms nothing.
    public var isAsked: Bool

    public init(meal: MealEntry, isPlan: Bool, isAsked: Bool = false) {
        self.meal = meal
        self.isPlan = isPlan
        self.isAsked = isAsked
    }

    /// The app is waiting for an amount.
    var asksForAmount: Bool { meal.components.contains { $0.portion.problem != nil } }

    public enum Revision: Sendable, Hashable {
        case changed(PendingReview)
        /// Nothing is left to confirm.
        case dropped
        /// Only a saved entry can be divided between two times.
        case needsSaving
    }

    /// Applies a proposed change here, without touching the diary. `nil` when the change is about something else.
    public func revised(by command: DiaryCommand) -> Revision? {
        guard command.mealID == meal.id else { return nil }
        var copy = self
        switch command {
        case .setQuantity(_, let componentID, let quantity):
            guard let index = meal.components.firstIndex(where: { $0.id == componentID }) else { return nil }
            copy.meal.components[index].setPortion(quantity)
        case .replaceComponent(_, let component):
            guard let index = meal.components.firstIndex(where: { $0.id == component.id }) else { return nil }
            copy.meal.components[index] = component
        case .removeComponent(_, let componentID):
            copy.meal.components.removeAll { $0.id == componentID }
        case .addComponents(_, let components):
            copy.meal.components += components
        case .edit(_, let edited):
            copy.meal.components = edited.components
            copy.isPlan = edited.state == .planned
            copy.move(to: edited.instant, edited.slot, edited.timePrecision)
        case .move(_, let instant, let slot, let precision):
            copy.move(to: instant, slot, precision)
        case .takeAway(let componentIDs, _, let instant, let slot, let precision):
            guard componentIDs == Set(meal.components.map(\.id)) else { return .needsSaving }
            copy.move(to: instant, slot, precision)
            copy.isPlan = true
        case .confirmPlan(_, let components, let instant, let slot):
            copy.meal.components = components
            copy.isPlan = false
            if let instant { copy.meal.instant = instant }
            if let slot { copy.meal.slot = slot }
        case .setState(_, let state):
            return state == .voided || state == .skipped ? .dropped : nil
        case .divide, .split: return .needsSaving
        case .editBatch, .discard, .addSkipped: return nil
        }
        return copy.meal.components.isEmpty ? .dropped : .changed(copy)
    }

    private mutating func move(to instant: Date, _ slot: MealSlot, _ precision: TimePrecision) {
        meal.instant = instant
        meal.slot = slot
        meal.timePrecision = precision
    }
}

/// What words do to the reviews on screen.
public enum ReviewReply: Sendable, Hashable {
    /// "Так, записуй". As good as pressing the button, because the entry is in front of the person.
    case confirm
    /// "Ні, не треба"
    case dismiss
    /// Nothing is left of the review with this entry. Others on screen still wait.
    case dropped(UUID)
    /// The review the words were about, as it is now, and the words that had no place in it.
    case changed(PendingReview, unused: [String])
    /// Nothing changes: "точно?", or "так" while an amount is still missing. The review is shown again.
    case unchanged
    /// Only a saved entry can be divided between two times.
    case needsSaving
    /// A message of its own, such as another meal or a question about the day.
    case other(ConversationReply)
}

extension ConversationContext {
    /// The same context with a review on screen. It is looked at first, as if it were saved already.
    public func reviewing(_ review: PendingReview) -> ConversationContext { reviewing([review]) }

    func reviewing(_ reviews: [PendingReview]) -> ConversationContext {
        let shown = reviews.map { review -> Versioned<MealEntry> in
            var meal = review.meal
            try? meal.transition(to: review.isPlan ? .planned : .consumed, at: now)
            return Versioned(value: meal, revision: 0, isDeleted: false, updatedAt: now)
        }
        let ids = shown.map(\.id)
        return ConversationContext(
            now: now, calendar: calendar, language: language, selectedDay: selectedDay,
            meals: shown + meals.filter { !ids.contains($0.id) }, batches: batches, foods: foods, recipes: recipes, habits: habits,
            background: background, focusedMealID: ids.first ?? focusedMealID, reviewed: ids, zoneID: zoneID
        )
    }

    /// Words that follow a review are about it first. With several on screen the first one is the likeliest.
    public func reply(to message: ConversationMessage, about reviews: [PendingReview]) -> ReviewReply {
        guard let first = reviews.first else { return .other(ConversationEngine(self).reply(to: message)) }
        let context = reviewing(reviews), note = ConversationNote(message, in: context)
        switch ReviewAnswer(message.text) {
        case .confirm where !(note.saysEverything && first.asksForAmount):
            let isExplicit = note.has(IntentWords.saving)
            return first.asksForAmount || (first.isAsked && !isExplicit) ? .unchanged : .confirm
        // "Ні" may answer the assistant's question. "Не треба" cannot.
        case .dismiss: return first.isAsked && note.words.allSatisfy(IntentWords.no.contains) ? .unchanged : .dismiss
        case .confirm, nil: break
        }
        let reply = ConversationEngine(context).reply(to: message)
        guard case .change(let proposal) = reply, let (review, revision) = reviews.lazy.compactMap({ review in
            review.revised(by: proposal.command).map { (review, $0) }
        }).first else {
            return note.isSmallTalk ? .unchanged : .other(reply)
        }
        return switch revision {
        case .changed(let changed): .changed(changed, unused: proposal.unused)
        case .dropped: .dropped(review.meal.id)
        case .needsSaving: .needsSaving
        }
    }
}

/// What words do to a proposed change that is on screen and not saved yet.
public enum ChangeReply: Sendable, Hashable {
    case confirm
    case dismiss
    /// The change together with what was said since.
    case changed(ChangeProposal)
    /// The change is shown again.
    case unchanged
    /// Another way to divide or to end the same entry. It takes the place of the change on screen.
    case replaced(ConversationReply)
    /// Stands on its own, and the change on screen still waits.
    case other(ConversationReply)
}

extension ConversationContext {
    /// "З'їв сібаса і рис", and before it is saved "рису було 100 г": the words are about the entry as the change leaves it. The
    /// context has the entry in focus.
    public func reply(to message: ConversationMessage, about change: ChangeProposal) -> ChangeReply {
        if let answered = change.answeringRepeat(with: message.text) { return .changed(answered) }
        switch ReviewAnswer(message.text) {
        // Whether the bread is the same as before has to be said first.
        case .confirm: return change.possibleRepeats.isEmpty ? .confirm : .unchanged
        case .dismiss: return .dismiss
        case nil: break
        }
        guard let saved = meals.first(where: { $0.id == change.command.mealID }), case .changed(let open)? = PendingReview(
            meal: saved.value, isPlan: saved.value.state == .planned
        ).revised(by: change.command) else {
            let reply = ConversationEngine(self).reply(to: message)
            if case .change(let new) = reply, new.command.replaces(change.command) { return .replaced(reply) }
            return .other(reply)
        }
        return switch reply(to: message, about: [open]) {
        case .confirm: .confirm
        case .dismiss: .dismiss
        case .unchanged: .unchanged
        case .changed(let review, let unused): .changed(change.updated(to: review, of: saved, unused: unused, at: now))
        case .other(.question(let question)) where question.topic == .component:
            // "Ні, 150 г" is about the food that was just changed.
            Self.option(of: question, among: open.meal.components.filter { !saved.value.components.contains($0) })
                .map { reply(to: $0.message, about: change) } ?? .other(.question(question))
        case .other(let reply): .other(reply)
        // Nothing would be left, or it is divided now: that starts from the entry in the diary.
        case .dropped, .needsSaving: .replaced(ConversationEngine(self).reply(to: message))
        }
    }

    private static func option(of question: ConversationQuestion, among changed: [MealComponent]) -> ConversationQuestion.Option? {
        let options = question.options.filter { option in
            guard case .component(let component) = option.label else { return false }
            return changed.contains { $0.id == component.id }
        }
        return options.count == 1 ? options[0] : nil
    }
}

extension DiaryCommand {
    /// "Ні, третину" after "половину забрав на вечерю" divides the same entry in another way. A changed amount does not, so both wait.
    fileprivate func replaces(_ older: DiaryCommand) -> Bool {
        guard let mealID, mealID == older.mealID else { return false }
        return switch (self, older) {
        case (.divide, _), (.split, _), (.takeAway, _), (.setState, _), (.discard, _): true
        default: false
        }
    }
}

/// What a few words say about a review on screen.
public enum ReviewAnswer: Sendable, Hashable {
    /// "Так, записуй". As good as pressing the button, because the entry is in front of the person.
    case confirm
    /// "Ні, не треба"
    case dismiss

    /// `nil` unless every word belongs to such an answer. "Так, але 150 г" is a correction, and "точно?" only asks.
    public init?(_ text: String) {
        let words = TextNormalizer.words(text)
        guard !words.isEmpty, words.count <= 5, !text.contains("?") else { return nil }
        let rest = words.filter { !IntentWords.politeness.contains($0) }
        let isNegated = rest.contains(where: IntentWords.negation.contains)
        // "Треба" alone refuses nothing, and "записуй" does only after "не".
        func isRefusal(_ word: String) -> Bool {
            IntentWords.dismiss.contains(word)
                || (isNegated && (IntentWords.needed.contains(word) || IntentWords.saving.contains(word)))
        }
        if rest.contains(where: isRefusal), rest.allSatisfy({ isRefusal($0) || IntentWords.negation.contains($0) }) {
            self = .dismiss
        } else if !rest.isEmpty, rest.allSatisfy(IntentWords.confirm.contains) {
            self = .confirm
        } else {
            return nil
        }
    }
}
