import Foundation

/// One line of a pasted chat or diary, with the day it was written for.
struct PastLine {
    enum Author: Hashable {
        /// Nothing in the text says who wrote it.
        case unnamed
        /// "Я", "Ви сказали", "You said".
        case person
        case assistant
        case named(String)
    }

    /// As it stood in the text.
    let text: String
    /// What the parsers read: without bullets, sender and time stamp, with the meal from the heading above.
    let content: String
    /// `nil` when the text never says.
    let day: LocalDate?
    /// Time the message was sent.
    let time: LocalTime?
    let author: Author

    /// `day` is the one the person chose for a text without dates.
    static func read(_ text: String, day assumed: LocalDate, now: Date, calendar: ReportingCalendar) -> [PastLine] {
        var lines: [PastLine] = []
        var day: LocalDate?, time: LocalTime?, meal: String?, author = Author.unnamed
        /// Day the last stamped message was sent. "Вчора" as a heading counts from it, or from the chosen day.
        var sent: LocalDate?
        let isMonthFirst = Stamp.isMonthFirst(in: text), today = calendar.localDate(of: now)
        let rows = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var weekdays = DayHeading.days(ofWeekdaysIn: rows.map(withoutMarks), before: min(assumed, today))[...]
        func moments(_ text: String) -> [MomentReading] {
            MomentParser.moments(in: text, now: calendar.instant(on: day ?? assumed, at: .noon), calendar: calendar)
        }
        for shown in rows {
            var content = withoutMarks(shown)
            guard !content.isEmpty else {
                meal = nil
                continue
            }
            if let heading = DayHeading(content) {
                switch heading {
                case .weekday: day = weekdays.popFirst()
                case .relative(let days): day = (sent ?? assumed).adding(days: days)
                case .date(let known): day = known(today)
                }
                (time, meal) = (nil, nil)
                continue
            }
            if let stamp = Stamp(content, isMonthFirst: isMonthFirst) {
                (day, sent) = (stamp.day, stamp.day)
                time = stamp.time
                meal = nil
                content = stamp.rest
                author = stamp.name.map(Self.author) ?? .unnamed
                if let sender = sender(of: content, moments) { (author, content) = (Self.author(sender.name), sender.rest) }
                if content.isEmpty { continue }
            }
            if let speaker = speaker(content) {
                author = speaker.author
                meal = nil
                content = speaker.rest
                if content.isEmpty { continue }
            }
            let found = moments(content)
            let start = found.compactMap { reading in reading.day.map { (day: $0, range: reading.ranges[0]) } }
                .first { $0.range.lowerBound == content.startIndex }
            // "21 грудня" heads what follows. "Вчора" only says something about its own line.
            let isHeading = isOnlyMoment(content, found)
            if let start, isHeading || content[start.range].contains(where: \.isNumber) {
                day = pastYear(of: start.day, in: content, now: now, calendar)
                time = nil
                if isHeading { meal = nil }
            }
            if isHeading {
                if found.contains(where: { $0.slot != nil }) { meal = content.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) }
                continue
            }
            let named = found.contains { $0.slot != nil || $0.time != nil || $0.dayPart != nil }
            lines.append(PastLine(
                text: shown, content: meal.map { named ? content : "\($0): \(content)" } ?? content, day: day, time: time,
                author: author
            ))
        }
        return lines
    }

    // MARK: Parts of a line

    /// Bullets, numbering, quotes and Markdown emphasis.
    private static func withoutMarks(_ line: String) -> String {
        line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            .replacing(/^\s*(?:[-–—•·*>#]+\s+|\d{1,2}[.)]\s+(?=\p{L}))+/, with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    /// "[21.12.2026, 08:15] Name: …", "Name, [21.12.2026 08:15]", "2026-12-21 08:15 …"
    private struct Stamp {
        let name: String?
        let day: LocalDate
        let time: LocalTime
        let rest: String

        init?(_ line: String, isMonthFirst: Bool) {
            guard let match = line.firstMatch(
                of: /^(?:([^\[\]\d]{1,40}),\s*)?\[?(\d{1,2}[.\/]\d{1,2}[.\/]\d{2,4}|\d{4}-\d{2}-\d{2}),?\s+(\d{1,2}):(\d{2})(?::\d{2})?(?:\s?([AaPp])\.?[Mm]\.?)?\]?\s*(?:[-–]\s+)?/
            ), let day = Self.day(String(match.2), isMonthFirst: isMonthFirst), var hour = Int(match.3), let minute = Int(match.4) else { return nil }
            if let half = match.5?.lowercased() {
                guard (1...12).contains(hour) else { return nil }
                hour = hour % 12 + (half == "p" ? 12 : 0)
            }
            guard let time = LocalTime(hour: hour, minute: minute) else { return nil }
            name = match.1.map(String.init)
            self.day = day
            self.time = time
            rest = String(line[match.range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }

        /// "12/3/26, 1:05 PM" is the third of December: only American exports write the month first, and only they add
        /// AM and PM. Without those, a second number above twelve gives it away.
        static func isMonthFirst(in text: String) -> Bool {
            let dates = text.matches(of: /(?:^|[\n\[])(\d{1,2})\/(\d{1,2})\/\d{2,4},?\s+\d{1,2}:\d{2}(?::\d{2})?(\s?[AaPp]\.?[Mm])?/)
            if dates.contains(where: { $0.output.3 != nil }) { return true }
            return dates.contains { (Int($0.output.2) ?? 0) > 12 } && !dates.contains { (Int($0.output.1) ?? 0) > 12 }
        }

        private static func day(_ text: String, isMonthFirst: Bool) -> LocalDate? {
            if let day = LocalDate(iso: text) { return day }
            let parts = text.split { $0 == "." || $0 == "/" }.compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            let isSwapped = isMonthFirst && text.contains("/")
            return LocalDate(
                year: parts[2] < 100 ? 2000 + parts[2] : parts[2], month: parts[isSwapped ? 0 : 1], day: parts[isSwapped ? 1 : 0]
            )
        }
    }

    /// A line that is nothing but a day: "Понеділок", "Вчора:", "25 груд. 2026 р.", "Dec 25".
    private enum DayHeading {
        case weekday(Weekday)
        /// Days from the day the text belongs to.
        case relative(Int)
        /// Without a year it is the last one that has come by the given day.
        case date((LocalDate) -> LocalDate?)

        init?(_ line: String) {
            let words = line.lowercased().filter { !"'’ʼ".contains($0) }.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            guard (1...5).contains(words.count) else { return nil }
            var weekday: Weekday?, relative: Int?, day: Int?, month: Int?, year: Int?
            for word in words {
                if let number = Int(word) {
                    if word.count == 4, year == nil { year = number } else if (1...31).contains(number), day == nil { day = number } else { return nil }
                } else if let found = Self.relatives[word], relative == nil {
                    relative = found
                } else if let found = Self.weekdays[word], weekday == nil {
                    weekday = found
                } else if month == nil, let found = Self.month(word) {
                    month = found
                } else if !["р", "року", "рік", "r", "roku", "of", "the"].contains(word) {
                    return nil
                }
            }
            if let day, let month {
                self = .date { today in
                    let years = year.map { [$0] } ?? [today.year, today.year - 1]
                    return years.compactMap { LocalDate(year: $0, month: month, day: day) }.first { year != nil || $0 <= today }
                }
            } else if day == nil, month == nil, year == nil, let relative {
                self = .relative(relative)
            } else if day == nil, month == nil, year == nil, let weekday {
                self = .weekday(weekday)
            } else {
                return nil
            }
        }

        /// Headings follow each other in time, so the last weekday is the latest one that has come, and every heading
        /// before it lies in the week before the next one.
        static func days(ofWeekdaysIn lines: [String], before limit: LocalDate) -> [LocalDate] {
            var next = limit.adding(days: 1), found: [LocalDate] = []
            for line in lines.reversed() {
                guard case .weekday(let weekday)? = DayHeading(line),
                      let day = (1...7).map({ next.adding(days: -$0) }).first(where: { $0.weekday == weekday }) else { continue }
                found.append(day)
                next = day
            }
            return found.reversed()
        }

        private static let relatives = [
            "сьогодні": 0, "вчора": -1, "учора": -1, "позавчора": -2, "today": 0, "yesterday": -1, "dziś": 0, "dzisiaj": 0, "wczoraj": -1,
        ]

        private static let weekdays: [String: Weekday] = {
            let names = """
                понеділок пн пон monday mon poniedziałek pon
                вівторок вт вів tuesday tue tues wtorek wt
                середа середу ср сер wednesday wed środa śr
                четвер чт чет thursday thu thurs czwartek czw
                пятниця пятницю пт friday fri piątek pt
                субота суботу сб суб saturday sat sobota sob
                неділя неділю нд нед sunday sun niedziela nd ndz
                """
            var found: [String: Weekday] = [:]
            for (index, line) in names.split(separator: "\n").enumerated() {
                for name in line.split(separator: " ") { found[String(name)] = Weekday(rawValue: index + 1) }
            }
            return found
        }()

        /// By its beginning, in the short and the full form.
        private static func month(_ word: String) -> Int? {
            let beginnings = [
                ["січ", "jan", "sty"], ["лют", "feb", "lut"], ["бер", "mar"], ["кві", "apr", "kwi"], ["тра", "may", "maj"],
                ["чер", "jun", "cze"], ["лип", "jul", "lip"], ["сер", "aug", "sie"], ["вер", "sep", "wrz"], ["жов", "oct", "paź", "paz"],
                ["лис", "nov", "lis"], ["гру", "dec", "gru"],
            ]
            let full = Set("""
                січень січня січ лютий лютого лют березень березня берез бер квітень квітня квіт кві травень травня трав тра \
                червень червня черв чер липень липня лип серпень серпня серп вересень вересня верес вер жовтень жовтня жовт жов \
                листопад листопада листоп лист лис грудень грудня груд гру january jan february feb march mar april apr may june jun \
                july jul august aug september sept sep october oct november nov december dec styczeń stycznia sty luty lutego lut \
                marzec marca kwiecień kwietnia kwi maj maja czerwiec czerwca cze lipiec lipca lip sierpień sierpnia sie wrzesień \
                września wrz październik października paź listopad listopada lis grudzień grudnia gru
                """.split(whereSeparator: \.isWhitespace).map(String.init))
            guard full.contains(word) else { return nil }
            return beginnings.firstIndex { names in names.contains(where: word.hasPrefix) }.map { $0 + 1 }
        }
    }

    /// The name in front of a stamped message. "Сніданок: вівсянка" has a meal there, and no sender.
    private static func sender(of line: String, _ moments: (String) -> [MomentReading]) -> (name: String, rest: String)? {
        guard let match = line.firstMatch(of: /^([^:\d]{1,40}):\s+/), moments(String(match.1)).isEmpty else { return nil }
        return (String(match.1), String(line[match.range.upperBound...]))
    }

    /// "ChatGPT said:", "Ви сказали:", "Я: вівсянка". Copying a chat puts such marks before every message.
    private static func speaker(_ line: String) -> (author: Author, rest: String)? {
        guard let match = line.firstMatch(
            of: /^(chatgpt|claude|gemini|assistant|асистент|помічник|you|user|me|ви|я|користувач)(\s+(?:said|сказав|сказала|сказали|каже))?\s*:\s*/
                .ignoresCase()
        ) else { return nil }
        return (author(String(match.1)), String(line[match.range.upperBound...]))
    }

    private static func author(_ name: String) -> Author {
        switch name.trimmingCharacters(in: .whitespaces).lowercased() {
        case "chatgpt", "claude", "gemini", "assistant", "асистент", "помічник": .assistant
        case "you", "user", "me", "ви", "я", "користувач": .person
        default: .named(name.trimmingCharacters(in: .whitespaces))
        }
    }

    private static func isOnlyMoment(_ line: String, _ found: [MomentReading]) -> Bool {
        guard !found.isEmpty else { return false }
        var rest = line
        for range in found.flatMap(\.ranges).sorted(by: { $0.lowerBound > $1.lowerBound }) { rest.removeSubrange(range) }
        return !rest.contains { $0.isLetter || $0.isNumber }
    }

    /// A date without a year is the last one that has come, not the nearest one.
    private static func pastYear(of day: LocalDate, in line: String, now: Date, _ calendar: ReportingCalendar) -> LocalDate {
        guard day > calendar.localDate(of: now), line.firstMatch(of: /\d{4}/) == nil else { return day }
        return LocalDate(year: day.year - 1, month: day.month, day: day.day) ?? day
    }
}
