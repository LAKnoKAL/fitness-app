/// Finds words about time and says what each one means, without deciding which date that is.
/// `MomentParser` resolves them, `QuantityParser` uses them to keep "о 14:30" out of the amounts.
struct MomentPiece: Sendable, Hashable {
    enum Meaning: Sendable, Hashable {
        /// Days from today: "вчора" is -1.
        case relativeDay(Int)
        case weekday(Weekday, WeekdayChoice)
        case date(day: Int, month: Int, year: Int?)
        case clock(LocalTime)
        /// An hour without a hint which half of the day: "о 8".
        case twelveHourClock(hour: Int, minute: Int)
        case dayPart(DayPart)
        case meal(MealSlot)
        /// "Годину тому". Zero is "щойно" and "зараз".
        case minutesAgo(Int)
    }

    enum WeekdayChoice: Sendable, Hashable { case unstated, last, this, next }

    let meanings: [Meaning]
    /// Tokens the words were read from, including a preposition such as "на" in "на обід".
    let tokens: Range<Int>

    init(_ meanings: Meaning..., tokens: Range<Int>) {
        self.meanings = meanings
        self.tokens = tokens
    }
}

struct MomentLexer {
    private let tokens: [TextToken]
    private let text: TokenizedText

    static func pieces(in text: TokenizedText) -> [MomentPiece] { MomentLexer(text: text, tokens: text.tokens).scan() }

    private init(text: TokenizedText, tokens: [TextToken]) {
        self.text = text
        self.tokens = tokens
    }

    private func scan() -> [MomentPiece] {
        var pieces: [MomentPiece] = []
        var index = 0
        while index < tokens.count {
            if let piece = ago(at: index) ?? clock(at: index) ?? date(at: index) ?? phrase(at: index) ?? word(at: index) {
                let lower = leadingPreposition(before: piece.tokens.lowerBound, notBefore: pieces.last?.tokens.upperBound ?? 0)
                pieces.append(MomentPiece(piece.meanings, tokens: lower..<piece.tokens.upperBound))
                index = piece.tokens.upperBound
            } else {
                index += 1
            }
        }
        return pieces
    }

    // MARK: Token access

    private func word(_ index: Int) -> String {
        index >= 0 && index < tokens.count && tokens[index].kind == .word ? tokens[index].folded : ""
    }

    private func symbol(_ index: Int, _ text: String) -> Bool {
        index >= 0 && index < tokens.count && tokens[index].kind == .symbol && tokens[index].text == text
    }

    /// Whole number written with digits only.
    private func digits(_ index: Int) -> Int? {
        guard index >= 0, index < tokens.count, tokens[index].kind == .number,
              tokens[index].text.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        return Int(tokens[index].text)
    }

    /// "Вчора на обід" reads the preposition as part of the time, so it does not end up in a food name.
    private func leadingPreposition(before index: Int, notBefore limit: Int) -> Int {
        var start = index
        if start - 1 >= limit, Self.prepositions.contains(word(start - 1)) { start -= 1 }
        return start
    }

    private static let prepositions: Set<String> = [
        "на", "в", "у", "о", "об", "за", "під", "до", "як", "on", "at", "for", "in", "during", "as", "na", "w", "we",
        "o", "do", "podczas", "przy", "jako", "the",
    ]

    // MARK: Elapsed time

    /// "2 години тому", "an hour ago", "3 dni temu".
    private func ago(at index: Int) -> MomentPiece? {
        if let end = halfHourAgo(at: index) { return MomentPiece(.minutesAgo(30), tokens: index..<end) }
        var next = index
        var count = 1
        if let number = digits(index) {
            count = number
            next += 1
        } else if let number = NumberLexicon.cardinal(tokens, at: index), number.low == number.high {
            count = number.low
            next = number.next
        } else if ["a", "an"].contains(word(index)) {
            next += 1
        }
        guard (0...1000).contains(count), ["тому", "ago", "temu"].contains(word(next + 1)) else { return nil }
        let range = index..<next + 2
        let unit = word(next)
        if ["день", "дні", "днів", "day", "days", "dzien", "dni"].contains(unit) {
            return MomentPiece(.relativeDay(-count), tokens: range)
        }
        if ["тиждень", "тижні", "тижнів", "week", "weeks", "tydzien", "tygodnie", "tygodni"].contains(unit) {
            return MomentPiece(.relativeDay(-7 * count), tokens: range)
        }
        if unit.hasPrefix("годин") || ["hour", "hours"].contains(unit) || unit.hasPrefix("godzin") {
            return MomentPiece(.minutesAgo(count * 60), tokens: range)
        }
        if ["хв", "min", "mins"].contains(unit) || unit.hasPrefix("хвилин") || unit.hasPrefix("minut") {
            return MomentPiece(.minutesAgo(count), tokens: range)
        }
        return nil
    }

