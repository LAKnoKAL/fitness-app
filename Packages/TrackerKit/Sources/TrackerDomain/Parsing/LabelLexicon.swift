/// Nutrient names in Polish, Ukrainian, English and Russian, as printed on packs.
enum LabelLexicon {
    /// What a printed name stands for.
    enum Meaning: Sendable, Hashable {
        case nutrient(NutrientID)
        /// Recognised, so its value is not given to a neighbour, but not stored: "calories from fat".
        case ignored
        /// "W tym kwasy tłuszczowe": the word that decides follows on the next line.
        case partial
    }

    struct Name: Sendable, Hashable {
        var meaning: Meaning
        /// "Calories 230", "kJ 544": the name itself is the unit.
        var impliedUnit: NutrientUnit?
        var length: Int

        var nutrient: NutrientID? {
            if case .nutrient(let id) = meaning { return id }
            return nil
        }
    }

    /// Phrases of whole words or beginnings ("*"), without Polish diacritics. The longest match wins, so
    /// "tłuszcze nasycone" is not read as fat.
    private static let phrases: [(NutrientID?, String)] = [
        (.energy, """
            wartosc energetyczn*|energetyczn*|energia|energii|energie|energi|energy|kalorycznosc|kcal|kj|calories|calorie|\
            енергетичн* цінн*|енергетичн*|енергія|енергії|енергію|калорійн*|ккал|кдж|\
            энергетическ* ценн*|энергетическ*|энергия|энергии|калорийн*
            """),
        (nil, "calories from fat|kalorie z tluszczu|калорії з жирів"),
        (.protein, "bialk*|білк*|білок|протеїн|протеїну|protein|proteins|белк*|белок|протеин"),
        (.fat, """
            tluszcz|tluszcze|tluszczu|tluszczow|tluszcze ogolem|жир|жири|жиру|жирів|жиры|жиров|жира|fat|fats|total fat|\
            tluszcz calkowity
            """),
        (.saturatedFat, """
            nasycon*|kwas* tluszczow* nasycon*|kwas* nasycon*|nasycon* kwas* tluszczow*|tluszcz* nasycon*|nasycon* tluszcz*|\
            насичен*|насичен* жирн* кислот*|жирн* кислот* насичен*|жирн* насичен* кислот*|насичен* жири|насичен* жир|\
            насичен* жирів|жири насичен*|насыщен*|насыщен* жирн* кислот*|жирн* кислот* насыщен*|насыщен* жиры|\
            saturated|saturates|saturated fat|saturated fats|saturated fatty acids|fatty acids saturated|sat fat
            """),
        (.custom("trans_fat"), """
            trans|trans fat|tluszcz* trans|izomer* trans|трансжир*|транс-жир*|транс жир*|трансізомер* жирн* кислот*|\
            трансизомер* жирн* кислот*
            """),
        (.custom("monounsaturated_fat"), """
            jednonienasycon*|kwas* tluszczow* jednonienasycon*|мононенасичен*|мононенасичен* жирн* кислот*|мононенасичен* жири|\
            monounsaturat*|monounsaturated fat|mono-unsaturat*|мононенасыщен*
            """),
        (.custom("polyunsaturated_fat"), """
            wielonienasycon*|kwas* tluszczow* wielonienasycon*|поліненасичен*|поліненасичен* жирн* кислот*|поліненасичен* жири|\
            polyunsaturat*|polyunsaturated fat|poly-unsaturat*|полиненасыщен*
            """),
        (.custom("unsaturated_fat"), "nienasycon*|kwas* tluszczow* nienasycon*|ненасичен*|unsaturat*|ненасыщен*"),
        (.custom("cholesterol"), "cholesterol*|холестерин*|холестерол*"),
        (.carbohydrate, """
            weglowodan*|weglowodany ogolem|вуглевод*|carbohydrate|carbohydrates|carbs|total carbohydrate|total carbohydrates|\
            total carb|углевод*
            """),
        (.sugars, "cukry|cukrow|cukier|цукри|цукрів|цукор|цукру|sugars|sugar|total sugars|сахар|сахара|сахаров"),
        (.custom("added_sugars"), "added sugars|added sugar|cukry dodane|dodan* cukr*|додан* цукр*|добавленн* сахар*"),
        (.fiber, """
            blonnik*|blonnik pokarmowy|клітковин*|харчов* волокн*|fibre|fiber|dietary fibre|dietary fiber|клетчатк*|\
            пищев* волокн*|волокн*
            """),
        (.salt, "sol|soli|сіль|солі|salt|соль|соли|кухонн* сіль|харчов* сіль|rownowaznik soli|еквівалент солі|salt equivalent"),
        (.sodiumOnLabel, "sod|sodu|натрій|натрію|натрий|натрия|sodium"),
        (.polyols, """
            poliol*|поліол*|полиол*|polyol*|alkohol* wielowodorotlenow*|багатоатомн* спирт*|sugar alcohol|sugar alcohols|\
            цукров* спирт*
            """),
        (.erythritol, "erytryt*|erytrol*|еритрит*|эритрит*|erythritol"),
        (.alcohol, "alkohol|alkoholu|алкоголь|алкоголю|alcohol"),
        (.custom("starch"), "skrobi*|крохмал*|starch|крахмал*"),

        (.vitaminA, "retinol*|ретинол*"),
        (.vitaminC, "kwas askorbinowy|аскорбінов* кислот*|ascorbic acid|аскорбинов* кислот*"),
        (.vitaminD, "cholekalcyferol*|холекальциферол*|cholecalciferol"),
        (.vitaminE, "tokoferol*|токоферол*|tocopherol*"),
        (.thiamin, "tiamin*|тіамін*|thiamin*|тиамин*"),
        (.riboflavin, "ryboflawin*|рибофлавін*|riboflavin*|рибофлавин*"),
        (.niacin, "niacyn*|ніацин*|niacin*|ниацин*|нікотинамід*|nikotynamid*"),
        (.pantothenicAcid, "kwas* pantotenow*|пантотенов* кислот*|pantothenic acid|pantothenate"),
        (.vitaminB6, "pirydoksyn*|піридоксин*|pyridoxin*|пиридоксин*"),
        (.biotin, "biotyn*|біотин*|biotin*|биотин*"),
        (.folicAcid, "kwas* foliow*|фолієв* кислот*|folic acid|фолиев* кислот*"),
        (.folate, "folian*|фолат*|folate*"),
        (.vitaminB12, "kobalamin*|cyjanokobalamin*|метилкобаламін*|ціанокобаламін*|cobalamin*|cyanocobalamin*"),

        (.calcium, "wapn|wapnia|кальцій|кальцію|calcium|кальций|кальция"),
        (.iron, "zelaz*|залізо|заліза|iron|железо|железа"),
        (.magnesium, "magnez|magnezu|магній|магнію|magnesium|магний|магния"),
        (.zinc, "cynk|cynku|цинк|цинку|zinc|цинка"),
        (.potassium, "potas|potasu|калій|калію|potassium|калий|калия"),
        (.phosphorus, "fosfor|fosforu|фосфор|фосфору|phosphorus|фосфора"),
        (.iodine, "jod|jodu|йод|йоду|iodine|йода"),
        (.selenium, "selen|selenu|селен|селену|selenium|селена"),
        (.copper, "miedz|miedzi|мідь|міді|copper|медь|меди"),
        (.manganese, "mangan|manganu|марганець|марганцю|манган|мангану|manganese|марганец|марганца"),
        (.chromium, "chrom|chromu|хром|хрому|chromium|хрома"),
        (.molybdenum, "molibden|molibdenu|молібден|молібдену|molybdenum|молибден"),
        (.chloride, "chlorki|chlorek|хлорид|хлориди|chloride"),

        (.fishOil, "olej rybi|oleju rybiego|olej z ryb|риб'ячий жир|риб'ячого жиру|рыбий жир|рыбьего жира|fish oil"),
        (.omega3, "omega-3|омега-3|omega 3|омега 3|kwas* omega-3|кислот* омега-3"),
        (.epa, "epa|епк|эпк|kwas* eikozapentaenow*|ейкозапентаєнов* кислот*|eicosapentaenoic acid|эйкозапентаенов* кислот*"),
        (.dha, "dha|дгк|kwas* dokozaheksaenow*|докозагексаєнов* кислот*|docosahexaenoic acid|докозагексаенов* кислот*"),
        (.custom("omega_6"), "omega-6|омега-6|omega 6|омега 6"),
        (.custom("omega_9"), "omega-9|омега-9|omega 9|омега 9"),
    ]

