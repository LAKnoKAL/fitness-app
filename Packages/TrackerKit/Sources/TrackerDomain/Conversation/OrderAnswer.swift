import Foundation

/// What a few words say about the dishes on offer. Reading them stores nothing.
public enum OrderAnswer: Sendable, Hashable {
    /// The kitchen is out of it, or nobody wants it. `nil` is the dish being offered.
    case decline(String?)
    case choose(DishChoice)
    /// Several names fit equally well.
    case unclear([String])
    case size(OrderSize)
    case hoursToNextMeal(Rational)
    /// Something else from the same menu.
    case another

    public struct DishChoice: Sendable, Hashable {
        public var name: String
        /// One dish in all its sizes.
        public var ids: [UUID]
        /// Parts of one order. Something taken along whole has nothing eaten yet.
        public var eaten: Rational = 1
        public var kept: Rational = 0
        /// How many were ordered. The parts above are parts of all of them.
        public var count: Rational = 1
        /// What was left out, one by one: "без рису", "без соусу".
        public var without: [String] = []
        /// True for "порахуй" and "з'їв", false for "беру".
        public var isEaten = false
        /// Meal and day of what is eaten, when the words name them.
        public var slot: MealSlot?
        public var day: LocalDate?
        /// The same for the kept part.
        public var keptFor: MealSlot?
        public var keptOn: LocalDate?
        /// Food named in the same message that is no dish of this menu.
        public var notCounted: [String] = []

        public init(name: String, ids: [UUID]) {
            self.name = name
            self.ids = ids
        }
    }

    /// All answers in one message: "юшку з'їв, сібас забрав на вечерю". Empty when it is about something else.
    public static func read(_ text: String, about session: OrderSession, now: Date, calendar: ReportingCalendar) -> [OrderAnswer] {
        let found = OrderReader(session: session, now: now, calendar: calendar).read(text)
        return found.isAboutMenu ? found.answers : []
    }

    /// Answers inside a message that also says other things: "підбери обід, я дуже голодний".
    public static func mentions(in text: String, about session: OrderSession, now: Date, calendar: ReportingCalendar) -> [OrderAnswer] {
        OrderReader(session: session, now: now, calendar: calendar).read(text).answers
    }

    /// Kinds of food the words rule out for the whole menu: "підбери обід без риби і горіхів". Only what the app can look for.
    public static func exclusions(in text: String) -> [String] {
        OrderReader.clauses(text).flatMap { clause in
            let tokens = OrderReader.tokens(clause), words = tokens.map(OrderReader.word)
            let phrases = LeftOutFood.phrases(in: tokens) { _ in false }
            // "Не їм рибу": the word after it is the food.
            let refused = Words.notEating.matches(in: words).compactMap { match -> LeftOutFood? in
                match.words.upperBound < words.count ? LeftOutFood(tokens, from: match.words.upperBound) : nil
            }
            return (phrases + refused).map(\.food)
        }.filter { DishExclusion($0)?.isKnown == true }
    }
}

/// "Без рису" in a message.
private struct LeftOutFood {
    /// The words of the message it takes up.
    var positions: Range<Int>
    /// "Рису", as it was said.
    let food: String
    /// "Без рису". "Крім" and "no" become the same words.
    let phrase: String

    private static let starts = [
        "без": "без", "крім": "без", "окрім": "без", "without": "without", "no": "without", "except": "without",
        "bez": "bez", "oprócz": "bez", "oprocz": "bez",
    ]