    private func halfHourAgo(at index: Int) -> Int? {
        for phrase in ["півгодини тому", "пів години тому", "half an hour ago", "pol godziny temu"] {
            let words = phrase.split(separator: " ")
            if words.enumerated().allSatisfy({ word(index + $0.offset) == $0.element }) { return index + words.count }
        }
        return nil
    }

    // MARK: Clock

    private func clock(at index: Int) -> MomentPiece? {
        if let half = halfHour(at: index) { return half }
        let isIntroduced = ["о", "об", "o", "at"].contains(word(index)) || symbol(index, "@")
        let start = isIntroduced ? index + 1 : index
        guard start < tokens.count else { return nil }

        var hour: Int, minute = 0, next = start + 1, isDigital = false
        if let value = digits(start) {
            hour = value
            if symbol(next, ":"), text.touchesPrevious(next), text.touchesPrevious(next + 1), let second = digits(next + 1),
               tokens[next + 1].text.count == 2 {
                minute = second
                isDigital = true
                next += 2
            } else if symbol(next, "-"), text.touchesPrevious(next), text.touchesPrevious(next + 1),
                      ["й", "ій", "ej", "ма"].contains(word(next + 1)) {
                next += 2  // "о 8-й"
            }
        } else if isIntroduced, tokens[start].kind == .number {
            // "о 14.30": a dot separates minutes only after "at".
            let parts = tokens[start].text.split(whereSeparator: { ".,".contains($0) })
            guard parts.count == 2, parts[1].count == 2, let first = Int(parts[0]), let second = Int(parts[1]) else {
                return nil
            }
            hour = first
            minute = second
            isDigital = true
        } else if isIntroduced, let value = Self.hourWords[word(start)] ?? englishHour(at: start) {
            hour = value
        } else {
            return nil
        }

        let hourWord = word(next)
        let namesHours = hourWord == "год" || hourWord == "godz" || hourWord.hasPrefix("годин") || hourWord == "o'clock"
        if namesHours { next += symbol(next + 1, ".") ? 2 : 1 }
        guard (0...24).contains(hour), (0...59).contains(minute) else { return nil }

        // "2 дня" without "о" or "години" is a number of days.
        if let half = halfOfDay(at: next, hour: hour), isIntroduced || namesHours || word(next) != "дня" {
            guard let time = LocalTime(hour: half.hour, minute: minute) else { return nil }
            // "О 2 ночі" also says it was at night, which matters when the day was named as well.
            return half.isNight
                ? MomentPiece([.clock(time), .dayPart(.night)], tokens: index..<half.next)
                : MomentPiece(.clock(time), tokens: index..<half.next)
        }
        // "2 години" alone is a duration, and "at 200 g" is not a time.
        guard isDigital || isIntroduced, !isAmount(at: next) else { return nil }
        if isDigital || !(1...11).contains(hour) {
            guard let time = LocalTime(hour: hour, minute: minute) else { return nil }
            return MomentPiece(.clock(time), tokens: index..<next)
        }
        return MomentPiece(.twelveHourClock(hour: hour, minute: minute), tokens: index..<next)
    }

    private func englishHour(at index: Int) -> Int? {
        guard word(index - 1) == "at", let number = NumberLexicon.cardinal(tokens, at: index), number.next == index + 1,
              number.low == number.high else { return nil }
        return number.low
    }

