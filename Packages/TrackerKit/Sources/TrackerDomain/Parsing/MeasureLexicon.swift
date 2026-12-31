/// Unit words in Ukrainian, English and Polish. Shared by typed text and labels.
struct MeasureWord: Sendable, Hashable {
    let unit: MeasureUnit
    /// One of the written unit is this many `unit`.
    let factor: Rational
    /// Other units the same word can mean: a "ложка" may be a tablespoon or a teaspoon.
    var alternatives: [MeasureUnit] = []
    /// A form that means exactly one without a number: "скибка", "порцію".
    var isSingular = false
    /// "Упаковку" is something that was eaten, "упаковка" may only describe the pack.
    var isObject = false
    /// A glass, a cup or a plate. Its size is never assumed, so it can only multiply a stated amount.
    var isVessel = false
    /// Number of tokens the unit was written with.
    var length = 1

    var isWeightOrVolume: Bool { unit == .gram || unit == .milliliter }
    var isSpoon: Bool { unit.needsCalibration }
}

enum MeasureLexicon {
    /// One avoirdupois ounce is exactly this many grams.
    static let gramsPerOunce: Rational = "28.349523125"

    private struct Entry {
        let unit: MeasureUnit
        let factor: Rational
        /// Whole words, or beginnings when they end with "*". Polish is written without diacritics.
        let forms: [String]
        var isVessel = false
    }

    private static let entries: [Entry] = [
        Entry(unit: .gram, factor: 1, forms: ["г", "гр", "грам*", "g", "gr", "gram*"]),
        Entry(unit: .gram, factor: 10, forms: ["dag", "dkg", "deko", "deka"]),
        Entry(unit: .gram, factor: 1000, forms: ["кг", "кіло", "кіла", "кілограм*", "kg", "kilo", "kilos", "kilogram*"]),
        Entry(unit: .gram, factor: gramsPerOunce, forms: ["oz", "ounce", "ounces", "унці*"]),
        Entry(unit: .gram, factor: gramsPerOunce * 16, forms: ["lb", "lbs", "pound", "pounds"]),
        Entry(unit: .milliliter, factor: 1, forms: ["мл", "мілілітр*", "ml", "millilit*", "mililitr*"]),
        Entry(unit: .milliliter, factor: 10, forms: ["cl"]),
        Entry(unit: .milliliter, factor: 100, forms: ["dl"]),
        Entry(unit: .milliliter, factor: 1000, forms: ["л", "літр*", "l", "liter", "liters", "litre", "litres", "litr*"]),
        Entry(unit: .piece, factor: 1, forms: [
            "шт", "штук*", "штучк*", "шматок", "шматк*", "шматоч*", "шмат", "кусок", "куски", "кусочк*", "szt", "sztuk*",
            "sztuce", "kawalek", "kawalk*", "kawalecz*", "piece", "pieces", "pc", "pcs", "квадратик*", "дольк*", "дольок", "часточк*",
            "часточок", "square", "squares", "segment", "segments", "wedge", "wedges",
        ]),
        Entry(unit: .slice, factor: 1, forms: [
            "скибк*", "скибц*", "скибок", "скиб", "скибоч*", "слайс*", "kromk*", "kromek", "kromce", "plaster*", "plastr*",
            "slice", "slices",
        ]),
        Entry(unit: .serving, factor: 1, forms: ["порці*", "porcj*", "serving", "servings", "portion", "portions"]),
        Entry(unit: .package, factor: 1, forms: [
            "упаковк*", "упаковц*", "упаковок", "уп", "пачк*", "пачц*", "пачок", "пачечк*", "банка", "банки", "банку", "банці", "банкою",
            "банок", "баночк*", "баночок", "пляшк*", "пляшц*", "пляшок", "пляшечк*", "пакет", "пакета", "пакету", "пакеті",
            "пакети", "пакетів", "пакетом", "пакетик*", "коробк*", "коробц*", "коробок", "коробочк*", "плитка", "плитки",
            "плитку", "плитці", "плиток", "opakowan*", "opak", "tabliczk*", "tabliczek", "tabliczce", "paczk*", "paczek",
            "paczce", "puszk*", "puszek", "puszce", "butelk*", "butelek", "butelce", "pudelk*", "pudelek", "sloik*",
            "torebk*", "torebek", "torebce", "pack", "packs", "package", "packages", "packet", "packets", "tin", "tins", "cans", "bottle",
            "bottles", "box", "boxes", "jar", "jars", "carton", "cartons", "container", "containers", "bag", "bags",
        ]),
        Entry(unit: .serving, factor: 1, forms: [
            "склянк*", "склянц*", "склянок", "скляночк*", "стакан", "стакана", "стакану", "стакани", "стаканів", "чашк*",
            "чашц*", "чашок", "чашечк*", "кухоль", "кухля", "кухлі", "горнятк*", "келих", "келиха", "келихи", "келихів",
            "тарілк*", "тарілц*", "тарілок", "тарілочк*", "миска", "миски", "миску", "мисці", "мисок", "мисочк*", "піала",
            "піали", "піалу", "жменя", "жменю", "жмені", "жменька", "жменьку", "szklank*", "szklanek", "szklance",
            "filizank*", "filizanek", "filizance", "kubek", "kubka", "kubki", "miska", "miski", "miske", "misce", "misek",
            "miseczk*", "talerz", "talerza", "talerze", "talerzy",
            "kieliszek", "kieliszki", "garsc", "garsci", "glass", "glasses", "cup", "cups", "mug", "mugs", "bowl",
            "bowls", "plate", "plates", "handful", "handfuls", "pint", "pints", "kufel", "kufla", "kufle",
        ], isVessel: true),
    ]

