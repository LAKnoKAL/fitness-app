import Foundation

/// Something the person wrote, with the answers they gave to earlier questions about it.
public struct ConversationMessage: Sendable, Hashable, Codable, Identifiable {
    /// Everything prepared from a message has identities derived from this one, so sending or confirming it twice
    /// cannot create a second entry.
    public let id: UUID
    public var text: String
    /// `nil` lets the app work out what is meant.
    public var mode: AssistantMode?
    public var answers: Answers

    public struct Answers: Sendable, Hashable, Codable {
        public var day: LocalDate?
        public var entryID: UUID?
        public var componentID: UUID?
        public var amountScope: AmountScope?
        public var liquid: Liquid?
        /// What was left of a food that was not finished, as a share or a weight.
        public var left: EnteredQuantity?

        public init() {}
    }

    /// What "500 мл" refers to when a drink was shared.
    public enum AmountScope: String, Sendable, Hashable, Codable { case whole, portion }

    /// What a powder was mixed with.
    public enum Liquid: Sendable, Hashable, Codable {
        /// Adds nothing to count.
        case water
        /// "Молоко 0,2%", "з кефіром 300 мл": read like the rest of the message.
        case named(String)
        /// Something else, which the person picks in the review.
        case unknown
    }

    public init(id: UUID = UUID(), text: String, mode: AssistantMode? = nil) {
        self.id = id
        self.text = text
        self.mode = mode
        answers = Answers()
    }

    /// For the operation that saves the confirmed result.
    public var operationID: UUID { StableID.make("conversation-confirm", id.uuidString) }
}

/// One line of a new entry and where its food came from.
public struct ProposedItem: Sendable, Hashable, Identifiable {
    public enum Assumption: String, Sendable, Hashable, Codable, CaseIterable {
        /// The unit was left out: "200 курки" is read as grams, "пиво 0,5" as litres.
        case unit
        /// "2 котлети, 160 г": the weight is taken as that of both.
        case total
        /// No amount was named, so the usual one was filled in.
        case usualAmount
        /// The closest generic food, not the product itself.
        case genericFood
    }

    /// Identity of the component in the proposed entry.
    public let id: UUID
    /// What the person wrote. Confirming teaches the app what these words mean.
    public let phrase: String
    /// `nil` when nothing on the phone fits and the composition is still missing.
    public let origin: FoodMatch.Origin?
    public let alternatives: [FoodMatch]
    public let assumptions: Set<Assumption>
    /// What an analysis quoted from the pictures or the note, so that it can be checked there.
    public var evidence: [DraftProposal.Evidence] = []
}

public struct EntryProposal: Sendable, Hashable, Identifiable {
    /// The same food in the same amount was already logged that day.
    public struct PossibleRepeat: Sendable, Hashable {
        public let componentID: UUID
        public let earlierMealID: UUID
    }

    /// Not counted while its state is `.proposed`.
    public var meal: MealEntry
    public var isPlan: Bool
    public var items: [ProposedItem]
    public var possibleRepeats: [PossibleRepeat] = []
    /// The open plan this food was meant for. Confirming turns the plan into the entry, so the food exists once.
    public var plan: Versioned<MealEntry>?
    /// Parts of that plan that were not seen. They are not counted, and the review says so.
    public var leftOut: [MealComponent] = []
    public var id: UUID { meal.id }

    public func hash(into hasher: inout Hasher) { hasher.combine(meal) }
}

/// An exact change to something in the diary.
public struct ChangeProposal: Sendable, Hashable {
    public private(set) var command: DiaryCommand
    /// Parts of a plan the message did not mention. They are not counted, and the review says so.
    public var leftOut: [MealComponent]
    /// Food this change adds although the day already has the same amount of it. Asked about before it counts twice.
    public private(set) var possibleRepeats: [MealComponent]
    /// Words that had no place in the change, as the person wrote them.
    public var unused: [String]

    public init(
        command: DiaryCommand, leftOut: [MealComponent] = [], possibleRepeats: [MealComponent] = [], unused: [String] = []
    ) {
        self.command = command
        self.leftOut = leftOut
        self.possibleRepeats = possibleRepeats
        self.unused = unused
    }

    /// The same change with the values of a label for one of its foods.
    public func setting(_ food: FoodSnapshot, of componentID: UUID) -> ChangeProposal {
        var copy = self
        copy.command = command.setting(food, of: componentID)
        return copy
    }

    /// The same change once the person has said about a possible repeat whether it is the same food (`false`) or more of it.
    public func answeringRepeat(_ componentID: UUID, isMore: Bool) -> ChangeProposal {
        var copy = self
        copy.possibleRepeats.removeAll { $0.id == componentID }
        if !isMore { copy.command = command.without(componentID) }
        return copy
    }

    /// The same change after more words, with the entry as they leave it.
    func updated(to review: PendingReview, of saved: Versioned<MealEntry>, unused: [String], at now: Date) -> ChangeProposal {
        var copy = self, meal = review.meal
        if saved.value.state == .planned, !review.isPlan {
            copy.command = .confirmPlan(
                meal: RecordVersion(saved), components: meal.components, at: meal.instant == saved.value.instant ? nil : meal.instant,
                slot: meal.slot == saved.value.slot ? nil : meal.slot
            )
        } else {
            try? meal.transition(to: review.isPlan ? .planned : .consumed, at: now)
            copy.command = .edit(meal: RecordVersion(saved), meal)
        }
        copy.possibleRepeats.removeAll { food in !meal.components.contains { $0.id == food.id } }
        copy.unused = unused
        return copy
    }

