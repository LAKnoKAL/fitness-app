import Foundation

/// Compares food names across Ukrainian, Polish and English word endings and small typos.
/// "скляну курку" finds "Скляна курка"; "сібаса" finds "Сібас на грилі".
public enum NameMatcher {
    /// Case endings ordered longest first. Deliberately light: they only have to line up inflected forms.
    private static let endings: [String] = [
        "ього", "ьому", "ями", "ами", "ими", "іми", "ого", "ому", "ьою", "ьої", "ою", "ею", "єю", "ої", "ій", "ий", "им", "ім", "их",
        "іх", "ів", "їв", "ей", "ах", "ях", "ом", "ем", "єм", "ам", "ям", "а", "я", "у", "ю", "і", "ї", "и", "е", "є", "о", "ь", "й",
    ]
    private static let latinEndings: [String] = [
        "ami", "ach", "ego", "emu", "owy", "owa", "owe", "ych", "ies", "ing", "oes", "es", "ed", "ie", "ą", "ę", "y", "i", "a",
        "e", "u", "o", "s",
    ]
    /// Everyday words whose forms no ending lines up, and words that would otherwise share a stem with another one:
    /// cheese is not "raw", egg white is not "white", and a crispbread is no bread.
    private static let irregular: [String: String] = {
        let rows = [
            ("сир", "сир сиру сирові сиром сири сирів сирами сирах"),
            ("сирий", "сирий сирого сирому сирим сира сирої сирій сирою сире сирі сирих сирими"),
            ("сирок", "сирок сирка сирку сирком сирки сирків сирками"),
            ("білок", "білок білка білку білком білки білків білками"), ("białko", "białko białka białku białkiem białek białkami"),
            ("сок", "сік соку соком соки соків"), ("чай", "чай чаю чаєм чаї чаїв"), ("льод", "лід льоду льодом"),
            ("яйц", "яйце яйця яйцю яйцем яєць яйцями"), ("хлібець", "хлібець хлібця хлібцю хлібцем хлібці хлібців хлібцями"),
        ]
        var table: [String: String] = [:]
        for (stem, forms) in rows { for form in forms.split(separator: " ") { table[String(form)] = stem } }
        return table
    }()
    private static let ignored: Set<String> = [
        "з", "із", "зі", "та", "і", "й", "в", "у", "на", "до", "по", "для", "без", "with", "and", "the", "a", "of", "in",
        "z", "ze", "w", "i", "na", "do",
    ]

    /// Sound changes that move inside a stem when a word is inflected (книга/книзі, рис/рису).
    private static let alternations: [(UInt16, UInt16)] = [("ц", "к"), ("з", "г"), ("с", "х"), ("ч", "к"), ("ж", "г"), ("ш", "х")]
        .map { (Array(String($0.0).utf16)[0], Array(String($0.1).utf16)[0]) }

    public static func stem(_ word: String) -> String {
        if let stem = irregular[word] { return stem }
        guard word.unicodeScalars.contains(where: { (0x0400...0x04FF).contains($0.value) }) else { return cut(word, latinEndings) }
        // "Огірок" and "млинець" lose a vowel in every other form: "огірка", "млинця".
        let fleeting = ["ок", "ець", "єць"].first { word.hasSuffix($0) && word.count - $0.count >= 3 }
        var stem = fleeting.map { String(word.dropLast($0.count)) } ?? cut(word, endings)
        // "Курка" and "курці", but not "молоко", where the "к" belongs to the word.
        if fleeting == nil, stem.last == "ц" { stem = stem.dropLast() + "к" }
        if stem.last == "к", stem.count > 3, !"аеиіоуєїюя".contains(stem.dropLast().last ?? "а") { stem.removeLast() }
        return stem
    }

    private static func cut(_ word: String, _ endings: [String]) -> String {
        let ending = endings.first { word.hasSuffix($0) && word.count - $0.count >= 3 }
        return String(word.dropLast(ending?.count ?? 0))
    }

