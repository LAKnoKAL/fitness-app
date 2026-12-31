import Foundation

/// One thing found in the pictures or the note, ready to be reviewed and edited.
public struct DraftProposal: Sendable, Hashable, Codable, Identifiable {
    public enum Intent: String, Sendable, Hashable, Codable, CaseIterable {
        /// Eaten. The amount may still be missing.
        case eaten
        case planned
        /// On offer, and nobody ordered it.
        case option
        case soldOut
        /// The person said they left it.
        case notEaten
    }

    /// The amount the answer gave: printed on a pack or a menu, or seen on a plate. By itself it says nothing about
    /// how much was eaten.
    public struct Offer: Sendable, Hashable, Codable {
        public var quantity: EnteredQuantity
        public var meaning: FoodDraft.PortionMeaning
        public var evidence: QuantityEvidence

        public init(quantity: EnteredQuantity, meaning: FoodDraft.PortionMeaning, evidence: QuantityEvidence) {
            self.quantity = quantity
            self.meaning = meaning
            self.evidence = evidence
        }
    }

    public struct Price: Sendable, Hashable, Codable {
        public var amount: Rational
        /// As printed. `nil` when the currency was not visible.
        public var currency: String?

        public init(amount: Rational, currency: String?) {
            self.amount = amount
            self.currency = currency
        }
    }

    public struct Evidence: Sendable, Hashable, Codable {
        public var inputID: String
        public var text: String

        public init(inputID: String, text: String) {
            self.inputID = inputID
            self.text = text
        }
    }

    public var id: UUID
    public var intent: Intent
    public var food: FoodSnapshot
    /// Only for food that was eaten or is planned. An option or a sold-out dish never has one.
    public var component: MealComponent?
    /// Lets the person answer "all of it" or "half" instead of typing. See `chosen`.
    public var offer: Offer?
    public var price: Price?
    public var evidence: [Evidence]
    public var assumptions: [String]
    public var labelWarnings: [LabelWarning]

    public init(
        id: UUID = UUID(), intent: Intent, food: FoodSnapshot, component: MealComponent? = nil, offer: Offer? = nil,
        price: Price? = nil, evidence: [Evidence] = [], assumptions: [String] = [], labelWarnings: [LabelWarning] = []
    ) {
        self.id = id
        self.intent = intent
        self.food = food
        self.component = component
        self.offer = offer
        self.price = price
        self.evidence = evidence
        self.assumptions = assumptions
        self.labelWarnings = labelWarnings
    }

    /// Food the person added by hand.
    public init(_ component: MealComponent, intent: Intent = .eaten) {
        self.init(id: component.id, intent: intent, food: component.food, component: component,
                  assumptions: component.assumptions)
    }

    /// The one fact to ask about before this can be counted.
    public var missing: MissingFact? {
        guard case .missing(let fact) = component?.portion.problem else { return nil }
        return fact
    }

    /// The person's answer to "how much of it?": all by default, or a part of the offered amount. This is also how
    /// a dish on a menu becomes food. `nil` when it is sold out.
    ///
    /// When nobody stated how much was offered, the portion stays unknown and `missing` says what to ask.
    public func chosen(_ share: Rational = 1, as intent: Intent = .eaten) -> DraftProposal? {
        guard self.intent != .soldOut, intent == .eaten || intent == .planned, share.isPositive else { return nil }
        var portion = Portion.unknown(for: food)
        if let offer {
            var quantity = offer.quantity
            quantity.fraction = share
            portion = Portion(quantity, evidence: offer.evidence, for: food)
        }
        var copy = self
        copy.intent = intent
        copy.component = MealComponent(id: id, food: food, portion: portion, assumptions: assumptions)
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case id, intent, food, component, offer, price, evidence, assumptions, labelWarnings
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            intent: try container.decode(Intent.self, forKey: .intent),
            food: try container.decode(FoodSnapshot.self, forKey: .food),
            component: try container.decodeIfPresent(MealComponent.self, forKey: .component),
            offer: try container.decodeIfPresent(Offer.self, forKey: .offer),
            price: try container.decodeIfPresent(Price.self, forKey: .price),
            evidence: try container.decodeIfPresent([Evidence].self, forKey: .evidence) ?? [],
            assumptions: try container.decodeIfPresent([String].self, forKey: .assumptions) ?? [],
            labelWarnings: try container.decodeIfPresent([LabelWarning].self, forKey: .labelWarnings) ?? []
        )
    }
}

/// The single thing worth asking now.
public enum DraftQuestion: Sendable, Hashable {
    /// A fact the calculation needs. The app words it.
    case missing(proposalID: UUID, MissingFact)
    /// The assistant's own question, to be shown as its words. Only when no fact is missing.
    case asked(String)
}

public struct DraftProposals: Sendable, Hashable, Codable {
    public var items: [DraftProposal]
    /// Set only when every amount was already known, otherwise it would repeat what the app asks anyway.
    public var assistantQuestion: String?
    /// Remarks in the assistant's words, for example that a picture was blurred.
    public var remarks: [String]
    public var issues: [FoodDraftIssue]

    public init(
        items: [DraftProposal] = [], assistantQuestion: String? = nil, remarks: [String] = [],
        issues: [FoodDraftIssue] = []
    ) {
        self.items = items
        self.assistantQuestion = assistantQuestion
        self.remarks = remarks
        self.issues = issues
    }

    /// Goes into the meal when the person confirms. Plans, options and sold-out dishes are not here.
    public var eaten: [MealComponent] { items.filter { $0.intent == .eaten }.compactMap(\.component) }
    public var planned: [MealComponent] { items.filter { $0.intent == .planned }.compactMap(\.component) }

    /// At most one question at a time: the missing amount with the most energy at stake, then the first one.
    public var question: DraftQuestion? {
        var best: (proposalID: UUID, fact: MissingFact, stake: Rational)?
        for item in items {
            guard let fact = item.missing else { continue }
            let stake = item.energyAtStake ?? 0
            if best.map({ stake > $0.stake }) ?? true { best = (item.id, fact, stake) }
        }
        return best.map { .missing(proposalID: $0.proposalID, $0.fact) } ?? assistantQuestion.map { .asked($0) }
    }

    private enum CodingKeys: String, CodingKey { case items, assistantQuestion, remarks, issues }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            items: try container.decodeIfPresent([DraftProposal].self, forKey: .items) ?? [],
            assistantQuestion: try container.decodeIfPresent(String.self, forKey: .assistantQuestion),
            remarks: try container.decodeIfPresent([String].self, forKey: .remarks) ?? [],
            issues: try container.decodeIfPresent([FoodDraftIssue].self, forKey: .issues) ?? []
        )
    }
}

extension DraftProposal {
    /// Energy of the whole offered amount, when both the food and the amount are known well enough.
    fileprivate var energyAtStake: Rational? {
        guard let offer else { return nil }
        return MealComponent(food: food, quantity: offer.quantity).contribution?[.energy]?.value
    }
}