    /// The same from words: "так, ті самі" or "ні, ще дві". `nil` when nothing is asked or the words say something else.
    public func answeringRepeat(with text: String) -> ChangeProposal? {
        guard let asked = possibleRepeats.first, !text.contains("?") else { return nil }
        let words = TextNormalizer.words(text).filter { !IntentWords.politeness.contains($0) }
        let isSame = words.contains { IntentWords.yes.contains($0) || IntentWords.same.contains($0) || IntentWords.sameOnes.contains($0) }
        let isMore = words.contains { IntentWords.no.contains($0) || IntentWords.more.contains($0) || IntentWords.other.contains($0) }
        let known = [
            IntentWords.yes, IntentWords.no, IntentWords.same, IntentWords.sameOnes, IntentWords.more, IntentWords.other, IntentWords.that,
            IntentWords.this,
        ]
        guard isSame != isMore, words.allSatisfy({ word in known.contains { $0.contains(word) } }) else { return nil }
        return answeringRepeat(asked.id, isMore: isMore)
    }
}

/// One short question. Each option is the same message with the answer added.
public struct ConversationQuestion: Sendable, Hashable {
    public enum Topic: Sendable, Hashable {
        case day
        /// Several entries fit the words.
        case entry
        /// Several foods of one entry fit.
        case component
        case amountScope(EnteredQuantity)
        /// A powder was drunk, and nobody said with what.
        case liquid(String)
        /// "Не доїв рис": how much of it was left.
        case leftover(String)
    }

    public enum Label: Sendable, Hashable {
        case day(LocalDate)
        case entry(MealEntry)
        case component(MealComponent)
        case whole
        /// Share of the whole that one portion was.
        case portion(Rational)
        /// Share that was left.
        case share(Rational)
        case water
        /// Milk from the library, or the usual one.
        case liquid(FoodSnapshot)
        case otherLiquid
    }

    public struct Option: Sendable, Hashable, Identifiable {
        public let label: Label
        public let message: ConversationMessage
        public var id: Label { label }
    }

    public let topic: Topic
    public let options: [Option]

    /// The message with an answer that was typed instead of tapped, or `nil` when the words are about something else.
    public func answered(by text: String, now: Date, calendar: ReportingCalendar) -> ConversationMessage? {
        guard var message = options.first?.message else { return nil }
        switch topic {
        case .liquid:
            guard let liquid = PowderDrink.liquid(in: text) else { return nil }
            message.answers.liquid = liquid
        case .leftover:
            let reading = QuantityParser.parse(text), isAll = TextNormalizer.words(text).contains(where: IntentWords.everything.contains)
            let bare = reading.bareNumbers.first.map { EnteredQuantity($0.value, .gram) }
            guard let left = reading.mentions.first?.quantity ?? bare ?? (isAll ? EnteredQuantity(1, .serving) : nil) else { return nil }
            message.answers.left = left
        case .day, .entry, .component, .amountScope:
            guard QuantityParser.parse(text).mentions.allSatisfy(\.quantity.isShare) else { return nil }
            let named = options.filter { $0.label.isNamed(by: text, now: now, calendar: calendar) }
            return named.count == 1 ? named[0].message : nil
        }
        return message
    }
}

extension ConversationQuestion.Label {
    /// "Вчора", "обід", "рис", "весь напій".
    fileprivate func isNamed(by text: String, now: Date, calendar: ReportingCalendar) -> Bool {
        let moment = MomentParser.parse(text, now: now, calendar: calendar), words = TextNormalizer.words(text)
        func means(_ component: MealComponent) -> Bool {
            FoodRelation.Closeness.allCases.contains { FoodRelation(text, $0).fit(component) >= FoodFinder.threshold }
        }
        switch self {
        case .day(let day): return moment.day == day
        case .entry(let meal):
            if moment.slot != nil || moment.day != nil {
                return (moment.slot.map { $0 == meal.slot } ?? true) && (moment.day.map { $0 == calendar.localDate(of: meal.instant) } ?? true)
            }
            return meal.components.contains(where: means)
        case .component(let component): return means(component)
        case .whole: return words.contains(where: IntentWords.everything.contains) || words.contains(where: IntentWords.total.contains)
        case .portion: return words.contains(where: IntentWords.perPortion.contains) || words.contains(where: IntentWords.mine.contains)
        case .share, .water, .liquid, .otherLiquid: return false
        }
    }
}

public enum ConversationReply: Sendable, Hashable {
    /// New food to review, one entry per meal named.
    case entries([EntryProposal])
    case change(ChangeProposal)
    case question(ConversationQuestion)
    /// "What should I order?" needs the menu, or falls back to the person's own meals.
    case needsMenu
    /// Label mode without a picture.
    case needsPicture
    /// Pills and vitamins are recorded in their own place and never from a sentence.
    case medicine
    case weight(kilograms: Rational, at: Date)
    /// "Скільки калорій залишилось?"
    case daySummary(LocalDate)
    case nothing(Reason)

    public enum Reason: Sendable, Hashable {
        /// No food, amount or change was recognised.
        case notUnderstood
        /// The words name something that is not in the diary.
        case notFound(String)
        /// More of a shared dish than is left.
        case batchFinished(String)
        /// It is written down exactly like that already.
        case unchanged(String)
    }
}