    private struct Phrase {
        let meaning: Meaning
        let words: [String]
    }

    /// Phrases by the first two letters of their first word, longest first.
    private static let index: [String: [Phrase]] = {
        var table: [String: [Phrase]] = [:]
        for (nutrient, list) in phrases {
            for phrase in list.split(separator: "|") {
                let words = phrase.split(separator: " ").map(String.init)
                table[String(words[0].prefix(2)), default: []]
                    .append(Phrase(meaning: nutrient.map(Meaning.nutrient) ?? .ignored, words: words))
            }
        }
        return table.mapValues { $0.sorted { $0.words.count > $1.words.count } }
    }()

    /// The nutrient name that starts at `index`.
    static func name(_ tokens: [TextToken], at index: Int) -> Name? {
        guard index < tokens.count, tokens[index].kind == .word else { return nil }
        if let vitamin = vitamin(tokens, at: index) { return vitamin }
        let first = tokens[index].folded
        for phrase in self.index[String(first.prefix(2))] ?? [] {
            let end = index + phrase.words.count
            guard end <= tokens.count, zip(tokens[index..<end], phrase.words).allSatisfy({ token, word in
                token.kind != .symbol && MeasureLexicon.matches(token.folded, word)
            }) else { continue }
            let isCalories = ["calor", "kalor", "калор"].contains(where: first.hasPrefix)
            return Name(meaning: phrase.meaning, impliedUnit: isCalories ? .kcal : unit(first), length: phrase.words.count)
        }
        return isFattyAcidWord(first) ? Name(meaning: .partial, length: 1) : nil
    }

