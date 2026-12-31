/// Finds out what a label says about milk. A missing word proves nothing unless the ingredients were seen.
struct LabelDairyReader {
    private(set) var status = DairyStatus.unknown
    private(set) var evidence: LabelEvidence?

    /// `factLines` belong to nutrition tables: "40 г зі 125 мл молока" describes a serving, not the product.
    init(_ layout: LabelLayout, _ passages: LabelPassages, factLines: Set<Int>) {
        var hasIngredients = false
        /// Strongest statement first. "Lactose-free" does not hide that the product is made of milk: the status says so
        /// itself.
        let order: [DairyStatus] = [.lactoseFree, .explicit, .possible]
        for passage in passages.all {
            // Directions such as "zalać mlekiem" say nothing about the product either.
            let isLoose = passage.topic == .none && factLines.isDisjoint(with: passage.parts.map(\.line))
            guard isLoose || [.ingredients, .mayContain, .contains].contains(passage.topic) else { continue }
            let words = passage.parts.flatMap { layout.lines[$0.line].tokens[$0.tokens] }.filter { $0.kind == .word }.map(\.folded)
            if passage.topic == .ingredients, words.count > passage.introduction + 1 { hasIngredients = true }
            guard let found = Self.statement(words, isPossible: passage.topic == .mayContain) else { continue }
            let current = order.firstIndex(of: status) ?? order.count
            guard let rank = order.firstIndex(of: found.status), rank < current else { continue }
            status = found.status
            let line = passage.parts.first { part in
                layout.lines[part.line].tokens[part.tokens].contains { $0.folded == words[found.index] }
            }
            if let line { evidence = LabelEvidence(imageID: layout.imageID, text: layout.lines[line.line].text.source) }
        }
        if status == .unknown, hasIngredients { status = .notListed }
    }

    private static func statement(_ words: [String], isPossible: Bool) -> (status: DairyStatus, index: Int)? {
        var found: (DairyStatus, Int)?
        for (index, word) in words.enumerated() {
            let previous = index > 0 ? words[index - 1] : "", next = index + 1 < words.count ? words[index + 1] : ""
            let isLactose = word.hasPrefix("laktoz") || word.hasPrefix("лактоз") || word == "lactose"
            // "Bez laktozy", "nie zawiera mleka"
            let isVerb = previous.hasPrefix("zawiera") || ["містить", "contain"].contains(previous)
            let isDenied = negations.contains(previous)
                || (isVerb && index > 1 && ["nie", "не", "not"].contains(words[index - 2]))
            if word.hasPrefix("безлактозн") || word.hasPrefix("bezlaktozow") || word == "lactose-free"
                || (isLactose && (isDenied || next == "free")) { return (.lactoseFree, index) }
            guard isMilk(word), !isDenied, next != "free", !isPlant(previous), !isPlant(next), !isAcid(word, previous, next)
            else { continue }
            found = found ?? (isPossible ? .possible : .explicit, index)
        }
        return found
    }

    private static let negations: Set<String> = ["bez", "без", "no", "non", "without", "from"]

    static func isMilk(_ word: String) -> Bool {
        FoodWords.isDairy(word) || forms.contains { MeasureLexicon.matches(word, $0) }
    }

    private static let forms = [
        "mlek*", "mleczn*", "serwatk*", "kazein*", "laktoz*", "maslo", "masla", "maslem", "maslan*", "sery", "serow", "serowy",
        "молок*", "молочн*", "сироватк*", "казеїн*", "лактоз*", "вершков*", "масло", "масла", "маслом", "сири", "сирів", "сирний",
        "whey", "casein*", "lactose", "butter", "buttermilk", "cheeses", "curd", "ghee", "dairy",
    ]

    /// "Mleko kokosowe", "какао-масло", "peanut butter".
    private static func isPlant(_ word: String) -> Bool {
        [
            "kokos", "migdal", "sojow", "owsian", "ryzow", "orzech", "arachid", "kakaow", "shea", "roslinn", "sezam", "nerkowc",
            "кокос", "мигдал", "соєв", "вівсян", "рисов", "горіхов", "арахіс", "какао", "рослинн", "соняшников", "оливков",
            "пальмов", "ріпаков", "кунжут", "coconut", "almond", "soy", "oat", "rice", "cashew", "hazelnut", "peanut", "cocoa",
            "cacao", "nut", "plant",
        ].contains { word.hasPrefix($0) }
    }

    /// Lactic acid is made without milk.
    private static func isAcid(_ word: String, _ previous: String, _ next: String) -> Bool {
        word.hasPrefix("mlekow") || previous.hasPrefix("kwas") || previous.hasPrefix("кислот") || next.hasPrefix("кислот")
            || word.contains("какао")
    }
}
