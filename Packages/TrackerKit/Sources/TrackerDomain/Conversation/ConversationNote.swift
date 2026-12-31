import Foundation

/// A message together with everything the parsers found in it.
struct ConversationNote {
    /// What stands between two commas or conjunctions.
    struct Clause {
        let range: Range<String.Index>
        let words: [String]

        func has(_ set: Set<String>) -> Bool { !set.isDisjoint(with: words) }
        var hasNegation: Bool { has(IntentWords.negation) }
        /// "З'їв 200 г", but not "було 200 г".
        var saysEaten: Bool { words.contains(where: EatingVerbs.isEaten) }
        /// Eating, drinking or being, in any tense.
        var hasVerb: Bool { words.contains { EatingVerbs.tense($0) != nil || ConversationNote.eating.contains($0) } }
    }

    let message: ConversationMessage
    let words: [String]
    let reading: QuantityReading
    let moments: [MomentReading]
    let clauses: [Clause]
    /// Foods the message is about, without those it says nobody ate.
    let foods: [NamedFood]
    /// "Банан не їв", "курку відмовили"
    let denied: [NamedFood]
    /// Where foods are named, also when the same one is named again.
    private let namings: [Range<String.Index>]
    /// Day of the entry that a correction is about.
    let entryDay: LocalDate?
    /// "Половину обіду" and "обід не доїв" name the meal itself. "На обід" says when, and "пообідав" is a verb.
    let namedMeal: MealSlot?

    init(_ message: ConversationMessage, in context: ConversationContext) {
        self.message = message
        let text = TokenizedText(message.text)
        words = TextNormalizer.words(message.text)
        reading = QuantityParser.parse(message.text)
        moments = MomentParser.moments(in: message.text, now: context.now, calendar: context.calendar)
            .map { Self.settled($0, by: message.answers, in: context) }
        clauses = ClauseSplitter.clauses(of: text.tokens, keeping: MomentLexer.pieces(in: text).map(\.tokens)).map { tokens in
            Clause(range: text.sourceRange(tokens), words: tokens.filter { text.tokens[$0].kind != .symbol }.map { text.tokens[$0].text })
        }
        let named = FoodListReader.read(message.text)
        let denials = Self.denials(in: clauses, message.text)
        denied = named.filter { food in !food.name.isEmpty && denials.contains { $0.overlaps(food.range) } }
        namings = named.filter { !$0.name.isEmpty }.map(\.range)
        // "Все" and "all of it" are an amount, and no food of that name.
        let isNameless = Self.saysEverything(words)
        foods = Self.joined(named.filter { food in !denials.contains { $0.overlaps(food.range) } && !(isNameless && !food.name.isEmpty) })
        // "Вчорашня курка" may be yesterday's entry, but as food it is a leftover eaten today.
        namedMeal = moments.isEmpty ? nil : zip([""] + words, words).lazy.compactMap { before, word -> MealSlot? in
            guard !IntentWords.toward.contains(before), !EatingVerbs.contains(word) else { return nil }
            return MomentParser.parse(word, now: context.now, calendar: context.calendar).slot
        }.first
        entryDay = moments.compactMap(\.day).first ?? (words.contains(where: Self.isYesterdays) ? context.today.adding(days: -1) : nil)
    }

    /// "Курка 300 г і рис 200 г, залишив 50 г рису" names the rice twice, and there is one portion of it. An amount of its own
    /// makes it another portion.
    private static func joined(_ foods: [NamedFood]) -> [NamedFood] {
        var found: [NamedFood] = []
        for food in foods {
            guard !food.name.isEmpty, food.facts.isEmpty, food.quantity?.isShare ?? true, let index = found.firstIndex(where: {
                $0.quantity != nil && !$0.name.isEmpty && NameMatcher.score(food.name, against: $0.name) >= FoodFinder.threshold
            }) else {
                found.append(food)
                continue
            }
            if let share = food.quantity?.fraction { found[index].quantity = found[index].quantity?.scaled(by: share) }
            found[index].deductions += food.deductions
            found[index].isPartOpen = found[index].isPartOpen || food.isPartOpen
            found[index].settle()
        }
        return found
    }

    /// "Вчорашній", "yesterday's", "wczorajszy"
    static func isYesterdays(_ word: String) -> Bool { ["вчорашн", "yesterday's", "wczorajsz"].contains(where: word.hasPrefix) }

    /// Applies the day chosen in an answer and picks the hour that fits: "пив о 9", written in the evening, was at 9:00.
    private static func settled(
        _ reading: MomentReading, by answers: ConversationMessage.Answers, in context: ConversationContext
    ) -> MomentReading {
        var moment = reading
        if let day = answers.day, moment.day == nil {
            moment.day = day
            moment.ambiguities.removeAll { if case .day = $0 { true } else { false } }
        }
        for case .time(let times) in moment.ambiguities where moment.time == nil {
            func instant(_ time: LocalTime) -> Date { context.calendar.instant(on: moment.day ?? context.selectedDay, at: time) }
            let fitting = moment.isFuture == true
                ? times.first { instant($0) > context.now } : times.last { instant($0) <= context.now }
            moment.time = fitting ?? times.first
            moment.ambiguities.removeAll { if case .time = $0 { true } else { false } }
        }
        return moment
    }