    /// The nutrient that some unknown words probably mean, with the number of letters that differ: "Tłuszoz", "SóI".
    /// `nil` when two nutrients are equally close.
    static func similarName(_ words: [String]) -> (nutrient: NutrientID, distance: Int)? {
        let written = words.joined(separator: " ")
        var best: (nutrient: NutrientID, distance: Int)?
        var isTied = false
        for (nutrient, list) in phrases {
            guard let nutrient else { continue }
            for phrase in list.split(separator: "|") {
                let name = String(phrase.replacing("*", with: ""))
                let isOpen = phrase.hasSuffix("*") && written.count > name.count
                let compared = isOpen ? String(written.prefix(name.count)) : written
                guard abs(compared.count - name.count) <= 2 else { continue }
                let allowed = name.count >= 7 ? 2 : name.count >= 5 ? 1 : 0
                let distance = name.count < 5
                    ? withoutLookalikes(compared) == withoutLookalikes(name) ? 0 : 1 : NameMatcher.distance(compared, name)
                guard distance <= allowed else { continue }
                if let current = best, distance >= current.distance {
                    isTied = isTied || (distance == current.distance && nutrient != current.nutrient)
                } else {
                    best = (nutrient, distance)
                    isTied = false
                }
            }
        }
        return isTied ? nil : best
    }

    /// "SóI" with a capital i looks exactly like "Sól".
    private static func withoutLookalikes(_ word: String) -> String { String(word.map { $0 == "i" || $0 == "1" ? "l" : $0 }) }

    /// Words that need "nasycone" or "насичені" to mean anything.
    private static func isFattyAcidWord(_ word: String) -> Bool {
        ["kwasy", "kwasow", "tluszczowe", "tluszczowych", "жирні", "жирних", "кислоти", "кислот", "жирные", "жирных",
         "кислоты", "fatty", "acids"].contains(word)
    }