    public static func keywords(_ text: String) -> [String] {
        TextNormalizer.words(text).filter { !ignored.contains($0) && $0.contains(where: \.isLetter) }
    }

    /// 0...1. How much of `query` is covered by `candidate`, with a small preference for a tight match.
    public static func score(_ query: String, against candidate: String) -> Double {
        score(SearchableName(query), against: SearchableName(candidate))
    }

    public static func score(_ query: SearchableName, against candidate: SearchableName) -> Double { fit(query, candidate).score }

    /// How two names go together, beyond the number.
    struct Fit {
        var score = 0.0
        /// A word of the query names the food itself, not what it comes with: "сир" is not "Млинці з сиром".
        var isAboutFood = false
        /// Every word of the query is there, in some form of the same word. "Томат" and "томатний" are two words.
        var hasEveryWord = false
        /// Nothing of the candidate is missing in the query.
        var isWholeName = false
        /// One word was made from the other and is another thing: "sałatka" and "sałata", "йогуртовий" and "йогурт".
        var isDerived = false
    }

    static func fit(_ query: SearchableName, _ candidate: SearchableName) -> Fit {
        let wanted = query.words
        guard !wanted.isEmpty, !candidate.words.isEmpty else { return Fit() }
        var unused = Array(candidate.words.enumerated())
        var fit = Fit(hasEveryWord: true)
        var total = 0.0
        for word in wanted {
            var best = (index: 0, value: 0.0)
            // "Без цукру" is the opposite of "з цукром".
            for index in unused.indices where unused[index].element.isLeftOut == word.isLeftOut {
                let value = similarity(word, unused[index].element)
                if value > best.value { best = (index, value) }
            }
            fit.hasEveryWord = fit.hasEveryWord && best.value >= 0.9
            guard best.value >= 0.7 else { continue }
            total += best.value
            fit.isAboutFood = fit.isAboutFood || unused[best.index].offset < candidate.headCount
            fit.isDerived = fit.isDerived || isDerived(word.stem, unused[best.index].element.stem)
            unused.remove(at: best.index)
        }
        let coverage = total / Double(wanted.count)
        let tightness = Double(min(wanted.count, candidate.words.count)) / Double(max(wanted.count, candidate.words.count))
        fit.score = coverage * (0.85 + 0.15 * tightness)
        fit.isWholeName = unused.isEmpty
        return fit
    }

    /// Best match above `threshold`, or `nil` when nothing fits or two candidates fit equally well.
    public static func best<T>(
        _ query: String, in candidates: [T], threshold: Double = 0.6, names: (T) -> [String]
    ) -> T? {
        let ranked = ranked(query, in: candidates, threshold: threshold) { names($0).map(SearchableName.init) }
        guard let first = ranked.first else { return nil }
        if ranked.count > 1, first.score - ranked[1].score < 0.02 { return nil }
        return first.value
    }

    /// Every candidate above the threshold, best first. Use this to ask "which one?".
    public static func matches<T>(
        _ query: String, in candidates: [T], threshold: Double = 0.6, names: (T) -> [String]
    ) -> [T] {
        ranked(query, in: candidates, threshold: threshold) { names($0).map(SearchableName.init) }.map(\.value)
    }

    /// Candidates that fit equally well keep their order.
    static func ranked<T>(
        _ query: String, in candidates: [T], threshold: Double, names: (T) -> [SearchableName]
    ) -> [(value: T, score: Double)] {
        let query = SearchableName(query)
        return candidates.map { candidate in
            (candidate, names(candidate).map { score(query, against: $0) }.max() ?? 0)
        }.filter { $0.1 >= threshold }.sorted { $0.1 > $1.1 }
    }

    /// 0...1 for two single words.
    static func similarity(_ a: String, _ b: String) -> Double {
        similarity(SearchableName.Word(a), SearchableName.Word(b))
    }

    /// Letters to insert, drop or replace to get from one word to the other.
    static func distance(_ a: String, _ b: String) -> Int { editDistance(Array(a.utf16), Array(b.utf16)) }

