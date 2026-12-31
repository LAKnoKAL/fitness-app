import Foundation

/// An answer from outside, brought into the same form as the phone's own replies. It is still only a proposal.
public enum AnalysisReply: Sendable, Hashable {
    /// Food to log or to plan, or a change of an entry, by the same rules as words.
    case food(ConversationReply, AnalysisNotes)
    /// Dishes to choose from. The phone ranks them, because nobody outside knows the goals.
    case dishes([MenuDish], AnalysisNotes)
    case nothing
}

/// What an answer from outside says about itself, and what looks wrong in it. The person sees it next to the entry.
public struct AnalysisNotes: Sendable, Hashable {
    public struct Concern: Sendable, Hashable {
        public enum Kind: Sendable, Hashable {
            case label(LabelWarning)
            case answer(FoodDraftIssue.Code)
            /// The picture was meant for an entry that is not in the diary, so it became a new one.
            case nothingToCorrect
        }

        /// Food it is about, when the answer has several.
        public let food: String?
        public let kind: Kind
    }

    /// The assistant's question, in its own words. Missing amounts are asked for by the app itself.
    public var question: String?
    /// The assistant's remarks, in its own words.
    public var remarks: [String] = []
    public var concerns: [Concern] = []

    init(_ proposals: DraftProposals, _ provenance: AnalysisProvenance?) {
        if case .asked(let question) = proposals.question { self.question = question }
        remarks = proposals.remarks
        let isOne = proposals.items.count == 1
        concerns = proposals.items.flatMap { item in
            item.labelWarnings.map { Concern(food: isOne ? nil : item.food.name, kind: .label($0)) }
        }
        for issue in proposals.issues where Self.matters(issue.code) {
            let id = issue.candidateID.flatMap { candidate in
                provenance.map { StableID.make("draft-proposal", $0.requestID.uuidString.lowercased(), candidate) }
            }
            let food = isOne ? nil : proposals.items.first { $0.id == id }?.food.name
            concerns.append(Concern(food: food, kind: .answer(issue.code)))
        }
    }

    /// Codes that ask the person to look again. The others only say how the answer was cleaned, and the app asks for what is
    /// missing anyway.
    private static func matters(_ code: FoodDraftIssue.Code) -> Bool {
        switch code {
        case .amountNotInNote, .fractionNotInNote, .estimateWithoutRange, .noEvidence, .possibleDuplicate, .implausibleAmount,
             .impossibleFacts, .unusableFacts, .columnsDisagree, .cookedWeightWithLabel: true
        default: false
        }
    }
}

extension ConversationContext {
    /// Foods the answer only named get their composition here, from the person's own foods first. The answer's guess
    /// about calories is never used.
    ///
    /// - Parameters:
    ///   - meal: Empty entry for the day on screen, used when the words name no other time.
    ///   - message: What the person wrote with the pictures.
    public func reply(
        to proposals: DraftProposals, mode: AssistantMode, meal: MealEntry, message: ConversationMessage? = nil,
        provenance: AnalysisProvenance? = nil
    ) -> AnalysisReply {
        var notes = AnalysisNotes(proposals, provenance)
        let counted = proposals.items.filter { $0.component != nil }
        if mode == .menu || counted.isEmpty {
            let dishes = proposals.items.compactMap(MenuDish.init)
            return dishes.isEmpty ? .nothing : .dishes(dishes, notes)
        }
        var blank = meal
        if let provenance, provenance.provider.cloudService != nil {
            blank.origin = EntryOrigin(
                .cloudAnalysis, requestID: provenance.requestID, provider: provenance.provider.rawValue, model: provenance.model,
                extractionVersion: provenance.extractionVersion
            )
        }
        let foods = counted.compactMap(resolve)
        let served = ServedFood(context: self, blank: blank, note: message.map { ConversationNote($0, in: self) })
        if mode == .correction {
            if let change = served.correction(foods) { return .food(.change(change), notes) }
            notes.concerns.append(.init(food: nil, kind: .nothingToCorrect))
        }
        return .food(served.entries(foods), notes)
    }

