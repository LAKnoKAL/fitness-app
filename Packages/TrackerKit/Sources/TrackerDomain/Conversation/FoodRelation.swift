import Foundation

/// Finds out whether words mean a food that is already in the diary. "Курка" may be the "Куряче філе" of this lunch and
/// "sauce" its "Соус часниковий". That is safe for a correction, where the person sees the entry, and never for a new food.
struct FoodRelation {
    /// Tried in this order, so "соус" finds the sauce before "підлива".
    enum Closeness: CaseIterable {
        /// The same words, in any of the languages a bundled food is named in.
        case named
        /// Another word for the same kind of food.
        case sameKind
        /// The bundled foods are named in three languages, which makes them a small dictionary.
        case translated
    }

    private let name: String
    private let closeness: Closeness
    private let translations: [String]

    init(_ name: String, _ closeness: Closeness = .named) {
        self.name = name
        self.closeness = closeness
        translations = closeness == .translated ? Self.translations(of: name) : []
    }

    /// How well the words fit the food itself, or 0. What a food comes in or with does not count: "соус" is "Соус часниковий"
    /// and never "Риба в томатному соусі".
    func fit(_ component: MealComponent) -> Double {
        let food = component.food
        let known = [food.name, food.brand.map { $0 + " " + food.name }].compactMap { $0 }
        switch closeness {
        // "З'їв сібаса" also finds what the diary calls "Сибас запечений", and "chicken" what it calls "Куряча грудка".
        case .named: return (known + (ReferenceFoods.food(of: food)?.searchNames ?? [])).map(fit).max() ?? 0
        case .sameKind: return known.contains { Self.isSameKind(name, Self.head(of: $0)) } ? 1 : 0
        case .translated:
            let head = Self.head(of: food.name)
            return translations.contains { NameMatcher.score(head, against: $0) >= 0.9 || NameMatcher.score($0, against: head) >= 0.9 } ? 1 : 0
        }
    }

    private func fit(_ known: String) -> Double {
        let head = Self.head(of: known)
        let own = NameMatcher.score(name, against: head), whole = NameMatcher.score(name, against: known)
        if own >= FoodFinder.threshold { return max(own, whole) }
        // "Рибу в томатному соусі" names the fish too, and "з маком" leaves the pancakes out.
        let namesHead = Self.isSameKind(name, head) || NameMatcher.score(head, against: name) >= FoodFinder.threshold
        let startsWithCompanion = TextNormalizer.words(name).first.map(Self.isCompanion) ?? false
        return whole >= FoodFinder.threshold && (namesHead || startsWithCompanion) ? whole : 0
    }

    /// The food without what follows a comma or a preposition: "Куряча грудка запечена, без шкіри", "Риба в томатному соусі".
    static func head(of name: String) -> String {
        let words = name.prefix { $0 != "," }.split(separator: " ")
        let end = words.dropFirst().firstIndex { isCompanion(String($0)) }
        return words[..<(end ?? words.endIndex)].joined(separator: " ")
    }

    /// "З", "в", "with": what follows says what the food comes with or in.
    static func isCompanion(_ word: String) -> Bool { companions.contains(word.lowercased()) }

    private static let companions: Set<String> = [
        "з", "із", "зі", "в", "у", "під", "на", "with", "in", "on", "z", "ze", "w", "na", "pod",
    ]

    private static func translations(of name: String) -> [String] {
        ReferenceFoods.search(name, limit: 12).flatMap { food -> [String] in
            let heads = food.searchNames.map(head)
            return heads.contains { NameMatcher.score(name, against: $0) >= 0.9 } ? heads : []
        }
    }

    // MARK: The same noun

    /// One kind of food in Ukrainian, English and Polish. Whole words, or beginnings when they end with "*".
    private struct Family {
        let names: [String]
        /// Members with names of their own. "Риба" may be the sea bass, but salmon is never tuna.
        let members: [String]

        init(_ names: String, members: String = "") {
            self.names = names.split(separator: " ").map(String.init)
            self.members = members.split(separator: " ").map(String.init)
        }
    }