    /// Reads one food from this word on.
    init(_ tokens: [String], from start: Int, after preposition: String = "") {
        let words = tokens.map(OrderReader.word), rest = Array(words[start...])
        // As many words as a food the app knows: "картоплі фрі", "соєвого соусу".
        let known = DishLexicon.terms.matches(in: rest).first { $0.words.lowerBound == 0 }?.words.count ?? 1
        var length = 1
        if rest[0].unicodeScalars.contains(where: { (0x0400...0x04FF).contains($0.value) }) {
            while length < rest.count, FoodWords.isGenitiveAdjective(rest[length - 1]) { length += 1 }
        } else {
            while length < min(rest.count, 3), !FoodWords.accompanying.contains(rest[length]), !FoodWords.listing.contains(rest[length]),
                  !OrderWords.phrases.contains([rest[length]]) { length += 1 }
        }
        length = max(length, known)
        positions = start..<start + length
        food = tokens[positions].map { $0.trimmingCharacters(in: .punctuationCharacters) }.joined(separator: " ")
        phrase = preposition + " " + food
    }

    /// Every food after "без", also in a list: "без рису і соусу".
    ///
    /// - Parameter isNext: True when the list ends before this word, because it names the next dish: "без рису і юшку".
    static func phrases(in tokens: [String], endingBefore isNext: (Int) -> Bool) -> [LeftOutFood] {
        let words = tokens.map(OrderReader.word)
        var found: [LeftOutFood] = [], index = 0
        while index + 1 < words.count {
            guard let preposition = starts[words[index]] else {
                index += 1
                continue
            }
            // "Without the rice"
            var start = index + 1
            while start + 1 < words.count, FoodWords.determiners.contains(words[start]) { start += 1 }
            var item = LeftOutFood(tokens, from: start, after: preposition)
            item.positions = index..<item.positions.upperBound
            found.append(item)
            while item.positions.upperBound + 1 < words.count, FoodWords.listing.contains(words[item.positions.upperBound]),
                  !isNext(item.positions.upperBound + 1) {
                let joint = item.positions.upperBound
                item = LeftOutFood(tokens, from: joint + (starts[words[joint + 1]] == nil || joint + 2 >= words.count ? 1 : 2), after: preposition)
                item.positions = joint..<item.positions.upperBound
                found.append(item)
            }
            index = item.positions.upperBound
        }
        return found
    }
}

/// Reads one message about a menu part by part.
private struct OrderReader {
    let session: OrderSession
    let now: Date
    let calendar: ReportingCalendar

    /// What one part of a message says: "половину сібаса забрав на вечерю".
    private struct Part {
        var match = OrderMatch.nothing
        /// "Скляну курку і рис": joined to the part before it.
        var isListed = false
        /// "Сібаса теж"
        var isAlso = false
        var isRefused = false
        /// `nil` when no verb tells.
        var isEaten: Bool?
        var isKept = false
        var isRest = false
        var shares: [Rational] = []
        var count: Rational?
        var without: [LeftOutFood] = []
        var slot: MealSlot?
        var day: LocalDate?
        /// Food that is no dish of this menu.
        var food: String?
        /// Words about something else.
        var isForeign = false
        /// How hungry somebody is, or when the next meal comes.
        var other: OrderAnswer?

        var isAboutDish: Bool { match != .nothing }
        var saysHowMuch: Bool { isRest || !shares.isEmpty || count != nil }
    }

    func read(_ text: String) -> (answers: [OrderAnswer], isAboutMenu: Bool) {
        // "Скільки білка в сібасі?" orders nothing.
        guard !Words.question.isMentioned(in: TextNormalizer.words(text)) else { return ([], false) }
        return answers(completed(Self.clauses(text).flatMap(parts)))
    }

    // MARK: Cutting a message into parts

    static func tokens(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }
    static func word(_ token: String) -> String { TextNormalizer.words(token).joined(separator: " ") }

    static func clauses(_ text: String) -> [String] {
        let characters = Array(text)
        var clauses = [""]
        for (index, character) in characters.enumerated() {
            // "1,5 порції"
            let isInNumber = index > 0 && index + 1 < characters.count && characters[index - 1].isNumber && characters[index + 1].isNumber
            if ",;.!\n".contains(character), !isInNumber { clauses.append("") } else { clauses[clauses.count - 1].append(character) }
        }
        return clauses.flatMap { clause in
            tokens(clause).split { Words.contrasting.contains($0.lowercased()) }.map { $0.joined(separator: " ") }
        }
    }

