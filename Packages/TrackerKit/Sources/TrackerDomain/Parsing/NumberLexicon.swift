/// Number and fraction words in Ukrainian, English and Polish, with the endings they take in a sentence.
enum NumberLexicon {
    /// Whole numbers read from consecutive words. "Двадцять п'ять" must be 25: reading only the last word would
    /// silently turn it into 5.
    static func cardinal(_ tokens: [TextToken], at start: Int) -> (low: Int, high: Int, next: Int)? {
        guard start < tokens.count, tokens[start].kind == .word else { return nil }
        // "два-три" is a range, "twenty-five" is one number.
        let parts = tokens[start].text.split(separator: "-").map(String.init)
        if parts.count == 2, let first = cardinals[parts[0]], let second = cardinals[parts[1]], first < second,
           first < 20 {
            return (first, second, start + 1)
        }

        var total = 0, current = 0, index = start
        var limit = 1000  // the next word must be smaller than this to belong to the same number
        while index < tokens.count, tokens[index].kind == .word {
            let word = tokens[index].text
            if word == "hundred" || word == "hundreds" {
                guard limit == 1000 || (1...9).contains(current) else { break }
                current = max(current, 1) * 100
                limit = 100
            } else if thousands.contains(word) {
                total += max(current, 1) * 1000
                current = 0
                limit = 1000
            } else if word == "and", limit == 100, index + 1 < tokens.count, let next = value(of: tokens[index + 1].text),
                      next < 100 {
                index += 1
                continue
            } else if let next = value(of: word), next < limit {
                current += next
                limit = next < 20 ? 1 : next < 100 ? 10 : 100
            } else {
                break
            }
            index += 1
        }
        return index > start ? (total + current, total + current, index) : nil
    }

    private static func value(of word: String) -> Int? {
        if let value = cardinals[word] { return value }
        let parts = word.split(separator: "-").compactMap { cardinals[String($0)] }
        return parts.count == 2 && parts[0] >= 20 && parts[0] % 10 == 0 && parts[1] < 10 ? parts[0] + parts[1] : nil
    }

    /// "Половина", "третину", "чверть", "half". Used alone or after a number: "дві третини".
    static func part(_ word: String) -> Rational? { parts[word] }

    /// Ordinals that are fractions only after a number: "одна третя", "dwie trzecie".
    static func partAfterNumber(_ word: String) -> Rational? { parts[word] ?? ordinalParts[word] }

    static let oneAndHalf: Set<String> = ["півтора", "півтори", "półtora", "półtorej", "poltora", "poltorej"]

    private static let thousands: Set<String> = [
        "тисяча", "тисячу", "тисячі", "тисяч", "thousand", "tysiąc", "tysiące", "tysięcy",
    ]

    private static func table<Value>(_ rows: [(Value, String)]) -> [String: Value] {
        var result: [String: Value] = [:]
        for (value, words) in rows { for word in words.split(separator: " ") { result[String(word)] = value } }
        return result
    }

    private static let cardinals: [String: Int] = table([
        (1, "один одна одне одну одного одної однієї одному одній одним однією одною one jeden jedna jedno jedną jednego jednej"),
        (2, "два дві двох двом двома two dwa dwie dwóch dwoch dwoma dwiema"),
        (3, "три трьох трьом трьома three trzy trzech trzema"),
        (4, "чотири чотирьох чотирьом чотирма four cztery czterech czterema"),
        (5, "п'ять п'яти п'ятьох п'ятьма five pięć pięciu"),
        (6, "шість шести шістьох шістьма six sześć szesc sześciu"),
        (7, "сім семи сімох сімома seven siedem siedmiu"),
        (8, "вісім восьми вісьмох eight osiem ośmiu"),
        (9, "дев'ять дев'яти nine dziewięć dziewiec dziewięciu"),
        (10, "десять десяти ten dziesięć dziesiec dziesięciu"),
        (11, "одинадцять одинадцяти eleven jedenaście jedenascie"),
        (12, "дванадцять дванадцяти twelve dwanaście dwanascie"),
        (13, "тринадцять thirteen trzynaście"), (14, "чотирнадцять fourteen czternaście"),
        (15, "п'ятнадцять fifteen piętnaście"), (16, "шістнадцять sixteen szesnaście"),
        (17, "сімнадцять seventeen siedemnaście"), (18, "вісімнадцять eighteen osiemnaście"),
        (19, "дев'ятнадцять nineteen dziewiętnaście"), (20, "двадцять двадцяти twenty dwadzieścia"),
        (30, "тридцять тридцяти thirty trzydzieści"), (40, "сорок сорока forty czterdzieści"),
        (50, "п'ятдесят п'ятдесяти fifty pięćdziesiąt"), (60, "шістдесят шістдесяти sixty sześćdziesiąt"),
        (70, "сімдесят сімдесяти seventy siedemdziesiąt"), (80, "вісімдесят вісімдесяти eighty osiemdziesiąt"),
        (90, "дев'яносто ninety dziewięćdziesiąt"), (100, "сто ста sto stu"), (200, "двісті dwieście"),
        (300, "триста trzysta"), (400, "чотириста czterysta"), (500, "п'ятсот pięćset"), (600, "шістсот sześćset"),
        (700, "сімсот siedemset"), (800, "вісімсот osiemset"), (900, "дев'ятсот dziewięćset"),
    ])

    private static let parts: [String: Rational] = table([
        (Rational(1, 2), """
            половина половину половини половиною половинка половинку половинки половинок пів half halves pół pol połowa \
            połowę połowy polowa polowe polowy połówka połówkę połówki
            """),
        (Rational(1, 3), "третина третину третини третиною третинка третинку third thirds"),
        (Rational(1, 4), "чверть чверті чвертю чвертей чвертка чвертку чвертки quarter quarters ćwierć cwierc ćwiartka ćwiartkę ćwiartki cwiartka"),
    ])

    private static let ordinalParts: [String: Rational] = table([
        (Rational(1, 3), "третя третю третіх trzecia trzecią trzecie trzecich"),
        (Rational(1, 4), "четверта четверту четвертих fourth fourths czwarta czwartą czwarte czwartych"),
    ])
}
