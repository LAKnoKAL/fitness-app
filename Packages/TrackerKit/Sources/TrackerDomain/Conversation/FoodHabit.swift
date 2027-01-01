import Foundation

/// What a phrase usually means to this person: "протеїн" is this powder, 40 g of it.
///
/// Learned only from entries the person confirmed, kept on the phone, and listed in Settings where each one can
/// be deleted. It fills in a review and never saves anything by itself.
public struct FoodHabit: DiaryRecord, Hashable {
    public static let kind = RecordKind.habit
    /// Once could be chance.
    static let confirmationsNeeded = 2

    public var id: UUID
    /// The words, in the form they are compared in.
    public let phrase: String
    /// The words as the person last wrote them.
    public private(set) var spelling: String
    public private(set) var food: FoodSnapshot
    public private(set) var foodID: UUID?
    /// Last confirmed amount. `isAmountStable` says whether it repeats.
    public private(set) var quantity: EnteredQuantity?
    /// How many times in a row this food was confirmed for these words.
    public private(set) var timesConfirmed: Int
    /// How many times in a row the amount was the same.
    public private(set) var timesSameAmount: Int
    public private(set) var lastConfirmed: Date

    public init?(spelling: String, component: MealComponent, at instant: Date) {
        guard let phrase = Self.phrase(spelling) else { return nil }
        id = Self.id(forPhrase: phrase)
        self.phrase = phrase
        self.spelling = spelling
        food = component.food
        foodID = component.link?.foodID
        // What a picture looks like is not what this person usually takes, and neither is a plate with bones on it.
        let isStated = component.portion.resolved != nil && component.portion.deductions.isEmpty
            && component.portion.evidence.source != .visualEstimate
        quantity = isStated ? component.portion.entered : nil
        timesConfirmed = 1
        timesSameAmount = quantity == nil ? 0 : 1
        lastConfirmed = instant
    }

    public var index: RecordIndex { RecordIndex(instant: lastConfirmed) }

    public var isRecurring: Bool { timesConfirmed >= Self.confirmationsNeeded }

    /// The amount to fill in when a message names none.
    public var usualQuantity: EnteredQuantity? {
        isRecurring && timesSameAmount >= Self.confirmationsNeeded ? quantity : nil
    }

    /// The habit after one more confirmed entry. A different food starts over instead of being averaged in.
    public func confirming(_ component: MealComponent, spelling: String, at instant: Date) -> FoodHabit {
        guard var next = FoodHabit(spelling: spelling, component: component, at: instant), next.phrase == phrase else { return self }
        guard Self.isSame(component.food, food) else { return next }
        next.timesConfirmed = timesConfirmed + 1
        if next.quantity == nil {
            // Nothing was said about the amount, so the usual one is still the usual one.
            (next.quantity, next.timesSameAmount) = (quantity, timesSameAmount)
        } else if let amount = next.quantity, let previous = quantity, Self.isSame(amount, previous) {
            next.timesSameAmount = timesSameAmount + 1
        }
        return next
    }

    /// `nil` for words that say nothing about a food.
    static func phrase(_ text: String) -> String? {
        let words = NameMatcher.keywords(text).map(NameMatcher.stem)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    static func id(forPhrase phrase: String) -> UUID { StableID.make("food-habit", phrase) }

    private static func isSame(_ food: FoodSnapshot, _ other: FoodSnapshot) -> Bool {
        if let barcode = food.barcode, barcode == other.barcode { return true }
        return food.name == other.name && food.brand == other.brand
    }

    private static func isSame(_ amount: EnteredQuantity, _ other: EnteredQuantity) -> Bool {
        amount.value * amount.fraction == other.value * other.fraction && amount.unit == other.unit && amount.fill == other.fill
    }
}

/// One phrase from a message and the food the person confirmed for it.
public struct ConfirmedPhrase: Sendable, Hashable {
    public let text: String
    public let component: MealComponent

    public init(text: String, component: MealComponent) {
        self.text = text
        self.component = component
    }
}

extension FoodHabit {
    /// Adds what was learned to the transaction that saves the entry, so undoing the entry also unlearns it. When later
    /// entries have taught the same words since, their lesson stays. A dish that was only estimated is no food this
    /// person knows. It is estimated again, with all that it takes for granted.
    public static func learn(
        from phrases: [ConfirmedPhrase], at instant: Date, reader: RecordReading, into transaction: inout DiaryTransaction
    ) throws {
        var seen: Set<UUID> = []
        for item in phrases where item.component.link?.batchID == nil && !item.component.food.nutrients.isEmpty
            && item.component.food.source.kind != .estimate {
            guard let fresh = FoodHabit(spelling: item.text, component: item.component, at: instant),
                  seen.insert(fresh.id).inserted else { continue }
            if let known = try reader.find(FoodHabit.self, fresh.id) {
                try transaction.update(
                    known.value.confirming(item.component, spelling: item.text, at: instant), expecting: known.revision
                )
            } else {
                try transaction.create(fresh)
            }
        }
    }
}

extension ChangePreview {
    /// The same change plus what the person's words meant, saved and undone together.
    public func learning(_ phrases: [ConfirmedPhrase], at instant: Date, reader: RecordReading) throws -> ChangePreview {
        guard !phrases.isEmpty else { return self }
        var copy = self
        try FoodHabit.learn(from: phrases, at: instant, reader: reader, into: &copy.transaction)
        return copy
    }
}