    private func resolve(_ proposal: DraftProposal) -> ServedFood.Item? {
        guard var component = proposal.component else { return nil }
        let matches = component.food.nutrients.isEmpty ? FoodFinder(context: self).matches(proposal.food.name) : []
        if let best = matches.first {
            component.setFood(best.food)
            component.link = best.link
        }
        // The person pays to learn how much is on the plate. What a pack holds is a fact about the pack, and is known as such.
        if component.portion.problem == .missing(.amount), let offer = proposal.offer, offer.meaning != .packageNet {
            component = component.offering(offer.quantity, evidence: offer.evidence)
        }
        // A cooked dish nobody saved gets its usual ingredients. What is in a pack stands on the pack.
        if matches.isEmpty, component.food.nutrients.isEmpty, component.food.packaging == .none {
            let seen = component.portion.offer.flatMap { Portion($0, for: component.food).resolved } ?? component.portion.resolved
            let amount = seen.map { Measure($0.amount, component.food.basis.unit) }
            if let dish = DishEstimator(language: language).food(named: proposal.food.name, amount: amount, id: component.id) {
                component.setFood(dish.food)
                component.assumptions += dish.assumptions
            }
        }
        return ServedFood.Item(component: component, item: ProposedItem(
            id: component.id, phrase: proposal.food.name, origin: matches.first?.origin, alternatives: Array(matches.dropFirst()),
            assumptions: matches.first?.origin == .reference ? [.genericFood] : [], evidence: proposal.evidence
        ), isPlanned: proposal.intent == .planned)
    }
}

/// Food from an analysis on its way into the diary: what was eaten, what is meant for later, and what was planned already.
private struct ServedFood {
    struct Item {
        var component: MealComponent
        let item: ProposedItem
        let isPlanned: Bool
        /// As the answer has it. The food found for it may be called something else.
        var name: String { item.phrase }
    }

    let context: ConversationContext
    let blank: MealEntry
    let note: ConversationNote?

    private var engine: ConversationEngine { ConversationEngine(context) }

    // MARK: Eaten and planned

    func entries(_ foods: [Item]) -> ConversationReply {
        let eaten = foods.filter { !$0.isPlanned }, planned = foods.filter(\.isPlanned).filter { !isPlanned($0.name) }
        var entries: [EntryProposal] = []
        if !eaten.isEmpty { entries.append(entry(eaten)) }
        if !planned.isEmpty { entries.append(plan(planned)) }
        return entries.isEmpty ? .nothing(.unchanged(foods.map(\.component.food.name).joined(separator: ", "))) : .entries(entries)
    }

    private func entry(_ foods: [Item]) -> EntryProposal {
        let named = moment { !$0.isPlan }
        if let match = engine.openPlans(with: foods.map { ($0.name, false) }, on: named.map(context.day(of:)), at: named?.slot).first {
            let components = match.plan.value.components.compactMap { planned in
                // The weight of the whole plate says nothing about one food on it.
                match.matched[planned.id].map { match.whole.contains($0) ? planned : Self.fulfilled(planned, foods[$0].component) }
            }
            let extra = match.extra.map { foods[$0] }
            return engine.entry(
                engine.fulfilled(
                    match.plan, components, added: extra.map(\.component),
                    leftOut: match.plan.value.components.filter { match.matched[$0.id] == nil }, named
                ),
                isPlan: false, items: extra.map(\.item), isSeen: true
            )
        }
        var meal = blank
        if let named { (meal.instant, meal.slot, meal.timePrecision) = (named.instant, named.slot, named.precision) }
        meal.components = foods.map(\.component)
        // Nothing has been eaten tomorrow, even with tomorrow on screen.
        let isAhead = context.day(of: meal) > context.today
        return EntryProposal(
            meal: meal, isPlan: isAhead, items: foods.map(\.item), possibleRepeats: isAhead ? [] : engine.repeats(in: meal, isSeen: true)
        )
    }