    // MARK: What was not eaten

    /// Parts of the text that only say what nobody ate.
    private static func denials(in clauses: [Clause], _ text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        for (index, clause) in clauses.enumerated() {
            // "Не їв банан і яблуко" denies both. An amount or a verb starts a statement of its own.
            let continues = found.last.map { last in
                !clause.hasVerb && !clause.words.contains { $0.contains(where: \.isNumber) }
                    && !text[last.upperBound..<clause.range.lowerBound].contains(",")
            } ?? false
            // "Не хліб, а рис 200 г"
            let next = index + 1 < clauses.count ? text[clause.range.upperBound..<clauses[index + 1].range.lowerBound] : ""
            let isReplaced = clause.words.first.map(IntentWords.negation.contains) ?? false && !clause.hasVerb
                && !clause.words.contains { $0.contains(where: \.isNumber) }
                && TextNormalizer.words(String(next)).contains(where: IntentWords.but.contains)
            if isDenial(clause) || continues || isReplaced { found.append(clause.range) }
        }
        return found
    }

    private static func isDenial(_ clause: Clause) -> Bool {
        if clause.has(IntentWords.refused) { return true }
        return clause.words.indices.contains { index in
            guard IntentWords.negation.contains(clause.words[index]) else { return false }
            // "Не доїв" left a part of it, which is not the same as not eating.
            let next = clause.words[(index + 1)...].prefix(2)
            return next.contains { EatingVerbs.tense($0) != nil || eating.contains($0) || IntentWords.bring.contains($0) }
                && !next.contains(where: IntentWords.finish.contains)
        }
    }

    /// Infinitives after "didn't" and "не буду".
    fileprivate static let eating: Set<String> = ["eat", "drink", "have", "want", "їсти", "пити", "jeść", "jesc", "pić", "pic", "їм", "п'ю"]

    // MARK: Questions about the whole message

    func has(_ words: Set<String>) -> Bool { !words.isDisjoint(with: self.words) }

    /// Names of foods, without clauses that only state an amount.
    var names: [String] { foods.map(\.name).filter { !$0.isEmpty } }
    var slots: [MealSlot] {
        moments.flatMap { moment -> [MealSlot] in
            if let slot = moment.slot { return [slot] }
            for case .slot(let slots) in moment.ambiguities { return slots }
            return []
        }
    }

    /// Days that fit an unclear weekday, for one question.
    var dayChoices: [LocalDate]? {
        for case .day(let days) in moments.flatMap(\.ambiguities) where days.count > 1 { return days }
        return nil
    }

    /// The verb next to a moment, or anywhere when no other moment is named. "Повечеряв" is a meal and a verb at once.
    func tense(of moment: MomentReading?) -> VerbTense? {
        func tense(_ words: [String]) -> VerbTense? { words.lazy.compactMap(EatingVerbs.tense).first }
        guard let moment else { return tense(words) }
        let near = clauses.filter { clause in moment.ranges.contains { $0.overlaps(clause.range) } }.flatMap(\.words)
        // "Суп доїв, сібас забрав на вечерю", "третину з'їв, решту на вечерю": that part has not been eaten.
        let isKept = near.contains { IntentWords.rest.contains($0) || IntentWords.carry.contains($0) || IntentWords.leave.contains($0) }
        if let tense = tense(near) ?? (isKept ? .future : nil) { return tense }
        return (moments.count == 1 ? tense(words) : nil)
            ?? (moment.day == nil ? moment.isFuture.map { $0 ? .future : .past } : nil)
    }

    /// "З'їв", "had", but not "було": somebody ate this amount.
    var saysEaten: Bool { words.contains(where: EatingVerbs.isEaten) }

    /// The clause that names a food, and what follows until another one is named: "риба, 200 г", "яйця, по 60 г".
    func clauses(about food: NamedFood) -> [Clause] {
        let starts = (foods + denied).filter { !$0.name.isEmpty }.map(\.range.lowerBound).sorted()
        let next = starts.first { $0 > food.range.lowerBound }
        let begin = starts.first == food.range.lowerBound ? message.text.startIndex : food.range.lowerBound
        return clauses.filter { clause in
            clause.range.overlaps(food.range) || (clause.range.lowerBound >= begin && next.map { clause.range.lowerBound < $0 } ?? true)
        }
    }

    /// "Протеїн 40 г, молоко 500 мл, випив половину": a share that names no food is about all of them.
    var shareOfEverything: (clause: Clause, share: Rational)? {
        for clause in clauses where !clause.has(IntentWords.rest) {
            let inside = reading.mentions.filter { clause.range.overlaps($0.range) }
            if inside.count == 1, inside[0].quantity.isShare, inside[0].quantity.unit == .serving, !namesFood(clause) {
                return (clause, inside[0].quantity.fraction)
            }
        }
        return nil
    }

    func namesFood(_ clause: Clause) -> Bool { namings.contains { $0.overlaps(clause.range) } }