    /// "Скляну курку і рис" names two dishes, "салат з куркою та авокадо" one.
    private func parts(_ clause: String) -> [Part] {
        let tokens = Self.tokens(clause), words = tokens.map(Self.word)
        let whole = part(clause)
        if session.find(clause).isComplete { return [whole] }
        let leftOut = Set(LeftOutFood.phrases(in: tokens) { isObject(words[$0]) }.flatMap(\.positions))
        for index in words.indices.dropFirst().dropLast() where Words.joining.contains(words[index]) && !leftOut.contains(index) {
            let head = part(tokens[..<index].joined(separator: " "))
            var tail = parts(tokens[(index + 1)...].joined(separator: " "))
            guard isWorthAPart(head, of: tokens[..<index]), !tail.isEmpty, tail.allSatisfy({ isWorthAPart($0, of: tokens[(index + 1)...]) })
            else { continue }
            tail[0].isListed = true
            return [head] + tail
        }
        return [whole]
    }

    /// "Курка з рисом і овочами" is one dish, although the menu has something called "Овочі" too.
    private func isWorthAPart(_ part: Part, of tokens: ArraySlice<String>) -> Bool {
        switch part.match {
        case .nothing: part.food != nil || part.isRefused && !part.isForeign || (part.isRest || part.isKept) && !part.isForeign
        case .unclear: true
        case .dish, .addOn: session.find(tokens.joined(separator: " ")).isNamed || !part.without.isEmpty
        }
    }

    /// "Юшку" is what somebody takes, "юшки" what is left out.
    private func isObject(_ word: String) -> Bool {
        if OrderWords.phrases.contains([word]) { return true }
        return session.dishes.contains { dish in
            TextNormalizer.words(dish.name).prefix { !OrderName.companions.contains($0) }.contains { name in
                (name.hasSuffix("а") ? name.dropLast() + "у" : name.hasSuffix("я") ? name.dropLast() + "ю" : name[...]) == word[...]
            }
        }
    }

    // MARK: Reading one part

    private func part(_ text: String) -> Part {
        let tokens = Self.tokens(text), spoken = tokens.map(Self.word)
        var part = Part(), said = text
        if !session.hasNameWithout(text) {
            part.without = LeftOutFood.phrases(in: tokens) { isObject(spoken[$0]) }
            let gone = Set(part.without.flatMap(\.positions))
            said = tokens.indices.filter { !gone.contains($0) }.map { tokens[$0] }.joined(separator: " ")
        }
        let words = TextNormalizer.words(said)
        part.match = session.match(said)
        // "Сібас забрав на вечерю": what happens to the dish is no part of its name.
        if part.match == .nothing { part.match = session.match(Words.table.uncovered(words).joined(separator: " ")) }

        let amounts = QuantityParser.parse(said), mentions = amounts.mentions.map(\.quantity)
        let isWeighed = mentions.contains { $0.unit == .gram || $0.unit == .milliliter }
        // "200 г курки" is weighed food, not a dish somebody serves.
        if isWeighed { part.match = .nothing }
        part.shares = mentions.map(\.fraction).filter { $0.isPositive && $0 < 1 }
        part.count = count(mentions, words, of: part.match)
        part.isRest = !amounts.remainders.isEmpty
        part.isAlso = Words.also.isMentioned(in: words)
        part.isKept = Words.keeping.isMentioned(in: words) || part.isRest && Words.later.isMentioned(in: words)
        part.isEaten = Words.ordering.isMentioned(in: words) ? false : Words.eaten.isMentioned(in: words) ? true : nil

        let negations = Words.refusal.matches(in: words).map(\.value)
        part.isRefused = negations.contains(true)
            || part.isAboutDish && negations.isEmpty && words.contains(where: FoodNegation.words.contains)
        let moment = MomentParser.parse(said, now: now, calendar: calendar)
        (part.slot, part.day) = (moment.slot, moment.day)

        guard !part.isAboutDish else { return part }
        // Words that are neither about ordering nor on the menu belong to something else.
        let rest = Words.table.uncovered(OrderWords.phrases.uncovered(NameMatcher.keywords(amounts.remainingText)))
        part.isForeign = isWeighed || !rest.isEmpty
        if DishLexicon.namesFood(rest) {
            let wanted = Set(rest)
            part.food = tokens.filter { wanted.contains(Self.word($0)) }
                .map { $0.trimmingCharacters(in: .punctuationCharacters) }.joined(separator: " ")
        }
        guard !part.isForeign, !part.isRefused else { return part }
        if let hours = Self.hours(in: words) ?? hours(until: said) {
            part.other = .hoursToNextMeal(hours)
        } else if let size = Words.sizes.matches(in: words).first?.value {
            part.other = .size(size)
        } else if Words.other.isMentioned(in: words) {
            part.other = .another
        }
        return part
    }