    private func plan(_ foods: [Item]) -> EntryProposal {
        let when = moment(where: \.isPlan) ?? engine.nextMeal(after: nil)
        var meal = blank
        meal.id = StableID.make("analysis-plan", blank.id.uuidString)
        (meal.instant, meal.slot, meal.timePrecision) = (when.instant, when.slot, when.precision)
        meal.components = foods.map(\.component)
        return EntryProposal(meal: meal, isPlan: true, items: foods.map(\.item))
    }

    private func moment(where fits: (ConversationEngine.Moment) -> Bool) -> ConversationEngine.Moment? {
        note.flatMap { note in note.moments.filter { !$0.isEmpty }.map { engine.moment(of: $0, in: note) }.first(where: fits) }
    }

    /// "Рибу залишив на вечерю" after the fish went into the plan already.
    private func isPlanned(_ name: String) -> Bool {
        let relation = FoodRelation(name)
        return context.meals.contains { meal in
            meal.value.state == .planned && context.day(of: meal.value) >= context.today
                && meal.value.components.contains { relation.fit($0) >= FoodFinder.threshold }
        }
    }

    /// The planned food keeps what is known about it. An estimate from a picture replaces the amount only when it contradicts it.
    private static func fulfilled(_ planned: MealComponent, _ seen: MealComponent) -> MealComponent {
        var eaten = planned
        if planned.food.nutrients.isEmpty { eaten.setFood(seen.food) }
        let offer = seen.portion.offer
        guard let amount = offer.map({ Portion($0, for: seen.food).resolved }) ?? seen.portion.resolved else { return eaten }
        if let known = planned.portion.resolved?.amount, seen.portion.evidence.source == .visualEstimate {
            guard planned.food.basis.unit == seen.food.basis.unit, let low = amount.low, let high = amount.high, known < low || known > high
            else { return eaten }
        }
        // The plate shows another amount than the plan, and nobody said how much of it was eaten.
        if let offer { return eaten.offering(offer, evidence: seen.portion.evidence) }
        eaten.setPortion(seen.portion.entered, evidence: seen.portion.evidence)
        return eaten
    }

    // MARK: Corrections

    /// "Молоко було 0,2%" with a picture of the right carton changes the milk that is in the diary. `nil` when nothing there
    /// looks like it.
    func correction(_ foods: [Item]) -> ChangeProposal? {
        let day = note?.entryDay ?? context.selectedDay
        func distance(_ meal: Versioned<MealEntry>) -> Int {
            meal.id == context.focusedMealID ? -1 : abs(context.day(of: meal.value).days(until: day))
        }
        let slot = note?.slots.first
        let near = context.meals.filter { meal in
            [.consumed, .planned].contains(meal.value.state) && distance(meal) <= 2 && (slot.map { meal.value.slot == $0 } ?? true)
        }.enumerated().sorted { (distance($0.element), $0.offset) < (distance($1.element), $1.offset) }.map(\.element)

        var target: Versioned<MealEntry>?, edited: MealEntry?, unused: [String] = []
        for food in foods {
            let meals = target.map { [$0] } ?? near
            guard let (meal, known) = Self.closest(to: food, in: meals) else {
                unused.append(food.name)
                continue
            }
            var entry = edited ?? meal.value
            guard let index = entry.components.firstIndex(where: { $0.id == known.id }) else { continue }
            entry.components[index] = Self.corrected(known, by: food.component)
            (target, edited) = (meal, entry)
        }
        guard let target, let edited, edited != target.value else { return nil }
        let changed = zip(edited.components, target.value.components).filter { $0 != $1 }.map(\.0)
        return ChangeProposal(
            command: changed.count == 1 ? .replaceComponent(meal: RecordVersion(target), changed[0]) : .edit(meal: RecordVersion(target), edited),
            unused: unused
        )
    }

    private static func closest(
        to food: Item, in meals: [Versioned<MealEntry>]
    ) -> (meal: Versioned<MealEntry>, component: MealComponent)? {
        let relation = FoodRelation(food.name), barcode = food.component.food.barcode
        let tests: [(MealComponent) -> Bool] = [
            { barcode != nil && $0.food.barcode == barcode },
            { relation.fit($0) >= FoodFinder.threshold || FoodRelation($0.food.name).fit(food.component) >= FoodFinder.threshold },
            { FoodRelation.isSameKind(food.name, FoodRelation.head(of: $0.food.name)) },
        ]
        for fits in tests {
            for meal in meals {
                if let component = meal.value.components.first(where: { $0.link?.batchID == nil && fits($0) }) { return (meal, component) }
            }
        }
        return nil
    }

