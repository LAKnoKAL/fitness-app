import Foundation

/// Numbers in a short text, sorted by what they stand for. Used to check what an assistant claims against
/// the words it was given. Understands Ukrainian, English and Polish.
struct TextAmounts {
    /// Grams and millilitres. "0,5 кг" is 500.
    private(set) var weights: Set<Rational> = []
    private(set) var prices: Set<Rational> = []
    /// Every number, digits first and then words.
    private(set) var numbers: [Rational] = []
    private(set) var fractions: Set<Rational> = []
    /// The text says that all of something was eaten.
    private(set) var saysWhole = false
    /// The text says something about how much, if only "трохи". Without this no part of anything was stated.
    private(set) var isAboutAmount = false

    init(_ text: String) {
        let normalized = TextNormalizer.normalize(text)
        let characters = Array(normalized)
        for number in NumberScanner.scan(normalized) {
            let next = Self.word(after: number.range.upperBound, in: characters)
            // "60% порції" is a fraction, and the 0,2 of "молоко 0,2%" is not an amount.
            if next == "%" {
                fractions.insert(number.value / 100)
                continue
            }
            numbers.append(number.value)
            if let scale = Self.weightUnits[next] {
                weights.insert(number.value * scale)
            } else if Self.currencies.contains(next)
                        || Self.currencies.contains(Self.word(before: number.range.lowerBound, in: characters)) {
                prices.insert(number.value)
            } else {
                // Only a bare 0,5 can mean half. "0,5 кг" is a weight.
                fractions.insert(number.value)
            }
        }
        let words = TextNormalizer.words(text)
        for (index, word) in words.enumerated() {
            let previous = index > 0 ? words[index - 1] : ""
            if let value = Self.numberWords[word] { numbers.append(value) }
            if let parts = Self.denominators[word] {
                // "Дві третини", "2 третини", or just "третина".
                let count = Self.numberWords[previous] ?? Rational(canonical: previous) ?? 1
                fractions.insert((count.isWhole ? count : 1) / parts)
            }
            if Self.wholeWords.contains(word) {
                isAboutAmount = true
                if !Self.wordsBeforeNotWhole.contains(previous) { saysWhole = true }
            }
            if Self.vagueStems.contains(where: word.hasPrefix) { isAboutAmount = true }
        }
        fractions = fractions.filter { $0.isPositive && $0 < 1 }
        if !numbers.isEmpty || !fractions.isEmpty { isAboutAmount = true }
    }

    func mentions(_ value: Rational) -> Bool {
        numbers.contains(value) || weights.contains(value) || fractions.contains(value)
    }

    /// Models write two thirds as 0.6667 or 0.67. Half a unit in the second decimal covers both.
    private static let rounding: Rational = "0.005"

    /// The exact fraction the text names, when `decimal` is a rounded reading of it: "дві третини", "2/3", or
    /// both numbers as in "2 з 3" and "2 млинці, по 3 в упаковці". Otherwise `nil`, because 0.6667 alone does
    /// not prove that anyone said two thirds.
    func exactFraction(near decimal: Rational) -> Rational? {
        var candidates = fractions
        // Nobody names more numbers than this in one sentence, and the pairs grow quickly.
        let named = numbers.prefix(24)
        for whole in named {
            for part in named where part.isPositive && part < whole { candidates.insert(part / whole) }
        }
        return candidates
            .filter { ($0 - decimal).magnitude <= Self.rounding }
            .min { (($0 - decimal).magnitude, $0) < (($1 - decimal).magnitude, $1) }
    }

    // MARK: Neighbours of a number

    private static func word(after index: Int, in characters: [Character]) -> String {
        guard let start = characters[index...].firstIndex(where: { $0 != " " }) else { return "" }
        guard characters[start].isLetter else { return String(characters[start]) }
        return String(characters[start...].prefix(while: \.isLetter))
    }

    /// Empty when the word belongs to an earlier number, as "₴" does in "245 ₴ 350".
    private static func word(before index: Int, in characters: [Character]) -> String {
        guard let end = characters[..<index].lastIndex(where: { $0 != " " }) else { return "" }
        let word = characters[end].isLetter
            ? characters[...end].reversed().prefix(while: \.isLetter).reversed() : [characters[end]]
        let earlier = characters[..<(end + 1 - word.count)].last { $0 != " " }
        return earlier?.isNumber == true ? "" : String(word)
    }

    // MARK: Words

    private static let weightUnits: [String: Rational] = [
        "г": 1, "гр": 1, "грам": 1, "грами": 1, "грамів": 1, "мл": 1, "кг": 1000, "л": 1000,
        "g": 1, "gr": 1, "gram": 1, "grams": 1, "gramy": 1, "gramów": 1, "ml": 1, "kg": 1000, "l": 1000,
    ]

    private static let currencies: Set<String> = [
        "₴", "грн", "гривень", "гривні", "uah", "zł", "zl", "pln", "€", "eur", "$", "usd", "£", "gbp",
    ]

    private static let numberWords: [String: Rational] = [
        "один": 1, "одна": 1, "одну": 1, "одне": 1, "два": 2, "дві": 2, "двох": 2, "три": 3, "трьох": 3,
        "чотири": 4, "чотирьох": 4, "п'ять": 5, "п'яти": 5, "шість": 6, "шести": 6, "вісім": 8, "восьми": 8,
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "eight": 8,
        "jeden": 1, "jedna": 1, "jedną": 1, "dwa": 2, "dwie": 2, "dwóch": 2, "trzy": 3, "trzech": 3,
        "cztery": 4, "czterech": 4, "pięć": 5, "pięciu": 5, "sześć": 6, "sześciu": 6, "osiem": 8, "ośmiu": 8,
    ]

    private static let denominators: [String: Rational] = [
        "половина": 2, "половину": 2, "половини": 2, "половинку": 2, "пів": 2, "half": 2, "halves": 2,
        "połowa": 2, "połowę": 2, "połowy": 2, "pół": 2,
        "третина": 3, "третину": 3, "третини": 3, "third": 3, "thirds": 3, "trzecia": 3, "trzecią": 3, "trzecie": 3,
        "чверть": 4, "чверті": 4, "quarter": 4, "quarters": 4, "ćwierć": 4, "ćwiartka": 4, "ćwiartkę": 4, "czwarte": 4,
    ]

    private static let wholeWords: Set<String> = [
        "весь", "вся", "всю", "все", "увесь", "уся", "усю", "усе", "цілий", "ціла", "цілу", "ціле", "повністю",
        "whole", "entire", "all", "cały", "cała", "całą", "całe", "wszystko",
    ]

    private static let vagueStems = [
        "більш", "менш", "трох", "трош", "частин", "решт", "шмат", "кусоч", "кільк", "декільк",
        "most", "some", "part", "bit", "rest", "less", "more", "few", "little", "leftover",
        "większ", "mniej", "więcej", "troch", "częś", "reszt", "kawał", "kilka",
    ]

    /// "Не все" and "майже все" are less than all, and "це все" only closes a list.
    private static let wordsBeforeNotWhole: Set<String> = [
        "не", "майже", "це", "ось", "not", "almost", "nearly", "that's", "is", "nie", "prawie", "to",
    ]
}