    /// "Дві скляні курки", "x2", "двічі". `nil` when nothing was counted.
    private func count(_ mentions: [EnteredQuantity], _ words: [String], of match: OrderMatch) -> Rational? {
        if let times = Words.times.matches(in: words).first?.value { return times }
        guard let counted = mentions.first(where: { $0.fraction == 1 && ($0.unit == .piece || $0.unit == .serving) && $0.value != 1 })
        else { return nil }
        guard counted.unit == .piece, case .dish(let name, _) = match else { return counted.value }
        // "Піца 4 сири" has the number in its name, and five "вареники" are not five portions of them.
        let isInName = QuantityParser.parse(name).mentions.contains { $0.quantity.value == counted.value }
        let own = TextNormalizer.words(name).prefix { !OrderName.companions.contains($0) }
        return isInName || own.contains(where: Words.isPlural) ? nil : counted.value
    }

    /// "Наступна їжа через 6 годин"
    private static func hours(in words: [String]) -> Rational? {
        for (index, word) in words.enumerated().dropFirst() where Words.hour.isMentioned(in: [word]) {
            if let value = Rational(canonical: words[index - 1]), value.isPositive, value <= 24 { return value }
        }
        return nil
    }

    /// "Далі їм о 20:00"
    private func hours(until text: String) -> Rational? {
        let moment = MomentParser.parse(text, now: now, calendar: calendar)
        guard let time = moment.time, moment.precision == .exact else { return nil }
        let today = calendar.localDate(of: now), next = calendar.instant(on: today, at: time)
        let minutes = Int((next > now ? next : calendar.instant(on: today.adding(days: 1), at: time)).timeIntervalSince(now) / 60)
        return minutes > 0 && minutes <= 24 * 60 ? Rational(minutes, 60) : nil
    }

    // MARK: Putting the parts together

    /// "З'їв скляну курку і рис", "курки і юшки немає": one verb and one meal are said for several dishes.
    private func completed(_ parts: [Part]) -> [Part] {
        var parts = parts
        for index in parts.indices where parts[index].isAboutDish {
            let next = parts.indices.contains(index + 1) && parts[index + 1].isListed && parts[index + 1].isAboutDish ? parts[index + 1] : nil
            let previous = parts[..<index].last { $0.isAboutDish }
            let isJoined = parts[index].isListed || parts[index].isAlso
            if parts[index].isEaten == nil, !parts[index].isKept, !parts[index].isRefused {
                if isJoined, let previous {
                    (parts[index].isRefused, parts[index].isKept) = (previous.isRefused, previous.isKept)
                } else if let next, next.isEaten == nil {
                    (parts[index].isRefused, parts[index].isKept) = (next.isRefused, next.isKept)
                }
            }
            let verbs = parts[..<index].reversed() + parts[(index + 1)...]
            if parts[index].isEaten == nil, !parts[index].isKept { parts[index].isEaten = verbs.first { $0.isEaten != nil }?.isEaten }
            if parts[index].slot == nil, parts[index].day == nil,
               let when = [previous, next].compactMap(\.self).first(where: { $0.isKept == parts[index].isKept && ($0.slot != nil || $0.day != nil) }) {
                (parts[index].slot, parts[index].day) = (when.slot, when.day)
            }
        }
        return parts
    }