    private static let wholeWords: [String: Entry] = entries.reduce(into: [:]) { table, entry in
        for form in entry.forms where !form.hasSuffix("*") { table[form] = entry }
    }
    private static let beginnings: [(String, Entry)] = entries.flatMap { entry in
        entry.forms.filter { $0.hasSuffix("*") }.map { (String($0.dropLast()), entry) }
    }

    /// Without a number these mean one. Checked against the written form: folded "porcje" could be "portions".
    private static let singular: Set<String> = [
        "кілограм", "кіло", "kilogram", "kilo", "kg", "літр", "litr", "liter", "litre", "pound", "ounce",
        "штука", "штучка", "шматок", "шматочок", "кусок", "sztuka", "kawałek", "kawalek", "kawałeczek", "piece",
        "скибка", "скибочка", "слайс", "kromka", "plaster", "plasterek", "slice",
        "порція", "porcja", "serving", "portion",
        "упаковка", "пачка", "пачечка", "банка", "баночка", "пляшка", "пляшечка", "пакет", "пакетик", "коробка",
        "коробочка", "плитка", "tabliczka", "opakowanie", "paczka", "puszka", "butelka", "pudełko", "pudelko", "słoik",
        "sloik", "torebka", "pack", "package", "packet", "tin", "can", "bottle", "box", "jar", "carton", "container", "bag",
        "склянка", "склянку", "стакан", "чашка", "чашку", "чашечка", "чашечку", "кухоль", "горнятко", "келих",
        "тарілка", "тарілку", "тарілочка", "тарілочку", "миска", "миску", "мисочка", "мисочку", "піала", "піалу",
        "жменя", "жменю", "жменька", "жменьку", "szklanka", "szklankę", "filiżanka", "filiżankę", "kubek", "miska",
        "miskę", "miseczka", "miseczkę", "talerz", "kieliszek", "garść", "glass", "cup", "mug", "bowl", "plate", "pint", "kufel",
        "handful", "ложка", "ложечка", "мірка", "скуп", "łyżka", "lyzka", "łyżeczka", "lyzeczka", "miarka",
        "spoon", "spoonful", "scoop", "tablespoon", "teaspoon", "tbsp", "tsp",
    ]
    private static let object: Set<String> = [
        "штуку", "штучку", "sztukę", "скибку", "скибочку", "kromkę", "порцію", "porcję",
        "упаковку", "пачку", "пачечку", "банку", "баночку", "пляшку", "пляшечку", "коробку", "коробочку",
        "плитку", "tabliczkę", "paczkę", "puszkę", "butelkę", "torebkę", "ложку", "ложечку", "мірку", "łyżkę", "łyżeczkę",
        "miarkę",
    ]

