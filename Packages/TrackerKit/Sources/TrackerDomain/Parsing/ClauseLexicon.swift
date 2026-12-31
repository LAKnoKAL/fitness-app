enum VerbTense: Sendable, Hashable { case past, future }

/// Forms of eating, drinking and being that a diary note uses. The tense says whether "в понеділок" was or will be.
/// Verbs such as "забрав" (took away) are left out on purpose: they do not say that anything was eaten.
enum EatingVerbs {
    static func tense(_ word: String) -> VerbTense? { tenses[word] }

    /// In any form. The present says nothing about when: "їм о сьомій" may be a plan.
    static func contains(_ word: String) -> Bool { tenses[word] != nil || present.contains(word) }

    /// "З'їв", "had", but not "було", which may be about anything.
    static func isEaten(_ word: String) -> Bool { tense(word) == .past && !being.contains(word) }
    /// The same in any tense: "з'їм половину".
    static func isEating(_ word: String) -> Bool { contains(word) && !being.contains(word) }

    private static let being: Set<String> = [
        "був", "була", "було", "були", "буду", "буде", "will", "was", "were", "był", "była", "było", "były", "będę", "będzie",
    ]
    private static let present = Set("""
        їм їмо їсть п'ю п'ємо снідаю обідаю вечеряю перекушую жую eating drinking having eat jem jemy piję pijemy
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let tenses: [String: VerbTense] = {
        let past = """
            їв їла їли з'їв з'їла з'їли поїв поїла поїли доїв доїла доїли пив пила пили випив випила випили допив допила \
            попив попила снідав снідала снідали поснідав поснідала поснідали обідав обідала обідали пообідав пообідала \
            пообідали вечеряв вечеряла вечеряли повечеряв повечеряла повечеряли перекусив перекусила куштував \
            скуштував скуштувала спробував спробувала був була було були ate had drank finished was were eaten drunk \
            consumed snacked з'їдено випито спожив спожила jadłem jadłam zjadłem zjadłam zjadł zjadła zjedliśmy piłem piłam wypiłem \
            wypiłam wypił wypiła dopiłem dopiłam dojadłem dojadłam był była było były miałem miałam
            """
        let future = """
            їстиму з'їм з'їмо поїм доїм питиму вип'ю вип'ємо доп'ю поснідаю пообідаю повечеряю перекушу буду буде будемо \
            планую збираюся збираюсь хочу will i'll gonna plan planning zjem zjemy wypiję dopiję będę będzie planuję chcę
            """
        var table: [String: VerbTense] = [:]
        for word in past.split(whereSeparator: \.isWhitespace) { table[String(word)] = .past }
        for word in future.split(whereSeparator: \.isWhitespace) { table[String(word)] = .future }
        return table
    }()
}

/// Cuts a note into parts that each talk about one thing.
enum ClauseSplitter {
    private static let breakingSymbols: Set<String> = [",", ";", "\n", "\r\n", "!", "?", "+", "•", "·"]
    private static let conjunctions: Set<String> = [
        "і", "й", "та", "а", "але", "потім", "плюс", "and", "but", "then", "plus", "i", "oraz", "ale", "potem",
    ]
    /// Words that are followed by a dot without ending a sentence.
    private static let abbreviations: Set<String> = [
        "ст", "ч", "л", "шт", "уп", "гр", "г", "мл", "кг", "год", "хв", "грн", "ок", "szt", "opak", "ok", "godz", "min",
        "tbsp", "tsp", "oz", "lb", "lbs", "pc", "pcs", "wt", "p", "a", "m", "т", "в",
    ]

    /// Token ranges between breaks. A break inside one of `keeping` does not count.
    static func clauses(of tokens: [TextToken], keeping: [Range<Int>] = []) -> [Range<Int>] {
        var clauses: [Range<Int>] = []
        var start = 0
        for index in tokens.indices where isBreak(tokens, at: index) && !keeping.contains(where: { $0.contains(index) }) {
            if index > start { clauses.append(start..<index) }
            start = index + 1
        }
        if start < tokens.count { clauses.append(start..<tokens.count) }
        return clauses
    }

    static func isBreak(_ tokens: [TextToken], at index: Int) -> Bool {
        let token = tokens[index]
        if token.kind == .word { return conjunctions.contains(token.text) }
        guard token.kind == .symbol else { return false }
        if token.text == "." {
            guard index > 0, index + 1 < tokens.count else { return true }
            return !abbreviations.contains(tokens[index - 1].text) || tokens[index + 1].isCapitalized
        }
        // "Бутерброд: хліб 30 г" names the parts after a heading. In "упаковка: 500 г" the number belongs to the word before.
        if token.text == ":" { return index > 0 && index + 1 < tokens.count && tokens[index - 1].kind == .word && tokens[index + 1].kind == .word }
        return breakingSymbols.contains(token.text)
    }
}