    private func answers(_ parts: [Part]) -> (answers: [OrderAnswer], isAboutMenu: Bool) {
        var answers: [OrderAnswer] = [], notCounted: [String] = []
        var isAboutDish = false, isForeign = false, hasShare = false
        /// The dish the words before were about.
        var choice: OrderAnswer.DishChoice? {
            get { if case .choose(let choice)? = answers.last { choice } else { nil } }
            set { if let newValue { answers[answers.count - 1] = .choose(newValue) } }
        }
        for part in parts {
            isAboutDish = isAboutDish || part.isAboutDish
            switch part.match {
            case .unclear(let names): answers.append(.unclear(names))
            case .dish(let name, _) where part.isRefused, .addOn(let name) where part.isRefused: answers.append(.decline(name))
            case .dish(let name, let ids):
                answers.append(.choose(chosen(name, ids, part)))
                hasShare = !part.shares.isEmpty
            case .addOn(let name): notCounted.append(name)
            case .nothing where part.isForeign:
                isForeign = true
                if let food = part.food, !part.isRefused { notCounted.append(food) }
            case .nothing where part.isRefused && part.without.isEmpty:
                // "Сібаса, на жаль, не буде"
                if let choice { answers[answers.count - 1] = .decline(choice.name) } else { answers.append(.decline(nil)) }
            case .nothing where !part.without.isEmpty:
                let refused = part.without.compactMap { dish(refusedBy: $0, after: choice, isRefused: part.isRefused) }
                if !refused.isEmpty {
                    answers += refused.map { .decline($0) }
                    isAboutDish = true
                } else if let last = choice {
                    var changed = last
                    changed.without += part.without.map(\.phrase)
                    choice = changed
                } else {
                    isForeign = true
                }
            case .nothing where part.saysHowMuch || part.isKept:
                guard let last = choice else { break }
                choice = divided(last, hasShare: hasShare, by: part)
            case .nothing:
                if let other = part.other { answers.append(other) }
            }
        }
        if !notCounted.isEmpty, let index = answers.lastIndex(where: { if case .choose = $0 { true } else { false } }),
           case .choose(var choice) = answers[index] {
            choice.notCounted = notCounted
            answers[index] = .choose(choice)
        }
        return (answers, isAboutDish || !isForeign)
    }

    private func chosen(_ name: String, _ ids: [UUID], _ part: Part) -> OrderAnswer.DishChoice {
        var choice = OrderAnswer.DishChoice(name: name, ids: ids)
        // "Половину з'їм, половину заберу" names both parts, "половину заберу" only the kept one.
        choice.eaten = part.shares.first.map { part.isKept && part.shares.count == 1 ? 1 - $0 : $0 } ?? (part.isKept ? 0 : 1)
        choice.kept = part.isKept ? 1 - choice.eaten : 0
        choice.count = part.count ?? 1
        choice.without = part.without.map(\.phrase)
        choice.isEaten = part.isEaten ?? false
        if part.isKept {
            (choice.keptFor, choice.keptOn) = (part.slot, part.day)
        } else {
            (choice.slot, choice.day) = (part.slot, part.day)
        }
        return choice
    }

    /// "…, решту завтра", "…, половину заберу", "…, дві порції"
    private func divided(_ choice: OrderAnswer.DishChoice, hasShare: Bool, by part: Part) -> OrderAnswer.DishChoice {
        var choice = choice
        choice.count = part.count ?? choice.count
        let isLater = part.isKept || part.day.map { $0 > calendar.localDate(of: now) } ?? false || part.isRest && part.slot != nil
        if isLater {
            if let share = part.shares.first, !hasShare { choice.eaten = 1 - share }
            choice.kept = min(part.shares.first ?? 1, 1 - choice.eaten)
            if choice.kept.isPositive { (choice.keptFor, choice.keptOn) = (part.slot, part.day) }
        } else if let share = part.shares.first, !part.isRest {
            choice.eaten = share
        }
        return choice
    }