    /// The unit written at `index`, including units of several words such as "ст. л." or "мірна ложка".
    static func match(_ tokens: [TextToken], at index: Int) -> MeasureWord? {
        guard index < tokens.count, tokens[index].kind == .word else { return nil }
        if let spoon = spoon(tokens, at: index) { return spoon }
        if tokens[index].text == "can" { return can(tokens, at: index) }
        // A fluid ounce is a volume whose size depends on the country.
        if index > 0, tokens[index].folded.hasPrefix("oz") || tokens[index].text.hasPrefix("ounce"),
           ["fl", "fluid"].contains(tokens[index - 1].text) || (tokens[index - 1].text == "." && index > 1
               && tokens[index - 2].text == "fl") { return nil }
        return match(word: tokens[index].text)
    }

    /// A unit written as one word, without looking at its neighbours.
    static func match(word: String) -> MeasureWord? {
        let folded = TextNormalizer.foldLatin(word)
        guard let entry = wholeWords[folded] ?? beginnings.first(where: { folded.hasPrefix($0.0) })?.1 else { return nil }
        return MeasureWord(
            unit: entry.unit, factor: entry.factor, isSingular: singular.contains(word) || object.contains(word),
            isObject: object.contains(word), isVessel: entry.isVessel
        )
    }

    /// "2 шт" counts the things themselves. "2 шматки" and "2 скибки" are parts of something.
    static func countsThings(_ amount: String) -> Bool {
        TextNormalizer.words(amount).contains { word in
            ["шт", "pc", "pcs", "szt"].contains(word) || ["штук", "sztuk", "sztuc"].contains(where: word.hasPrefix)
        }
    }

    /// `form` is a whole word, or a beginning when it ends with "*".
    static func matches(_ word: String, _ form: String) -> Bool {
        form.hasSuffix("*") ? word.hasPrefix(form.dropLast()) : word == form
    }

    // MARK: English compounds

    private static let compoundUnits: Set<String> = [
        "pack", "package", "packet", "tin", "can", "bottle", "jar", "carton", "container", "bag", "box", "slice", "piece",
        "portion", "serving", "scoop", "cup", "glass", "bowl", "plate",
    ]
    private static let compoundPlurals = Set(compoundUnits.map { $0 + ($0.hasSuffix("s") || $0.hasSuffix("x") ? "es" : "s") })

    /// The last word of "2 tuna cans" or "1 soup can". It has to agree with the number.
    static func compoundUnit(_ word: String, isOne: Bool) -> MeasureWord? {
        guard (isOne ? compoundUnits : compoundPlurals).contains(word) else { return nil }
        // On its own "can" is a verb.
        return word == "can" ? MeasureWord(unit: .package, factor: 1) : match(TokenizedText(word).tokens, at: 0)
    }

    // MARK: Spoons

    private static func isSpoonNoun(_ word: String) -> Bool {
        ["ложк", "ложц", "ложеч"].contains(where: word.hasPrefix) || word == "ложок"
    }