    /// "Пів на восьму" and "half past seven" are both 7:30.
    private func halfHour(at index: Int) -> MomentPiece? {
        var start = index
        if ["о", "об", "o", "at", "w"].contains(word(index)) { start += 1 }
        let hour: Int, end: Int
        if word(start) == "пів" || word(start) == "pol", ["на", "do"].contains(word(start + 1)),
           let value = Self.hourWords[word(start + 2)] {
            hour = value == 1 ? 12 : value - 1
            end = start + 3
        } else if word(start) == "half", word(start + 1) == "past",
                  let value = digits(start + 2) ?? NumberLexicon.cardinal(tokens, at: start + 2)?.low, (1...12).contains(value) {
            hour = value
            end = start + 3
        } else {
            return nil
        }
        if let half = halfOfDay(at: end, hour: hour), let time = LocalTime(hour: half.hour, minute: 30) {
            return MomentPiece(.clock(time), tokens: index..<half.next)
        }
        return MomentPiece(.twelveHourClock(hour: hour, minute: 30), tokens: index..<end)
    }

    /// "8 ранку", "9pm", "2 w nocy", "8 in the evening".
    private func halfOfDay(at index: Int, hour: Int) -> (hour: Int, isNight: Bool, next: Int)? {
        var part = word(index)
        var next = index + 1
        if ["am", "pm"].contains(part) {
        } else if ["a", "p"].contains(part), symbol(index + 1, "."), word(index + 2) == "m" {
            part += "m"
            next = symbol(index + 3, ".") ? index + 4 : index + 3
        } else if part == "in", word(index + 1) == "the" {
            part = word(index + 2)
            next = index + 3
        } else if part == "w" || part == "at" {
            part = word(index + 1)
            next = index + 2
        } else if part == "po", word(index + 1).hasPrefix("poludni") {
            part = "pm"
            next = index + 2
        }
        switch part {
        case "am", "ранку", "ранок", "rano", "morning":
            guard (1...12).contains(hour) else { return nil }
            return (part == "am" && hour == 12 ? 0 : hour, false, next)
        case "pm", "дня", "вечора", "вечір", "wieczorem", "evening", "afternoon":
            guard (1...12).contains(hour) else { return hour > 12 && hour < 24 ? (hour, false, next) : nil }
            if part != "pm", hour == 12, part != "дня" { return nil }
            return (hour == 12 ? 12 : hour + 12, false, next)
        case "ночі", "nocy", "night":
            guard (1...12).contains(hour) else { return nil }
            // "11 at night" is late evening, "2 at night" is after midnight.
            return hour >= 9 && hour != 12 ? (hour + 12, false, next) : (hour == 12 ? 0 : hour, true, next)
        default:
            return nil
        }
    }

    private func isAmount(at index: Int) -> Bool {
        MeasureLexicon.match(tokens, at: index) != nil || symbol(index, "%")
            || (index < tokens.count && CurrencyLexicon.isCurrency(tokens[index]))
    }

    private static let hourWords: [String: Int] = {
        let rows = [
            "першій першу pierwszej", "другій другу drugiej", "третій третю trzeciej", "четвертій четверту czwartej",
            "п'ятій п'яту piatej", "шостій шосту szostej", "сьомій сьому siodmej", "восьмій восьму osmej",
            "дев'ятій дев'яту dziewiatej", "десятій десяту dziesiatej", "одинадцятій одинадцяту jedenastej",
            "дванадцятій дванадцяту dwunastej",
        ]
        var table: [String: Int] = [:]
        for (index, row) in rows.enumerated() { for form in row.split(separator: " ") { table[String(form)] = index + 1 } }
        return table
    }()

    // MARK: Dates