    // MARK: Vitamins

    /// "Vitamin D3", "вітамін С", "B12", "Witamina B 6", "Wit. C".
    private static func vitamin(_ tokens: [TextToken], at index: Int) -> Name? {
        let word = tokens[index].folded
        let isAbbreviated = ["vit", "wit", "віт", "вит"].contains(word)
        let isIntroduced = isAbbreviated || ["vitamin", "witamin", "вітамін", "витамин"].contains(where: word.hasPrefix)
        var position = isIntroduced ? index + 1 : index
        if isAbbreviated, position < tokens.count, tokens[position].isSymbol(["."]) { position += 1 }
        guard position < tokens.count, tokens[position].kind == .word else { return nil }
        let code = latin(tokens[position].folded)
        if code == "b", position + 1 < tokens.count, tokens[position + 1].kind == .number,
           let id = vitamins["b" + tokens[position + 1].text], isIntroduced {
            return Name(meaning: .nutrient(id), length: position + 2 - index)  // "Witamina B 6"
        }
        guard let id = vitamins[code], isIntroduced || numberedVitamins.contains(code) else { return nil }
        return Name(meaning: .nutrient(id), length: position + 1 - index)
    }

    private static let vitamins: [String: NutrientID] = [
        "a": .vitaminA, "b1": .thiamin, "b2": .riboflavin, "b3": .niacin, "pp": .niacin, "b5": .pantothenicAcid,
        "b6": .vitaminB6, "b7": .biotin, "h": .biotin, "b8": .biotin, "b9": .folicAcid, "b12": .vitaminB12, "c": .vitaminC,
        "d": .vitaminD, "d2": .vitaminD, "d3": .vitaminD, "e": .vitaminE, "k": .vitaminK, "k1": .vitaminK, "k2": .vitaminK,
    ]
    /// Codes that name a vitamin even without the word in front of them.
    private static let numberedVitamins: Set<String> = ["b1", "b2", "b3", "b5", "b6", "b7", "b9", "b12", "d2", "d3", "k1", "k2"]

    private static func latin(_ code: String) -> String {
        let letters: [Character: Character] = [
            "а": "a", "в": "b", "б": "b", "с": "c", "д": "d", "е": "e", "к": "k", "р": "p", "п": "p", "н": "h",
        ]
        return String(code.map { letters[$0] ?? $0 })
    }

    // MARK: Chemical forms

    /// Whether a mineral or vitamin is printed as a compound, an element or a named form.
    /// "Magnesium glycinate 1000 mg" weighs the compound, "magnesium (as glycinate) 100 mg" the element.
    ///
    /// - Parameters:
    ///   - source: What it is made from, when a bracket or a word like "as" sets it apart: "(as sodium selenite)".
    ///   - isSourceWeighed: "(from 1000 mg magnesium citrate)". The other amount is then that of the element.
    static func form(of nutrient: NutrientID, words name: [String], source: [String] = [], isSourceWeighed: Bool = false) -> NutrientForm? {
        let words = name + source
        if nutrient == .vitaminA {
            if words.contains(where: { $0.hasPrefix("retin") || $0.hasPrefix("ретин") }) { return .retinol }
            let isCarotene = words.contains { $0.contains("karoten") || $0.contains("carotene") || $0.contains("каротин") }
            return isCarotene ? .supplementalBetaCarotene : nil
        }
        if nutrient == .vitaminE {
            if words.contains(where: { $0.hasPrefix("dl-alfa") || $0.hasPrefix("dl-alpha") || $0.hasPrefix("dl-альфа") }) {
                return .syntheticVitaminE
            }
            let isNatural = words.contains { $0.hasPrefix("d-alfa") || $0.hasPrefix("d-alpha") || $0.hasPrefix("d-альфа") }
            return isNatural ? .naturalVitaminE : nil
        }
        guard NutrientID.minerals.contains(nutrient) else { return nil }
        let elements = ["elementar", "elemental", "елементарн", "элементарн", "jony", "jonow"]
        if words.contains(where: { word in elements.contains(where: word.hasPrefix) }) { return .elemental }
        guard let salt = words.firstIndex(where: isCompoundWord) else { return nil }
        if isSourceWeighed { return .elemental }
        // "Magnez (z cytrynianu magnezu)" names the source of the element.
        let introductions = ["as", "from", "form", "postaci", "z", "ze", "формі", "вигляді", "з", "із", "зі", "форме", "виде", "из"]
        let isIntroduced = words[..<salt].contains(where: introductions.contains)
        // "Цинк (цинку глюконат) 10 мг" may mean either, and a wrong guess is ten times off. The form asks.
        if !isIntroduced, salt >= name.count { return nil }
        return isIntroduced ? .elemental : .compound
    }