    private static func spoon(_ tokens: [TextToken], at index: Int) -> MeasureWord? {
        let word = tokens[index].folded
        let isSingular = { (last: Int) in singular.contains(tokens[last].text) || object.contains(tokens[last].text) }
        func measure(_ unit: MeasureUnit, _ last: Int, _ alternatives: [MeasureUnit] = []) -> MeasureWord {
            MeasureWord(
                unit: unit, factor: 1, alternatives: alternatives, isSingular: isSingular(last),
                isObject: object.contains(tokens[last].text), length: last - index + 1
            )
        }

        // "ст. л.", "ч. ложка", "столова ложка", "мірних ложок"
        let kinds: [(MeasureUnit, (String) -> Bool)] = [
            (.tablespoon, { $0 == "ст" || $0.hasPrefix("столов") }), (.teaspoon, { $0 == "ч" || $0.hasPrefix("чайн") }),
            (.scoop, { $0.hasPrefix("мірн") }),
        ]
        if let kind = kinds.first(where: { $0.1(word) }) {
            var next = index + 1
            if next < tokens.count, tokens[next].isSymbol([".", "/"]) { next += 1 }
            guard next < tokens.count, tokens[next].kind == .word else { return nil }
            let isLetter = tokens[next].text == "л" && kind.0 != .scoop
            return isLetter || isSpoonNoun(tokens[next].text) ? measure(kind.0, next) : nil
        }
        if isSpoonNoun(word) {
            // "ложка столова" is the same spoon with the words turned around.
            if index + 1 < tokens.count, let kind = kinds.first(where: { $0.1(tokens[index + 1].text) }),
               tokens[index + 1].text.count > 2 {
                var found = measure(kind.0, index + 1)
                found.isSingular = isSingular(index)
                return found
            }
            return word.hasPrefix("ложеч")
                ? measure(.teaspoon, index, [.tablespoon]) : measure(.tablespoon, index, [.teaspoon])
        }
        if word.hasPrefix("lyzeczk") || ["lyzeczek", "lyzeczce"].contains(word) { return measure(.teaspoon, index) }
        if word.hasPrefix("lyzk") || ["lyzek", "lyzce"].contains(word) {
            guard index + 1 < tokens.count, tokens[index + 1].folded.hasPrefix("stolow") else {
                return measure(.tablespoon, index)
            }
            var found = measure(.tablespoon, index + 1)
            found.isSingular = isSingular(index)
            return found
        }
        if ["tbsp", "tbsps", "tbs", "стл"].contains(word) || word.hasPrefix("tablespoon") { return measure(.tablespoon, index) }
        if ["tsp", "tsps", "чл"].contains(word) || word.hasPrefix("teaspoon") { return measure(.teaspoon, index) }
        if ["spoon", "spoons", "spoonful", "spoonfuls"].contains(word) {
            return measure(.tablespoon, index, [.teaspoon])
        }
        let scoops = ["скуп", "скупа", "скупи", "скупів", "скупу", "мірка", "мірки", "мірку", "мірок", "мірці", "scoop",
                      "scoops", "miarka", "miarki", "miarke", "miarek", "miarce"]
        return scoops.contains(word) ? measure(.scoop, index) : nil
    }

    /// "Can" is a pack only next to a number, an article or "of": "a can of tuna", not "I can eat".
    private static func can(_ tokens: [TextToken], at index: Int) -> MeasureWord? {
        let previous = index > 0 ? tokens[index - 1] : nil
        let isPack = previous?.kind == .number || previous?.isWord(["a", "the", "one", "per", "half", "whole"]) == true
            || (index + 1 < tokens.count && tokens[index + 1].text == "of")
        return isPack ? MeasureWord(unit: .package, factor: 1, isSingular: true) : nil
    }

    // MARK: How full a spoon is

    /// Adjectives that may stand between a number and its unit, with the fill they state.
    static func fill(adjective word: String) -> SpoonCalibration.Fill? {
        if word.hasPrefix("рівн") || word.hasPrefix("plask") || ["level", "levelled", "leveled", "flat"].contains(word) {
            return .level
        }
        if word.hasPrefix("czubat") || ["heaped", "heaping", "rounded"].contains(word) { return .heaped }
        return nil
    }

    /// A phrase after the unit: "з великою гіркою", "bez górki", "z czubkiem".
    static func fillPhrase(_ tokens: [TextToken], at index: Int) -> (fill: SpoonCalibration.Fill, length: Int)? {
        guard index < tokens.count, tokens[index].kind == .word else { return nil }
        let word = tokens[index].folded
        if word == "врівень" { return (.level, 1) }
        guard ["з", "із", "зі", "без", "z", "ze", "bez", "with", "without"].contains(word) else { return nil }
        var next = index + 1
        var isLarge = false
        while next < tokens.count, tokens[next].kind == .word {
            let adjective = tokens[next].folded
            if adjective.hasPrefix("велик") || adjective.hasPrefix("величезн") || adjective.hasPrefix("duz")
                || ["large", "big", "huge"].contains(adjective) {
                isLarge = true
            } else if !["дуже", "bardzo", "very", "a"].contains(adjective) {
                break
            }
            next += 1
        }
        let heaps: Set<String> = [
            "гіркою", "гірочкою", "гірки", "гірочки", "горою", "горкою", "горки", "верхом", "верху", "gorka", "gorki",
            "czubkiem", "czubka", "czubem", "heap", "top",
        ]
        guard next < tokens.count, tokens[next].isWord(heaps) else { return nil }
        let isWithout = ["без", "bez", "without"].contains(word)
        return (isWithout ? .level : isLarge ? .largeHeap : .heaped, next - index + 1)
    }
}