    private static func similarity(_ a: SearchableName.Word, _ b: SearchableName.Word) -> Double {
        if a.text == b.text { return 1 }
        let x = a.stem, y = b.stem
        if x == y { return 0.97 }
        let shorter = min(x.count, y.count), longer = max(x.count, y.count)
        guard shorter >= 3 else { return 0 }
        if shorter == longer, x.dropLast() == y.dropLast(), isAlternation(x[longer - 1], y[longer - 1]) { return 0.92 }
        guard shorter >= 4 else { return 0 }
        // "Йогурт" and "йогуртовий" belong together. "Торт" and "тортилья" do not.
        if Double(shorter) / Double(longer) >= 0.74, x.starts(with: y) || y.starts(with: x) { return 0.85 }
        let allowed = shorter >= 7 ? 2 : 1
        guard longer - shorter <= allowed else { return 0 }
        // One letter makes another word of a short one: "калина" and "малина", "млин" and "малин", "горох" and "горіх".
        guard shorter >= 7 || (shorter >= 5 && x.first == y.first) else { return 0 }
        let distance = editDistance(x, y)
        guard distance <= allowed else { return 0 }
        return 1 - Double(distance) / Double(longer) - (shorter == 5 ? 0.05 : 0)
    }

    /// "Banana" and "banan" only differ in an ending. A consonant belongs to a suffix.
    private static func isDerived(_ a: [UInt16], _ b: [UInt16]) -> Bool {
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        return long.starts(with: short) && long.dropFirst(short.count).contains { !vowels.contains($0) }
    }

    private static let vowels = Set("аеиіоуєїюяьaeiouy".utf16)

    private static func isAlternation(_ a: UInt16, _ b: UInt16) -> Bool {
        alternations.contains { ($0.0 == a && $0.1 == b) || ($0.0 == b && $0.1 == a) }
    }

    private static func editDistance(_ a: [UInt16], _ b: [UInt16]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return row[b.count]
    }
}

/// A name cut into comparable words once, so a long list can be searched while someone types.
public struct SearchableName: Sendable, Hashable {
    struct Word: Sendable, Hashable {
        let text: [UInt16]
        let stem: [UInt16]
        /// "Без цукру", "no sugar": the food is without it.
        var isLeftOut = false

        init(_ word: String) {
            text = Array(word.utf16)
            // "Сибас" and "сібас", "шпинат" and "шпінат" are the same fish and the same leaves.
            stem = Array(NameMatcher.stem(word).replacingOccurrences(of: "и", with: "і").utf16)
        }
    }

    let words: [Word]
    /// How many words, from the first, name the food itself: one in "Риба в томатному соусі", three in "Куряча грудка
    /// запечена, без шкіри".
    let headCount: Int

    public init(_ name: String) {
        var words: [Word] = [], head: Int?
        for part in name.split(whereSeparator: { ",(;".contains($0) }) {
            if !words.isEmpty { head = head ?? words.count }
            let spoken = TextNormalizer.words(String(part)), leftOut = Self.leftOut(in: spoken)
            let kept = Set(NameMatcher.keywords(String(part)))
            for (index, word) in spoken.enumerated() {
                if !words.isEmpty, FoodWords.accompanying.contains(word) { head = head ?? words.count }
                guard kept.contains(word), !FoodWords.without.contains(word) else { continue }
                var entry = Word(word)
                entry.isLeftOut = leftOut.contains(index)
                words.append(entry)
            }
        }
        self.words = words
        headCount = head ?? words.count
    }

    /// Positions of what is not in the food: "без молока і цукру", "without added sugar".
    static func leftOut(in words: [String]) -> Set<Int> {
        var found: Set<Int> = []
        for start in words.indices where FoodWords.without.contains(words[start]) {
            var index = start + 1
            while index < words.count, !FoodWords.accompanying.contains(words[index]) {
                found.insert(index)
                if !FoodWords.isGenitiveAdjective(words[index]) {
                    guard index + 2 < words.count, FoodWords.listing.contains(words[index + 1]) else { break }
                    index += 1
                }
                index += 1
            }
        }
        return found
    }
}
