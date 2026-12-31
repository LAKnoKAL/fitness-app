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
        /// True for "порахуй" and "з'їв", false for "беру".
        public var isEaten = false
        /// Meal the kept part is for, when the words name one.
        public var keptFor: MealSlot?

        public init(
            name: String, ids: [UUID], eaten: Rational = 1, kept: Rational = 0, isEaten: Bool = false, keptFor: MealSlot? = nil
        ) {
            self.name = name
            self.ids = ids
            self.eaten = eaten
            self.kept = kept
            self.isEaten = isEaten
            self.keptFor = keptFor
        }
    }

    /// All answers in one message: "юшку з'їв, сібас забрав на вечерю". Empty when any part is about something else.
    public static func read(_ text: String, about session: OrderSession, now: Date, calendar: ReportingCalendar) -> [OrderAnswer] {
        let parts = clauses(text).map { OrderAnswer($0, about: session, now: now, calendar: calendar) }
        if parts.count > 1, !parts.contains(nil) { return parts.compactMap(\.self) }
        return OrderAnswer(text, about: session, now: now, calendar: calendar).map { [$0] } ?? []
    }

    /// Answers inside a message that also says other things: "підбери обід, я дуже голодний".
    public static func mentions(in text: String, about session: OrderSession, now: Date, calendar: ReportingCalendar) -> [OrderAnswer] {
        let whole = read(text, about: session, now: now, calendar: calendar)
        return whole.isEmpty ? clauses(text).compactMap { OrderAnswer($0, about: session, now: now, calendar: calendar) } : whole
    }

    private static func clauses(_ text: String) -> [String] {
        text.replacingOccurrences(of: " а ", with: ",").split { ",;\n".contains($0) }.map(String.init)
    }

    /// `nil` when the words are not about the menu, such as food eaten at home.
    public init?(_ text: String, about session: OrderSession, now: Date, calendar: ReportingCalendar) {
        let words = TextNormalizer.words(text)
        guard !words.isEmpty else { return nil }
        var match = session.match(text)
        // "Сібас забрав на вечерю": what happens to the dish is no part of its name.
        if match == .nothing { match = session.match(Words.table.uncovered(words).joined(separator: " ")) }
        // Words that are neither about ordering nor on the menu belong to something else.
        let hasForeignWords = match == .nothing && !Words.table.uncovered(OrderWords.phrases.uncovered(NameMatcher.keywords(text))).isEmpty

        if Words.refusal.isMentioned(in: words) {
            switch match {
            case .dish(let name, _), .addOn(let name): self = .decline(name)
            case .unclear(let names): self = .unclear(names)
            case .nothing:
                guard !hasForeignWords else { return nil }
                self = .decline(nil)
            }
            return
        }
        if case .unclear(let names) = match {
            self = .unclear(names)
            return
        }
        if case .dish(let name, let ids) = match {
            let mentions = QuantityParser.parse(text).mentions.map(\.quantity)
            // "200 г курки" is weighed food, not a dish somebody serves.
            guard !mentions.contains(where: { $0.unit == .gram || $0.unit == .milliliter }) else { return nil }
            let shares = mentions.map(\.fraction).filter { $0.isPositive && $0 < 1 }
            let isKept = Words.keeping.isMentioned(in: words)
            // "Половину з'їм, половину заберу" names both parts, "половину заберу" only the kept one.
            let eaten = shares.first.map { isKept && shares.count == 1 ? 1 - $0 : $0 } ?? (isKept ? 0 : 1)
            self = .choose(DishChoice(
                name: name, ids: ids, eaten: eaten, kept: isKept ? 1 - eaten : 0,
                isEaten: Words.eaten.isMentioned(in: words) && !Words.ordering.isMentioned(in: words),
                keptFor: isKept ? MomentParser.parse(text, now: now, calendar: calendar).slot : nil
            ))
            return
        }
        guard !hasForeignWords else { return nil }
        if let hours = Self.hours(in: words) ?? Self.hours(until: text, now: now, calendar: calendar) {
            self = .hoursToNextMeal(hours)
        } else if let size = Words.sizes.matches(in: words).first?.value {
            self = .size(size)
        } else if Words.other.isMentioned(in: words) {
            self = .another
        } else {
            return nil
        }
    }

    /// "Наступна їжа через 6 годин"
    private static func hours(in words: [String]) -> Rational? {
        for (index, word) in words.enumerated().dropFirst() where Words.hour.isMentioned(in: [word]) {
            if let value = Rational(canonical: words[index - 1]), value.isPositive, value <= 24 { return value }
        }
        return nil
    }

    /// "Далі їм о 20:00"
    private static func hours(until text: String, now: Date, calendar: ReportingCalendar) -> Rational? {
        let moment = MomentParser.parse(text, now: now, calendar: calendar)
        guard let time = moment.time, moment.precision == .exact else { return nil }
        let today = calendar.localDate(of: now), next = calendar.instant(on: today, at: time)
        let minutes = Int((next > now ? next : calendar.instant(on: today.adding(days: 1), at: time)).timeIntervalSince(now) / 60)
        return minutes > 0 && minutes <= 24 * 60 ? Rational(minutes, 60) : nil
    }

    private enum Words {
        static let refusal = PhraseTable<Void>([
            ("відмов*,немає,нема,закінч*,скасу*,скасов*,прибер*,прибра*,недоступ*,не хочу,не буду,не треба,не подоба*,не їм,не дали,"
                + "declin*,refus*,unavailable,sold out,ran out,don't want,not available,cancel*,remove*,nie ma,brak,nie chcę,nie chce,"
                + "odmów*,odmow*,usuń,usun", ()),
        ])
        static let keeping = PhraseTable<Void>([
            ("забер*,забра*,з собою,залиш*,лишу,відклад*,на потім,take away,takeaway,keep,save,for later,zabior*,na później,na pozniej", ()),
        ])
        static let eaten = PhraseTable<Void>([
            ("порахуй*,запиш*,додай*,врахуй*,з'їв,з'їла,з'їли,їв,їла,взяв,взяла,count,log,add,ate,had,policz*,zapisz*,zjadł*,zjadl*", ()),
        ])
        static let ordering = PhraseTable<Void>([
            ("замовля*,замовлю,беру,візьму,буду,хочу,order,i'll,take,biorę,biore,wezmę,wezme,zamawiam,chcę,chce", ()),
        ])
        static let sizes = PhraseTable<OrderSize>([
            ("легк*,легш*,трохи,небагато,менше,не голодн*,light*,small*,not hungry,lekk*,mniej", .light),
            ("ситн*,голодн*,більше,багато,велик*,filling,hungry,bigger,large*,syt*,głodn*,glodn*,więcej,wiecej", .filling),
            ("звичайн*,звично,середн*,normal*,regular,average,normaln*,zwykł*,zwykl*", .regular),
        ])
        static let other = PhraseTable<Void>([
            ("інш*,ще варіант*,ще щось,other*,another,something else,else,inn*", ()),
        ])
        static let hour = PhraseTable<Void>([("год,година,години,годин,годину,h,hour,hours,hrs,godz,godzin*", ())])
        /// Everything these messages are made of besides names of dishes.
        static let table = PhraseTable<Void>([
            ("відмов*,немає,нема,закінч*,скасу*,скасов*,прибер*,прибра*,недоступ*,подоба*,дали,declin*,refus*,unavailable,sold,out,"
                + "ran,available,cancel*,remove*,brak,odmów*,odmow*,usuń,usun,wanted,want", ()),
            ("забер*,забра*,собою,залиш*,лишу,відклад*,потім,away,takeaway,keep,save,later,zabior*,później,pozniej", ()),
            ("легк*,легш*,трохи,небагато,менше,голодн*,ситн*,більше,багато,велик*,звичайн*,звично,середн*,light*,small*,hungry,"
                + "filling,bigger,large*,normal*,regular,average,lekk*,mniej,syt*,głodn*,glodn*,więcej,wiecej,zwykł*,zwykl*", ()),
            ("інш*,ще,щось,варіант*,other*,another,something,else,inn*,coś,cos,дуже,дуж*,very,bardzo,будь,ласка", ()),
            ("год,година,години,годин,годину,h,hour*,hrs,godz,godzin*,наступн*,далі,їжа,їжі,їсти,поїм,next,meal,eat,następn*,"
                + "nastepn*,posiłek,posilek,через,до,о,об,at,in,until,za,o", ()),
            ("і,й,та,а,але,є,там,тут,цього,його,її,їх,вона,він,воно,вони,они,and,but,the,a,is,are,it,it's,that's,they,them,i,to,tego,tam,я,ми,дуж*,very", ()),
        ])
    }
}

extension PhraseTable {
    func isMentioned(in words: [String]) -> Bool { !matches(in: words).isEmpty }
}