    private func date(at index: Int) -> MomentPiece? {
        guard index < tokens.count else { return nil }
        // "December 25", "Dec 25th"
        if let month = Self.months[word(index)], let day = digits(index + 1), (1...31).contains(day), word(index) != "may"
            || tokens[index].isCapitalized {
            var next = index + 2
            if text.touchesPrevious(next), ["th", "st", "nd", "rd"].contains(word(next)) { next += 1 }
            if symbol(next, ","), let year = year(at: next + 1) {
                return MomentPiece(.date(day: day, month: month, year: year), tokens: index..<next + 2)
            }
            guard !isAmount(at: next) else { return nil }
            return MomentPiece(.date(day: day, month: month, year: nil), tokens: index..<next)
        }
        guard tokens[index].kind == .number else { return nil }

        if let day = digits(index) {
            // "2026-12-25"
            if day > 1900, symbol(index + 1, "-"), let month = digits(index + 2), symbol(index + 3, "-"),
               let last = digits(index + 4), LocalDate(year: day, month: month, day: last) != nil {
                return MomentPiece(.date(day: last, month: month, year: day), tokens: index..<index + 5)
            }
            // "25.12.2026"
            if symbol(index + 1, "."), let month = digits(index + 2), symbol(index + 3, "."), let written = digits(index + 4) {
                let year = written < 100 ? 2000 + written : written
                guard LocalDate(year: year, month: month, day: day) != nil else { return nil }
                return MomentPiece(.date(day: day, month: month, year: year), tokens: index..<index + 5)
            }
            // "25 грудня", "25-го грудня", "25th of December"
            var next = index + 1
            if symbol(next, "-"), text.touchesPrevious(next), word(next + 1) == "го" { next += 2 }
            if text.touchesPrevious(next), ["th", "st", "nd", "rd"].contains(word(next)) { next += 1 }
            if word(next) == "of" { next += 1 }
            guard (1...31).contains(day), let month = Self.months[word(next)] else { return nil }
            let year = year(at: next + 1)
            return MomentPiece(.date(day: day, month: month, year: year), tokens: index..<next + (year == nil ? 1 : 2))
        }
        // "25.12" and "25/12". Two digits for the month, and nothing after it that makes it an amount.
        let written = tokens[index].text
        guard let separator = written.first(where: { ".,/".contains($0) }), separator != "," else { return nil }
        let parts = written.split(separator: separator)
        guard parts.count == 2, parts[1].count == 2, parts[0].count <= 2, let day = Int(parts[0]), let month = Int(parts[1]),
              separator == "." || day > 12, LocalDate(year: 2024, month: month, day: day) != nil,
              !isAmount(at: index + 1), index == 0 || !CurrencyLexicon.isCurrency(tokens[index - 1]) else { return nil }
        return MomentPiece(.date(day: day, month: month, year: nil), tokens: index..<index + 1)
    }

    private func year(at index: Int) -> Int? {
        guard let value = digits(index), (2000...2100).contains(value) else { return nil }
        return value
    }

    private static let months: [String: Int] = {
        let rows = [
            "січня january jan stycznia", "лютого february feb lutego", "березня march mar marca",
            "квітня april apr kwietnia", "травня may maja", "червня june jun czerwca", "липня july jul lipca",
            "серпня august aug sierpnia", "вересня september sep sept wrzesnia", "жовтня october oct pazdziernika",
            "листопада november nov listopada", "грудня december dec grudnia",
        ]
        var table: [String: Int] = [:]
        for (index, row) in rows.enumerated() { for form in row.split(separator: " ") { table[String(form)] = index + 1 } }
        return table
    }()

    // MARK: Words and phrases

    private func phrase(at index: Int) -> MomentPiece? {
        func matches(_ words: String) -> Int? {
            let parts = words.split(separator: " ")
            for (offset, part) in parts.enumerated() where word(index + offset) != part { return nil }
            return index + parts.count
        }
        for (words, meanings) in Self.phrases {
            if let end = matches(words) { return MomentPiece(meanings, tokens: index..<end) }
        }
        // "I just ate". "Just one banana" says nothing about when.
        if word(index) == "just", index + 1 < tokens.count, EatingVerbs.isEaten(tokens[index + 1].text) {
            return MomentPiece(.minutesAgo(0), tokens: index..<index + 1)
        }
        // "минулої суботи", "last Monday", "w przyszły poniedziałek"
        if let choice = Self.choice(word(index)), let day = Self.weekday(word(index + 1)) {
            return MomentPiece(.weekday(day, choice), tokens: index..<index + 2)
        }
        return nil
    }