    /// The product in the picture with the amount that was stated. Without one the entry keeps its own.
    private static func corrected(_ known: MealComponent, by food: MealComponent) -> MealComponent {
        var copy = known
        // An estimate from a photo is no better than what the entry says.
        if !food.food.nutrients.isEmpty, food.food.source.kind != .estimate || known.food.nutrients.isEmpty {
            copy.setFood(food.food)
            copy.link = food.link
        }
        let isStated = food.portion.problem == nil && food.portion.evidence.source != .visualEstimate
        if isStated || (known.portion.problem == .missing(.amount) && food.portion.problem == nil) {
            copy.setPortion(food.portion.entered, evidence: food.portion.evidence)
        }
        return copy
    }
}

extension MenuDish {
    /// A dish on offer, or a sold-out one. `nil` for food that was eaten or planned.
    init?(_ proposal: DraftProposal) {
        guard proposal.intent == .option || proposal.intent == .soldOut else { return nil }
        let size = proposal.offer.map(\.quantity).flatMap { quantity -> MenuPortion? in
            guard quantity.unit == .gram || quantity.unit == .milliliter else { return nil }
            return MenuPortion([quantity.value], quantity.unit)
        }
        let facts = proposal.food.originalFacts
        let printed = Self.description(in: proposal.evidence, of: proposal.food.name)
        // "Новинка, хіт продажу" is no list of ingredients without dairy.
        let read = DairyReader.read(name: proposal.food.name, details: printed.isList ? printed.text : nil)
        let price = proposal.price.flatMap { price in MenuCurrency(printed: price.currency).map { MenuPrice(price.amount, $0) } }
        self.init(
            name: proposal.food.name, details: printed.text, portion: size, price: price,
            nutrition: facts.isEmpty ? nil : MenuNutrition(facts: facts, basis: proposal.food.basis),
            availability: proposal.intent == .soldOut ? .soldOut : .available,
            // The more careful of the two readings counts.
            dairy: proposal.food.dairy == .unknown || read.status == .explicit ? read : MenuDairy(proposal.food.dairy),
            // Without a currency the number may be anything, so it is shown as such.
            unclearNumbers: price == nil ? proposal.price.map { [$0.amount] } ?? [] : [],
            evidence: proposal.evidence.map { MenuEvidence(imageID: $0.inputID, text: $0.text) }
        )
    }

    /// What the menu prints about a dish besides its name, weight and price. Nuts may be named there and nowhere else, so
    /// nothing that could be an ingredient is left out.
    private static func description(in evidence: [DraftProposal.Evidence], of name: String) -> (text: String?, isList: Bool) {
        let known = Set(TextNormalizer.words(name))
        var lines: [String] = [], isList = false
        for quote in evidence.map(\.text) {
            let amount = /\d+(?:[.,]\d+)?\s*(?:кг|гр|г|мл|л|kg|g|ml|l|грн|uah|zł|pln)?(?!\p{L})/.ignoresCase()
            let words = TextNormalizer.words(quote.replacing(amount, with: "")).filter { !known.contains($0) }
            guard !words.isEmpty else { continue }
            lines.append(quote)
            isList = isList || DishLexicon.terms.matches(in: words).contains { term in
                switch term.value {
                case .food, .recipe: true
                default: false
                }
            }
        }
        return (lines.isEmpty ? nil : lines.joined(separator: ". "), isList)
    }
}

extension MenuCurrency {
    init?(printed text: String?) {
        switch text?.trimmingCharacters(in: .whitespaces).uppercased() {
        case "UAH", "₴", "ГРН", "ГРН.": self = .uah
        case "PLN", "ZŁ", "ZL": self = .pln
        case "EUR", "€": self = .eur
        case "USD", "$": self = .usd
        case "GBP", "£": self = .gbp
        default: return nil
        }
    }
}