    private static let families: [Family] = [
        Family("курка курки курку куркою курці курок курей куряч* курят* курча* chicken* kurcz*"),
        Family("яйц* яєц* яєч* яєшн* яйко egg eggs jaj*"),
        Family("риб* fish ryb*", members: """
            сібас* сибас* дорад* лосос* тунц* тунец* скумбр* оселед* судак* короп* хек* форел* минта* bass seabass salmon tuna cod \
            trout herring mackerel hake loso* tunczyk* dorsz* pstrag* sledz* makrel*
            """),
        Family("сібас* сибас* bass seabass"), Family("лосос* salmon loso*"), Family("тунц* тунец* tuna tunczyk*"),
        Family("м'ясо м'яса м'ясом м'ясі meat mieso miesa miesem", members: """
            курка курки курку куркою куряч* свинин* свиняч* ялович* телят* теляч* індич* індик* котлет* chicken pork beef veal turkey kurcz* wieprz* wolow*
            """),
        Family("свинин* свиняч* pork wieprz*"), Family("телятин* теляч* veal cielec*"), Family("ялович* beef wolow*"),
        Family("індич* індик* turkey indy*"), Family("гречк* гречц* гречан* buckwheat gryk* grycz*"),
        Family("вівсян* oat oats oatmeal owsian*"), Family("рис рису рисом рисі рисов* rice ryz ryzu ryzem ryzow*"),
        Family("каша каші кашу кашею porridge kasz*", members: """
            гречк* гречан* вівсян* пшон* булгур* перлов* манк* манна buckwheat oatmeal gryk* owsian* jaglan*
            """),
        Family("сир сиру сиром сирі сирн* cheese ser sera serem serow*"), Family("творог* кисломолочн* cottage twarog*"),
        Family("молок* молоч* milk mlek* mlecz*"), Family("кефір* kefir*"), Family("йогурт* yogurt* yoghurt* jogurt*"),
        Family("сметан* smietan*"), Family("картопл* картоп* potato* ziemniak*"),
        Family("макарон* паста пасти пасту пастою pasta macaroni spaghetti спагет* makaron*"),
        Family("капуст* cabbage kapust*"), Family("гриб* печериц* шампіньйон* mushroom* grzyb* pieczar*"),
        Family("огірок огірк* cucumber* ogor*"), Family("помідор* томат* tomato* pomidor*"),
        Family("ковбас* сосиск* сардельк* sausage* kielbas* parowk*"),
        Family("соус* підлив* sauce* gravy dressing dip sos sosu sosem sosy"),
        Family("хліб* bread chleb*", members: "тост* грінк* батон* булк* багет* лаваш* toast* bun buns tost* bulk* grzank*"),
        Family("тост* грінк* toast* tost* grzank*"), Family("масло масла маслом маслі butter maslo masla maslem"),
        Family("олія олії олію олією oil olej* oliw*"), Family("цукор цукру цукром sugar cukier cukru"),
        Family("кава кави каву кавою каві coffee kawa kawy kawe"), Family("чай чаю чаєм tea herbat*"),
        Family("сік соку соком juice sok soku sokiem"), Family("вода води воду водою воді water woda wody wode"),
        Family("салат* salad* salat*"),
        Family("суп супу супом супи soup zup*", members: "борщ* юшк* бульйон* окрошк* borscht broth barszcz* rosol*"),
        Family("банан* banana* banan*"), Family("яблук* apple apples jablk*"),
        Family("протеїн* порошок порошк* гейнер* казеїн* ізолят* protein* whey powder gainer* casein* isolate* odzywk*"), Family("шоколад* chocolate* czekolad*"),
        Family("горіх* nut nuts orzech*"),
    ]

    /// The kind has to come first: "куряче філе" is chicken, and "скляна курка" is a dish with a name of its own.
    static func isSameKind(_ name: String, _ head: String) -> Bool {
        let said = Array(NameMatcher.keywords(name).prefix(1)), known = NameMatcher.keywords(head)
        func has(_ words: [String], _ forms: [String]) -> Bool {
            words.contains { word in
                let folded = TextNormalizer.foldLatin(word)
                return forms.contains { MeasureLexicon.matches(folded, $0) }
            }
        }
        return families.contains { family in
            (has(said, family.names) && (has(known, family.names) || has(known, family.members)))
                // "Сібас" may be what the diary calls "Риба", but borscht is no "Рибний суп".
                || (has(said, family.members) && known.count == 1 && has(known, family.names))
        }
    }
}

extension FoodSnapshot {
    /// Whether these words can stand for the food: "молоко" for "Молоко 0,2 %", and "гречка" never for rice.
    public func isNamed(by phrase: String) -> Bool { NameMatcher.score(phrase, against: name) >= FoodFinder.threshold }
}