    private static let phrases: [(String, [MomentPiece.Meaning])] = [
        ("the day before yesterday", [.relativeDay(-2)]), ("day before yesterday", [.relativeDay(-2)]),
        ("the day after tomorrow", [.relativeDay(2)]), ("day after tomorrow", [.relativeDay(2)]),
        ("last night", [.relativeDay(-1), .dayPart(.evening)]),
        ("this morning", [.relativeDay(0), .dayPart(.morning)]), ("цього ранку", [.relativeDay(0), .dayPart(.morning)]),
        ("this afternoon", [.relativeDay(0), .dayPart(.afternoon)]),
        ("this evening", [.relativeDay(0), .dayPart(.evening)]), ("цього вечора", [.relativeDay(0), .dayPart(.evening)]),
        ("після обіду", [.dayPart(.afternoon)]), ("по обіді", [.dayPart(.afternoon)]), ("po poludniu", [.dayPart(.afternoon)]),
        ("po obiedzie", [.dayPart(.afternoon)]), ("after lunch", [.dayPart(.afternoon)]),
        ("przed poludniem", [.dayPart(.morning)]),
        ("з ранку", [.dayPart(.morning)]), ("z rana", [.dayPart(.morning)]), ("на ранок", [.dayPart(.morning)]),
        ("na wieczor", [.dayPart(.evening)]), ("на вечір", [.dayPart(.evening)]), ("під вечір", [.dayPart(.evening)]),
        ("на ніч", [.dayPart(.night)]), ("перед сном", [.dayPart(.night)]), ("w nocy", [.dayPart(.night)]),
        ("na noc", [.dayPart(.night)]), ("przed snem", [.dayPart(.night)]), ("at night", [.dayPart(.night)]),
        ("before bed", [.dayPart(.night)]), ("before sleep", [.dayPart(.night)]),
        ("w poludnie", [.clock(.noon)]), ("o polnocy", [.clock(.midnight)]),
        ("тільки що", [.minutesAgo(0)]), ("just now", [.minutesAgo(0)]), ("right now", [.minutesAgo(0)]), ("przed chwila", [.minutesAgo(0)]),
        ("другий сніданок", [.meal(.snack)]), ("другого сніданку", [.meal(.snack)]),
        ("drugie sniadanie", [.meal(.snack)]), ("second breakfast", [.meal(.snack)]),
    ]

    private func word(at index: Int) -> MomentPiece? {
        guard tokens[index].kind == .word else { return nil }
        let word = tokens[index].folded
        let range = index..<index + 1
        if let days = Self.relativeDays[word] { return MomentPiece(.relativeDay(days), tokens: range) }
        if word == "tonight" { return MomentPiece(.relativeDay(0), .dayPart(.evening), tokens: range) }
        if ["щойно", "зараз", "наразі", "now", "wlasnie", "teraz"].contains(word) { return MomentPiece(.minutesAgo(0), tokens: range) }
        if let day = Self.weekday(word) { return MomentPiece(.weekday(day, .unstated), tokens: range) }
        if let part = Self.dayParts[word] { return MomentPiece(.dayPart(part), tokens: range) }
        if ["опівдні", "noon", "midday"].contains(word) { return MomentPiece(.clock(.noon), tokens: range) }
        if ["опівночі", "midnight"].contains(word) { return MomentPiece(.clock(.midnight), tokens: range) }
        if let slot = Self.meals[word] {
            // "Snack bar" and "lunch box" are things, not times.
            if ["bar", "bars", "box"].contains(self.word(index + 1)) { return nil }
            return MomentPiece(.meal(slot), tokens: range)
        }
        return nil
    }

    private static let relativeDays: [String: Int] = [
        "позавчора": -2, "вчора": -1, "учора": -1, "сьогодні": 0, "завтра": 1, "післязавтра": 2, "yesterday": -1,
        "today": 0, "tomorrow": 1, "przedwczoraj": -2, "wczoraj": -1, "dzis": 0, "dzisiaj": 0, "jutro": 1, "pojutrze": 2,
    ]