    /// The message as if these parts had not been said.
    func without(_ clauses: [Clause]) -> ConversationMessage {
        var rest = message
        for clause in clauses.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) { rest.text.replaceSubrange(clause.range, with: "") }
        return rest
    }

    /// A share such as "половину", or `nil` for a plain amount. Next to "залишив" it is the part that was left.
    var share: Rational? {
        reading.mentions.first { [.consumed, .unclear].contains($0.role) && $0.quantity.isShare }?.quantity.fraction
    }

    var saysRest: Bool { has(IntentWords.rest) }

    /// "Все", "all of it", "the whole thing": nothing but that.
    var saysEverything: Bool { Self.saysEverything(words) }

    private static func saysEverything(_ words: [String]) -> Bool {
        let rest = words.filter { word in
            !IntentWords.politeness.contains(word) && !IntentWords.this.contains(word) && !around.contains(word) && EatingVerbs.tense(word) == nil
        }
        return !rest.isEmpty && rest.allSatisfy(IntentWords.everything.contains)
    }
    private static let around: Set<String> = ["of", "the", "i", "я", "ja", "thing", "lot", "порцію", "portion"]

    // MARK: Medicine

    var isAboutMedicine: Bool {
        if words.contains(where: { word in
            !word.hasPrefix("вітамінн") && IntentWords.medicine.contains(where: word.hasPrefix)
        }) || has(IntentWords.medicineVerbs) || foods.contains(where: { Self.isMedicine($0.name) }) { return true }
        // Nobody weighs food in milligrams. "Кава 200 мл, 80 мг кофеїну" is still a drink.
        let rest = message.text.replacing(/\d\s?(?:мг|мкг|мо|mg|mcg|µg|μg|iu)(?!\p{L})/.ignoresCase(), with: "")
        return rest != message.text && QuantityParser.parse(rest).mentions.isEmpty
    }

    /// The thing itself is a supplement or a medicine: "омега-3", "D3", "аспірин". "Яйця з омега-3" are eggs.
    private static func isMedicine(_ name: String) -> Bool {
        let tokens = TokenizedText(name).tokens.filter { $0.kind == .word }.map(\.text)
        if tokens.contains(where: IntentWords.vitaminCodes.contains) { return tokens.count <= 2 }
        guard let first = tokens.first, !first.hasPrefix("мультивітамінн") else { return false }
        let isSupplement = IntentWords.supplements.contains { first.hasPrefix($0) && first.count <= $0.count + 4 }
        return isSupplement || IntentWords.medicineEndings.contains { NameMatcher.stem(first).hasSuffix($0) }
    }

    /// "Вага 84,3 кг". Only a plausible body weight counts, so "вага 200 г" stays food.
    var bodyWeight: Rational? {
        let grams = reading.mentions.first { $0.quantity.unit == .gram }?.quantity.value
        // "84,3 кг" and nothing else can only be a body weight.
        guard has(IntentWords.weight) || (names.isEmpty && reading.mentions.count == 1 && (grams ?? 0) >= 25_000),
              let kilograms = grams.map({ $0 / 1000 }) ?? reading.bareNumbers.first?.value else { return nil }
        return kilograms >= 25 && kilograms <= 400 ? kilograms : nil
    }

    var asksForSuggestion: Bool {
        has(IntentWords.suggest) || (has(IntentWords.question) && has(IntentWords.ordering)) || (asksWhat && !isAboutPast)
    }

    /// "Що на вечерю?"
    private var asksWhat: Bool { has(IntentWords.question) && message.text.contains("?") && !slots.isEmpty && names.isEmpty }
    private var isAboutPast: Bool { words.contains { EatingVerbs.tense($0) == .past } }

    /// "Скільки калорій залишилось?", "що я сьогодні їв?"
    var asksAboutTheDay: Bool {
        if has(IntentWords.budgetQuestion), has(IntentWords.budget) { return true }
        // "Скільки я сьогодні з'їв?", "що було на вечерю?"
        let asked = names.allSatisfy { TextNormalizer.words($0).allSatisfy(IntentWords.budgetQuestion.contains) }
        if asksWhat || (has(IntentWords.budgetQuestion) && message.text.contains("?") && asked), isAboutPast { return true }
        return has(IntentWords.question) && (words.contains("did") || (has(IntentWords.mealVerbs) && !has(IntentWords.ordering)))
    }

    var asksToRepeat: Bool { has(IntentWords.again) || (has(IntentWords.same) && has(IntentWords.that)) }

    /// Greetings, answers to nothing in particular and amounts nobody can use: "дякую", "точно?", "трохи".
    var isSmallTalk: Bool {
        let talk = [
            IntentWords.smallTalk, IntentWords.confirm, IntentWords.needed, IntentWords.negation, IntentWords.politeness, IntentWords.vague,
            IntentWords.everything,
        ]
        return reading.mentions.isEmpty && reading.bareNumbers.isEmpty && !saysEverything
            && words.allSatisfy { word in talk.contains { $0.contains(word) } }
    }
}

extension EnteredQuantity {
    /// "Половину", "третину": says how much of something, but not how much that is.
    var isShare: Bool { value == 1 && fraction < 1 && unit != .gram && unit != .milliliter }
}