    /// The dish that "без …" turns down. Without rice a chicken with rice is still wanted.
    private func dish(refusedBy item: LeftOutFood, after choice: OrderAnswer.DishChoice?, isRefused: Bool) -> String? {
        let found = session.find(item.food)
        guard case .dish(let name, let ids) = found.match, found.isNamed else { return nil }
        let chosen = choice?.ids ?? session.choices.map(\.dishID)
        if let exclusion = DishExclusion(item.food), session.dishes.contains(where: { dish in
            chosen.contains(dish.id) && !ids.contains(dish.id)
                && exclusion.presence(in: DishReader.contents(name: dish.name, details: dish.details)) != .none
        }) { return nil }
        if choice != nil, !isRefused, !found.isWhole { return nil }
        // "Без сібаса" is about every dish with it, not about one name.
        return found.isWhole || isRefused || DishExclusion(item.food)?.isKnown != true ? name : nil
    }
}

private enum FoodNegation {
    static let words: Set<String> = ["не", "not", "nie"]
}

private enum Words {
    /// "Не тільки сібас" refuses nothing.
    static let refusal = PhraseTable<Bool>([
        ("відмов*,немає,нема,закінч*,скінч*,скасу*,скасов*,прибер*,прибра*,недоступ*,не хоч*,не буд*,не треба,не подоба*,не їм,не дал*,не бер*,"
            + "не візьм*,не привез*,не завез*,не готу*,не робл*,не замовля*,declin*,refus*,unavailable,sold out,ran out,run out,out of,is out,"
            + "are out,was out,all out,gone,don't,doesn't,will be no,there is no,there's no,not available,cancel*,remove*,nie ma,brak,zabrak*,"
            + "skończ*,skoncz*,nie chcę,nie chce,nie będzie,nie bedzie,nie biorę,nie biore,odmów*,odmow*,usuń,usun", true),
        ("не тільки,не лише,не лиш,не доїв*,не доїл*,не весь,не всю,не усю,не все,не забу*,не дуже,не голодн*,not only,not all,not hungry,"
            + "not very,not so,don't forget,nie tylko,nie bardzo,nie zapom*", false),
    ])
    /// "Не їм рибу"
    static let notEating = PhraseTable<Void>([
        ("не хочу,не їм,не люблю,don't want,don't eat,don't like,nie chcę,nie chce,nie jem,nie lubię,nie lubie", ()),
    ])
    static let question: PhraseTable<Void> = PhraseTable([
        ("скільки,чому,чи,який,яка,яке,які,яку,how,what,which,why,ile,czy,jaki,jaka,jakie,dlaczego", ()),
    ])
    static let keeping = PhraseTable<Void>([
        ("забер*,забра*,з собою,додому,залиш*,лишу,відклад*,на потім,take away,takeaway,home,keep,kept,save,saved,for later,zabior*,zabra*,"
            + "do domu,na później,na pozniej", ()),
    ])
    /// Said about the rest, these keep it as well.
    static let later = PhraseTable<Void>([("потім,пізніше,доїм,доїмо,later,później,pozniej", ())])
    static let eaten = PhraseTable<Void>([
        ("порахуй*,рахуй*,запиш*,додай*,врахуй*,з'їв,з'їла,з'їли,їв,їла,їли,взяв,взяла,count,log,add,ate,had,eaten,policz*,zapisz*,"
            + "zjadł*,zjadl*", ()),
    ])
    static let ordering = PhraseTable<Void>([
        ("замовля*,замовлю,беру,візьму,буду,хочу,давай*,дайте,order,i'll,take,biorę,biore,wezmę,wezme,zamawiam,chcę,chce", ()),
    ])
    static let sizes = PhraseTable<OrderSize>([
        ("легк*,легш*,трохи,небагато,менше,не голодн*,light*,small*,not hungry,lekk*,mniej", .light),
        ("ситн*,голодн*,більше,багато,велик*,filling,hungry,bigger,large*,syt*,głodn*,glodn*,więcej,wiecej", .filling),
        ("звичайн*,звично,середн*,normal*,regular,average,normaln*,zwykł*,zwykl*", .regular),
    ])
    static let times = PhraseTable<Rational>([
        ("двічі,два рази,twice,two times,dwa razy", 2), ("тричі,три рази,three times,trzy razy", 3),
    ])
    static let other = PhraseTable<Void>([
        ("інш*,ще варіант*,ще щось,other*,another,something else,else,inn*", ()),
    ])
    static let also = PhraseTable<Void>([("теж,також,too,also,either,też,tez,także,takze", ())])
    static let hour = PhraseTable<Void>([("год,година,години,годин,годину,h,hour,hours,hrs,godz,godzin*", ())])
    /// Between two dishes.
    static let joining: Set<String> = ["і", "й", "та", "and", "i", "oraz", "plus", "плюс"]
    /// What follows says something new.
    static let contrasting: Set<String> = ["а", "але", "проте", "but", "ale", "+", "&"]
    /// Everything these messages are made of besides names of dishes.
    static let table = PhraseTable<Void>([
        ("відмов*,немає,нема,закінч*,скінч*,скасу*,скасов*,прибер*,прибра*,недоступ*,подоба*,дали,дають,жаль,declin*,refus*,unavailable,"
            + "sold,out,ran,run,gone,available,cancel*,remove*,brak,zabrak*,skończ*,skoncz*,odmów*,odmow*,usuń,usun,wanted,want", ()),
        ("забер*,забра*,собою,залиш*,лишу,відклад*,потім,пізніше,додому,доїм,доїмо,away,takeaway,home,keep,kept,save,saved,later,zabior*,"
            + "zabra*,domu,później,pozniej", ()),
        ("легк*,легш*,трохи,небагато,менше,голодн*,ситн*,більше,багато,велик*,звичайн*,звично,середн*,light*,small*,hungry,"
            + "filling,bigger,large*,normal*,regular,average,lekk*,mniej,syt*,głodn*,glodn*,więcej,wiecej,zwykł*,zwykl*", ()),
        ("інш*,ще,щось,варіант*,other*,another,something,else,inn*,coś,cos,дуже,very,bardzo,будь,ласка", ()),
        ("теж,також,тоді,просто,too,also,either,then,just,też,tez,także,takze", ()),
        ("год,година,години,годин,годину,h,hour*,hrs,godz,godzin*,наступн*,далі,їжа,їжі,їсти,поїм,next,meal,eat,następn*,"
            + "nastepn*,posiłek,posilek,через,до,о,об,at,in,until,za,o", ()),
        ("і,й,та,а,але,є,там,тут,цього,його,її,їх,вона,він,воно,вони,они,and,but,the,a,is,are,it,it's,that's,they,them,i,to,tego,tam,я,ми", ()),
    ])

    /// "Вареники" on a menu are one portion of several.
    static func isPlural(_ word: String) -> Bool {
        if ["крила", "крильця", "реберця", "яйця"].contains(word) { return true }
        if ["смузі", "паніні", "спагеті", "спагетті", "карі", "чилі", "чілі", "hummus", "asparagus", "couscous"].contains(word) { return false }
        return word.count > 3 && (["и", "і", "ї"].contains { word.hasSuffix($0) } || word.hasSuffix("s") && !word.hasSuffix("ss"))
    }
}

extension PhraseTable {
    func isMentioned(in words: [String]) -> Bool { !matches(in: words).isEmpty }
}