    private static let dayParts: [String: DayPart] = [
        "зранку": .morning, "вранці": .morning, "уранці": .morning, "ранком": .morning, "рано-вранці": .morning,
        "morning": .morning, "rano": .morning, "вдень": .afternoon, "удень": .afternoon, "afternoon": .afternoon,
        "ввечері": .evening, "увечері": .evening, "вечором": .evening, "надвечір": .evening, "evening": .evening,
        "wieczorem": .evening, "вночі": .night, "уночі": .night, "bedtime": .night,
    ]

    private static func choice(_ word: String) -> MomentPiece.WeekdayChoice? {
        if ["last", "past"].contains(word) || ["минул", "попередн", "zeszl", "ostatni", "poprzedni"].contains(where: word.hasPrefix) {
            return .last
        }
        if word == "next" || ["наступн", "przyszl", "nastepn"].contains(where: word.hasPrefix) { return .next }
        return ["цього", "цієї", "цю", "цей", "this", "tego", "te", "tej", "ten"].contains(word) ? .this : nil
    }

    private static func weekday(_ word: String) -> Weekday? {
        let exact: [String: Weekday] = [
            "пн": .monday, "monday": .monday, "вт": .tuesday, "tuesday": .tuesday, "ср": .wednesday,
            "середа": .wednesday, "середу": .wednesday, "середи": .wednesday, "wednesday": .wednesday,
            "sroda": .wednesday, "srode": .wednesday, "srody": .wednesday, "чт": .thursday, "четвер": .thursday,
            "четверга": .thursday, "thursday": .thursday, "czwartek": .thursday, "czwartku": .thursday, "пт": .friday,
            "friday": .friday, "piatek": .friday, "piatku": .friday, "сб": .saturday, "saturday": .saturday,
            "нд": .sunday, "неділя": .sunday, "неділю": .sunday, "неділі": .sunday, "sunday": .sunday,
        ]
        if let day = exact[word] { return day }
        let stems: [(String, Weekday)] = [
            ("понеділ", .monday), ("poniedzial", .monday), ("вівтор", .tuesday), ("wtor", .tuesday), ("п'ятниц", .friday),
            ("субот", .saturday), ("sobot", .saturday), ("niedziel", .sunday),
        ]
        return stems.first { word.hasPrefix($0.0) }?.1
    }

    private static let meals: [String: MealSlot] = {
        let rows: [(MealSlot, String)] = [
            (.breakfast, """
                сніданок сніданку сніданком сніданки снідав снідала снідали поснідав поснідала поснідали снідаю поснідаю breakfast \
                sniadanie sniadania sniadaniu sniadaniem
                """),
            (.lunch, """
                обід обіду обідом обіді обіди обідав обідала обідали пообідав пообідала пообідали обідаю пообідаю ланч ланчу ланчем \
                lunch obiad obiadu obiadem
                """),
            (.dinner, """
                вечеря вечері вечерю вечерею вечеряв вечеряла вечеряли повечеряв повечеряла повечеряли вечеряю повечеряю dinner \
                supper kolacja kolacje kolacji
                """),
            (.snack, """
                перекус перекусу перекусом перекуси перекусив перекусила перекушу полуденок полуденку підвечірок підвечірку снек \
                снеку snack przekaska przekaske podwieczorek podwieczorku
                """),
        ]
        var table: [String: MealSlot] = [:]
        for (slot, words) in rows { for word in words.split(separator: " ") { table[String(word)] = slot } }
        return table
    }()
}

extension MomentPiece {
    init(_ meanings: [Meaning], tokens: Range<Int>) {
        self.meanings = meanings
        self.tokens = tokens
    }
}

enum CurrencyLexicon {
    static func isCurrency(_ token: TextToken) -> Bool {
        switch token.kind {
        case .symbol: ["₴", "€", "$", "£"].contains(token.text)
        case .word:
            ["грн", "uah", "zl", "pln", "eur", "euro", "євро", "usd", "gbp"].contains(token.folded)
                || token.text.hasPrefix("гривн") || token.text == "гривень" || token.folded.hasPrefix("zlot")
                || token.text.hasPrefix("долар") || token.text.hasPrefix("dollar")
        case .number: false
        }
    }
}