    static func isCompoundWord(_ word: String) -> Bool {
        [
            "glicyn", "diglicyn", "bisglicyn", "гліцин", "бісгліцин", "дигліцин", "глицин", "glycin", "bisglycin", "diglycin",
            "cytryn", "цитрат", "citrat", "tlenek", "tlenku", "оксид", "oxide", "jablcz", "малат", "malat", "treon", "l-treon",
            "threon", "l-threon", "треон", "taurynian", "таурат", "taurat", "siarcz", "сульфат", "sulfat", "sulphat", "glukon",
            "глюкон", "glucon", "pikolin", "піколін", "пиколин", "picolin", "mlecz", "лактат", "lactat", "weglan", "карбонат",
            "carbonat", "chelat", "хелат", "fumar", "фумарат", "orotan", "оротат", "asparag", "аспарагін", "аспарагин",
            "aspartat", "йодид", "jodk", "jodek", "iodid", "селеніт", "селенат", "selenin", "selenian", "selenit", "selenat", "молібдат",
            "molibdenian", "molybdat", "аскорбат", "askorbinian", "ascorbat", "пантотенат", "pantotenian", "фосфат", "fosforan", "phosphat",
        ].contains { word.hasPrefix($0) }
    }

    // MARK: Units

    /// Unit of a nutrient value. "г" is often read as "r", and "g" as "q". No other unit looks like that.
    static func unit(_ word: String) -> NutrientUnit? {
        switch word {
        case "g", "г", "гр", "gr", "gram", "grams", "r", "q": .g
        case "mg", "мг", "mq": .mg
        case "µg", "μg", "ug", "mcg", "мкг", "мкгр": .ug
        case "kcal", "ккал", "kkal", "cal", "calories": .kcal
        case "kj", "кдж": .kJ
        case "iu", "мо", "ме", "jm", "ie": .iu
        default: word.hasPrefix("kca") ? .kcal : nil
        }
    }

    /// Something a column, a pack or a serving can be measured in. Glasses are left out: their size is unknown.
    static func measure(_ tokens: [TextToken], at index: Int) -> MeasureWord? {
        guard index < tokens.count, tokens[index].kind == .word else { return nil }
        if let measure = MeasureLexicon.match(tokens, at: index) { return measure.isVessel ? nil : measure }
        let word = tokens[index].folded
        let isPiece = pieces.contains { MeasureLexicon.matches(word, $0) }
        return isPiece ? MeasureWord(unit: .piece, factor: 1) : nil
    }

    /// Things that are counted on supplement and snack labels.
    private static let pieces = [
        "tabletk*", "tabletek", "tabletce", "tablets", "tablet", "таблетк*", "таблетц*", "таблеток", "kapsulk*", "kapsulek",
        "kapsulce", "kaps", "capsule", "capsules", "caps", "капсул*", "капс", "softgel", "softgels", "gummy", "gummies", "zelk*",
        "zelek", "saszetk*", "saszetek", "saszetce", "sachet", "sachets", "саше", "стік*", "ampulk*", "ampulek", "ampulce",
        "ампул*", "ciastk*", "ciastek", "herbatnik*", "baton*",
        "батончик*", "печив*", "bar", "bars", "biscuit", "biscuits", "cookie", "cookies", "wafel", "wafla", "wafelek",
        "вафл*",
    ]
}
