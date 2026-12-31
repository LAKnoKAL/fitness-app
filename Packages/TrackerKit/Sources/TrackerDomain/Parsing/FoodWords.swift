/// Small word lists that help to tell a food name from the words around it. Polish is written without diacritics.
enum FoodWords {
    private static func set(_ words: String) -> Set<String> { Set(words.split(whereSeparator: \.isWhitespace).map(String.init)) }

    /// Prepositions, conjunctions, particles, pronouns and what else people say around a food. Never the name of one.
    static let function: Set<String> = set("""
        з із зі в у на по до від за для без про при під над через о об і й та а але або чи що як це ще вже не ні так то тільки лише \
        приблизно близько десь майже разом всього усього кожна кожен кожний кожне кожну кожній кожного кожному кожної потім після \
        спочатку спершу далі нарешті просто мабуть здається напевно дуже трохи трішки трошки небагато багато декілька пару теж також знову \
        я ти він вона воно ми ви вони мене тебе мені тобі нас вас нам вам їх його її собі себе мій моя моє мою моєї мого свій свою своє наш \
        наша них нього неї ній ньому ним нею ними хто де який яка яке які яку якого якої яких якій якому цей ця цю ці той те тієї ті тут там \
        оце оцю оцей от ось ну ага є ж бо щоб щось якийсь якась якусь можеш можете можна треба потрібно давай дай записати додати \
        порахувати внести занести внеси біля орієнтовно містить саме само самий саму пізно пізніше раніше \
        все усе всі усі всього всіх щойно зараз наразі тепер
        """).union(set("""
        with without of in on at for from to into and or but the a an my i it is about only just each per by then not no yes around me you \
        your we us our he she they them his her its this that these those there are am be been i'm i've i'd we've we're it's that's have has \
        does do did didn't don't haven't can could would should let let's so as if when while after before some any bit little few couple \
        several which where what who whose than also too again out over away approximately approx roughly circa almost contains holds put \
        write note same late later early earlier all everything now
        """)).union(set("""
        z ze w we na po do od dla bez oraz lub albo nie tak tylko okolo ok ок sie to jest sa ale czy kazda kazdy kazde kazdej kazdego \
        kazdemu kazdym co jak gdzie kto ja ty mnie mi sobie nam mam ten te tego tej ktory ktora ktore ktorym ktorej ktorych czego czym nich \
        nim niej niego troche pare bardzo tez jeszcze juz tu moze mozesz mozna jakis jakas jakies prawie zawiera samo pozno pozniej wczesniej \
        wszystko wszystkie wszystkiego teraz wlasnie chwila
        """)).union(chatter).union(gettingFood)

    /// Greetings, orders to the app and praise.
    private static let chatter = set("""
        привіт вітаю добрий доброго будь ласка дякую спасибі побачення бувай щоденник щоденника щоденнику журнал журналу смачний смачна смачне смачні \
        смачну смачного смачної hello hi hey please thanks thank diary journal tasty delicious yummy czesc hej prosze dziekuje dzieki \
        dziennik dziennika pyszny pyszna pyszne
        """)

    /// Where the food came from. "Приготував рис" is rice.
    private static let gettingFood = set("""
        купив купила купили взяв взяла взяли замовив замовила замовили приготував приготувала приготували готував готувала зварив зварила \
        зварили варив варила посмажив посмажила посмажили смажив смажила спік спекла спекли запік запекла запекли розігрів розігріла \
        підігрів підігріла зробив зробила зробили налив налила насипав насипала поклав поклала намазав намазала отримав отримала дістав \
        дістала привезли принесли пригостили bought made got grabbed ordered prepared kupilem kupilam kupil zrobilem zrobilam ugotowalem \
        ugotowalam usmazylem usmazylam upieklem upieklam przygotowalem przygotowalam zamowilem zamowilam wzialem wzielam dostalem dostalam
        """)

    /// Places people eat at, as they stand after a preposition: "на роботі", "at the office". The others say it by themselves.
    static let places = set("""
        роботі кафе офісі ресторані гостях дорозі школі університеті універі садочку літаку потязі поїзді машині авто дачі вулиці пікніку \
        вечірці тренуванні тренування тренуванням залі спортзалі кіно їдальні столовій барі пабі кав'ярні піцерії готелі лікарні парку метро \
        магазині супермаркеті кухні ліжку місті селі горах морі пляжі аеропорту вокзалі мами батьків бабусі друзів \
        work home office cafe café restaurant bar pub gym school university uni hotel plane train car party canteen park street road beach \
        airport mall store shop kitchen bed cinema hospital workout training \
        pracy domu biurze kawiarni restauracji barze szkole uczelni hotelu samolocie pociagu silowni sklepie gosciach drodze miescie treningu \
        treningiem
        """)
    static let placesAlone = set("вдома дома надворі home outside")
    static let beforePlaces = set("на в у після перед біля з від at in on from after before na w z po przed u")

    /// The function words that belong to a dish name when they stand between two names.
    static let joiningPrepositions: Set<String> = [
        "з", "із", "зі", "в", "у", "на", "по", "до", "для", "без", "with", "without", "in", "of", "on", "z", "ze", "w", "na", "po",
        "do", "bez", "no",
    ]
    static let without: Set<String> = ["без", "without", "no", "bez"]
    /// What follows says what the food comes with, in or for.
    static let accompanying: Set<String> = without.union([
        "з", "із", "зі", "в", "у", "під", "на", "до", "для", "with", "in", "on", "for", "z", "ze", "w", "na", "pod", "do", "dla",
    ])
    /// Between a preposition and the word it belongs to: "honey in my tea".
    static let determiners: Set<String> = ["the", "a", "an", "my", "your", "some", "мій", "моя", "мою", "свій", "свою", "moja", "moje", "moj"]
    /// "Без молока і цукру", "without milk or sugar"
    static let listing: Set<String> = ["і", "й", "та", "або", "чи", "ні", "ані", "and", "or", "nor", "i", "lub", "ani"]

    /// What people leave out, in the case that follows "без". "Гречка без масла і огірок" is a side dish and a cucumber.
    static func isAddOn(_ word: String) -> Bool { addOns.contains(TextNormalizer.foldLatin(word)) }
    /// What is added by the spoon, in any case: "з маслом 10 г".
    static func isCondiment(_ word: String) -> Bool { condimentStems.contains(NameMatcher.stem(TextNormalizer.foldLatin(word))) }

    private static let addOns = condiments.union(set("хліба м'яса лактози глютену шкіри bread meat chleba miesa"))
    private static let condimentStems = Set(condiments.map(NameMatcher.stem))
    /// Polish endings do not line up by themselves, so both cases are listed.
    private static let condiments = set("""
        цукру молока масла солі соусу сиру олії майонезу кетчупу меду вершків сметани сиропу варення джему цибулі часнику перцю лимона \
        заправки sugar milk butter salt sauce cheese oil mayo mayonnaise ketchup honey cream syrup jam onion onions garlic pepper dressing \
        cukru cukrem mleka mlekiem masla maslem soli sosu sosem sera serem oleju olejem majonezu majonezem miodu miodem smietany smietana \
        smietanki smietanka dzemu dzemem keczupu keczupem cebuli cebula
        """)

    /// Size, freshness, doneness and boning leave the food what it is: "великий банан", "fresh salmon", "steak medium", "філе сібаса".
    static func isNeutral(_ word: String) -> Bool {
        let word = TextNormalizer.foldLatin(word)
        return ["велик", "маленьк", "невелик", "середн", "свіж", "стигл", "спіл", "звичайн", "філе", "filet", "sredni", "swiez", "dojrzal", "zwykl"]
            .contains(where: word.hasPrefix)
            || ["large", "small", "big", "medium", "huge", "tiny", "fresh", "ripe", "regular", "normal", "rare", "well", "done", "duzy", "duza",
                "duze", "maly", "mala", "male"].contains(word)
    }

    /// "Яєчня з двох яєць" says how many eggs it is.
    static func isFriedEggs(_ word: String) -> Bool { ["яєчн", "scrambled", "jajeczn"].contains(where: word.lowercased().hasPrefix) }
    static func isEgg(_ word: String) -> Bool { ["яйц", "яєц", "яйк", "egg", "jaj"].contains(where: word.lowercased().hasPrefix) }

    /// "Без доданого цукру": the word that matters comes later.
    static func isGenitiveAdjective(_ word: String) -> Bool {
        ["ого", "ього", "ої", "ьої", "их", "ego", "iej", "ych"].contains { word.hasSuffix($0) && word.count > $0.count + 2 }
            || ["added", "any", "extra", "much"].contains(word)
    }

    /// "Велика ложка", "3 тонкі скибки": describes a unit or a food without changing what is counted.
    static func isSizeAdjective(_ word: String) -> Bool {
        ["велик", "маленьк", "невелик", "повн", "неповн", "тонк", "товст", "середн", "стандартн", "peln", "cienk", "sredni"]
            .contains(where: word.hasPrefix) || isWhole(word)
            || ["large", "small", "big", "medium", "full", "thin", "thick", "duza", "duze", "duzych", "duzy", "mala", "male", "malych",
                "maly", "gruba", "grube", "grubych", "extra", "more", "ще"].contains(word)
    }

    /// "Цілий сібас", "whole chicken", "cała ryba"
    static func isWhole(_ word: String) -> Bool {
        ["цілі", "цілих", "ціла", "цілу", "ціле", "цілий", "цілого", "цілої", "whole", "cala", "cale", "calych", "caly", "calego", "calej"]
            .contains(word)
    }

    static func isTimeSpan(_ word: String) -> Bool {
        ["ніч", "ранок", "вечір", "час", "тиждень", "місяць", "night", "morning", "evening", "month", "year", "wieczor", "noc",
         "czas", "tydzien", "rok"].contains(word)
    }

    /// "Вага кожної 80 г", "each weighs 60 g". "Маса" is missing because of "сиркова маса".
    static let weighing: Set<String> = [
        "вага", "вагою", "важить", "важать", "weight", "weigh", "weighs", "weighing", "waga", "wazy", "waza",
    ]

    /// "2 котлети, разом 160 г", "160 g in total"
    static let total: Set<String> = [
        "разом", "всього", "усього", "загалом", "сумарно", "сумі", "total", "altogether", "together", "razem", "lacznie", "sumie",
    ]

    static func saysFat(_ word: String) -> Bool {
        word.hasPrefix("жирн") || ["жиру", "жиром", "fat", "tluszczu", "tluszcz"].contains(word)
    }

    /// Units and things that are counted but are not food, so "30 хвилин" is not thirty pieces.
    static func isNotFood(_ word: String) -> Bool {
        if exact.contains(word) || energyUnit(word) != nil { return true }
        return ["хвилин", "секунд", "годин", "тижн", "місяц", "градус", "калор", "крок", "людин", "разів", "minut", "godzin",
                "calorie", "krok", "osob"].contains { word.hasPrefix($0) }
    }

    private static let exact: Set<String> = [
        "мг", "мкг", "mg", "mcg", "ug", "µg", "μg", "iu", "мо", "см", "мм",
        "км", "м", "cm", "mm", "km", "хв", "сек", "год", "min", "mins", "minutes", "hour", "hours", "h", "sec", "дні",
        "днів", "день", "дня", "days", "day", "dni", "dzien", "week", "weeks", "months", "рік", "роки", "років",
        "years", "lat", "раз", "рази", "разу", "razy", "times", "time", "steps", "осіб", "people", "persons", "людей",
        "гостей", "guests", "фото", "photos", "photo", "zdjecia",
    ]

    static let dairy: [String] = [
        "молоко", "молока", "молоку", "молоком", "молочко", "кефір*", "йогурт*", "сметан*", "вершки", "вершків",
        "вершками", "ряжанк*", "сир", "сиру", "сиром", "сирок", "сирка", "творог*", "маслянк*", "айран*", "закваск*",
        "milk", "kefir*", "yogurt*", "yoghurt*", "cream", "cheese", "skyr", "quark", "mleko", "mleka", "mlekiem",
        "jogurt*", "smietan*", "ser", "sera", "serem", "serek", "twarog*", "maslanka",
    ]

    /// Food whose amount is said in millilitres: "пиво 0,5", "кава і печиво, 200 мл".
    static func isLiquid(_ word: String) -> Bool {
        liquids.contains { MeasureLexicon.matches(TextNormalizer.foldLatin(word), $0) }
    }

    private static let liquids: [String] = [
        "вода", "води", "воду", "водою", "кава", "кави", "каву", "кавою", "чай", "чаю", "чаєм", "сік", "соку", "соком", "молок*", "кефір*", "ряжанк*",
        "айран*", "какао", "лате", "латте", "капучино", "американо", "еспресо", "смузі", "компот*", "узвар*", "морс*", "квас*", "лимонад*", "кола",
        "коли", "колу", "кока-кол*", "пепсі", "пиво", "пива", "пивом", "вино", "вина", "вином", "сидр*", "коктейл*", "шейк*", "бульйон*", "суп*",
        "борщ*", "юшк*", "water", "coffee", "tea", "juice", "milk", "kefir*", "cocoa", "latte", "cappuccino", "americano", "espresso", "smoothie*",
        "lemonade", "cola", "coke", "beer", "wine", "cider", "cocktail", "shake", "broth", "soup", "woda", "wody", "wode", "kawa", "kawy", "kawe",
        "herbat*", "sok", "soku", "mlek*", "kakao", "kompot*", "kwas*", "lemoniad*", "piwo", "piwa", "wino", "wina", "koktajl*", "bulion*",
        "zupa", "zupy", "zupe", "barszcz*", "rosol*",
    ]

    /// "Кефіру 250 г", "тарілка грибного супу" and "2 шматки піци" are saved as "кефір", "грибний суп" and "піца". Only what cannot be
    /// anything else is turned back: without a measure "-у" may be "піцу", and "200 г вареники" is a plural.
    static func nominative(_ name: String, after unit: MeasureUnit?) -> String {
        var words = name.split(separator: " ").map(String.init)
        guard let noun = words.firstIndex(where: { !isGenitiveAdjective($0.lowercased()) }) else { return name }
        let word = words[noun], stem = String(word.dropLast())
        let isLiquid = liquids.contains { $0.hasSuffix("*") && $0.dropLast() == stem.lowercased() }
        guard stem.count > 2 else { return name }
        if unit == .piece || unit == .slice, word.hasSuffix("и") {
            words[noun] = stem + "а"
        } else if unit != nil || isLiquid, word.hasSuffix("у") || word.hasSuffix("ю") {
            words[noun] = word.lowercased() == "соку" ? "сік" : word.hasSuffix("цю") ? stem.dropLast() + "ець" : word.hasSuffix("у") ? stem
                : "аеиіоуєїюя".contains(stem.last ?? " ") ? stem + "й" : stem + "ь"
        } else {
            return name
        }
        let endings = [("ього", "ій"), ("ого", "ий"), ("ьої", "я"), ("ої", "а")]
        for index in words[..<noun].indices {
            guard let (genitive, plain) = endings.first(where: { words[index].hasSuffix($0.0) }) else { continue }
            words[index] = words[index].dropLast(genitive.count) + plain
        }
        return words.joined(separator: " ")
    }

    static func isDairy(_ word: String) -> Bool { dairy.contains { MeasureLexicon.matches(word, $0) } }

    // MARK: Energy and nutrients

    static func energyUnit(_ word: String) -> NutrientUnit? {
        kilocalories.contains(word) ? .kcal : kilojoules.contains(word) ? .kJ : nil
    }

    private static let kilocalories = set("""
        ккал кал калорія калорії калорій калорію кілокалорія кілокалорії кілокалорій kcal cal cals calorie calories kilocalories \
        kaloria kalorie kalorii kilokalorie kilokalorii
        """)
    private static let kilojoules = set("кдж кілоджоуль кілоджоулі кілоджоулів kj kilojoule kilojoules kilodzule kilodzuli")

    /// "20 г білка", "вуглеводи 40 г". Some of these words are foods as well ("протеїн 40 г"), so they count only next to another
    /// nutrition value.
    static func nutrient(_ word: String) -> (id: NutrientID, isAlsoFood: Bool)? {
        nutrients[word].map { ($0, false) } ?? alsoFoods[word].map { ($0, true) }
    }

    private static let nutrients: [String: NutrientID] = table([
        (.protein, "білок білка білку білки білків bialko bialka bialek"), (.fat, "жир жири жиру жирів fat fats tluszcz tluszcze tluszczu tluszczow"),
        (.carbohydrate, """
            вуглевод вуглеводи вуглеводу вуглеводів углеводи углеводів carb carbs carbohydrate carbohydrates weglowodan weglowodany \
            weglowodanow
            """),
    ])
    private static let alsoFoods: [String: NutrientID] = table([
        (.protein, "протеїн протеїну протеїни протеїнів protein proteins proteiny"), (.fiber, "клітковина клітковини fiber fibre blonnik blonnika"),
        (.sugars, "цукри цукрів sugars cukry cukrow"), (.salt, "сіль солі salt sol soli"),
    ])

    private static func table(_ rows: [(NutrientID, String)]) -> [String: NutrientID] {
        var table: [String: NutrientID] = [:]
        for (id, words) in rows { for word in set(words) { table[word] = id } }
        return table
    }

    // MARK: Not eaten

    /// "Залишив 100 г", "threw away half", "віддав половину": served and not eaten.
    static let leaving = set("""
        залишив залишила залишили залишаю залишилось залишилося залишилася залишився залишились залишилися лишив лишила лишили лишилось \
        лишилося лишилася лишився недоїв недоїла недоїли недопив недопила недопили викинув викинула викинули вилив вилила вилили віддав \
        віддала віддали left threw thrown discarded wasted gave zostawil zostawila zostawilem zostawilam zostalo zostala zostal \
        niedojadlem wyrzucil wyrzucila wyrzucilem wyrzucilam wylalem wylalam oddalem oddalam
        """)
    /// As a noun it may also be food from yesterday: "leftover rice 200 g" was eaten.
    static let leftovers = set("залишки залишків залишок leftover leftovers resztki")
    static let bones = set("""
        кістка кістки кісток кістками кісточка кісточки кісточок шкірка шкірки шкірку шкірок шкаралупа шкаралупи лушпиння кірка кірки кірку \
        bone bones peel peels rind shell shells pit pits kosc kosci skorka skorki skorupka skorupki pestka pestki pestek
        """)
    /// "Курка з кістками", "яйце зі шкаралупою", "steak on the bone": the weight is more than what can be eaten. Skin is not in the list,
    /// because that of an apple or a chicken is food.
    static let withBones = set("""
        кістками кісткою кістці кісточками кісточкою шкаралупою шкаралупі кіркою bone bones shell shells pits rind koscmi koscia pestkami skorupce
        """)
    static func isSpoiled(_ word: String) -> Bool {
        ["зіпсован", "зіпсув", "зіпсут", "гнил", "протух", "прокис", "пліснян", "spoil", "rotten", "mould", "mold", "zepsut", "zgnil", "splesni"]
            .contains(where: word.hasPrefix)
    }

    // MARK: Raw or cooked

    /// How the food was when it was weighed: "сирої курки", "gotowanego ryżu", "drained".
    static func state(_ tokens: [TextToken], at index: Int) -> PreparationState? {
        guard tokens[index].kind == .word else { return nil }
        let word = tokens[index].folded
        let next = index + 1 < tokens.count ? tokens[index + 1].folded : ""
        if ["raw", "uncooked", "dry"].contains(word) || hasAdjective(word, ["сух"]) || hasAdjective(word, ["сир"], except: ["сиру"])
            || ["surow", "such"].contains(where: { isPolishAdjective(word, $0) }) { return .raw }
        if ["cooked", "boiled", "fried", "baked", "roasted", "grilled", "steamed"].contains(word)
            || hasAdjective(word, ["варен", "зварен", "відварен", "відварн", "смажен", "посмажен", "запечен", "печен",
                                   "тушкован", "тушен", "готов", "приготован", "приготовлен"])
            || ["gotowan", "ugotowan", "smazon", "usmazon", "pieczon", "upieczon", "duszon", "grillowan"]
                .contains(where: { isPolishAdjective(word, $0) }) { return .cooked }
        if word == "drained" || isPolishAdjective(word, "odsaczon") || hasAdjective(word, ["зціджен"])
            || (["без", "bez"].contains(word) && ["рідини", "розсолу", "заливки", "zalewy"].contains(next)) {
            return .drained
        }
        return nil
    }

    private static let endings: Set<String> = [
        "ий", "ого", "ому", "им", "а", "ої", "ій", "у", "ою", "е", "і", "их", "ими",
    ]

    /// An adjective with one of the stems. "Варений" is cooked, "вареники" and "варення" are not.
    private static func hasAdjective(_ word: String, _ stems: [String], except: Set<String> = []) -> Bool {
        !except.contains(word) && stems.contains { word.hasPrefix($0) && endings.contains(String(word.dropFirst($0.count))) }
    }

    private static func isPolishAdjective(_ word: String, _ stem: String) -> Bool {
        word.hasPrefix(stem) && ["y", "ego", "emu", "ym", "a", "ej", "e", "i", "ych", "ymi"].contains(String(word.dropFirst(stem.count)))
    }

    // MARK: Counting

    /// Whether a number and a noun can mean that many pieces. "5 котлет" counts, "200 курки" is missing its unit.
    ///
    /// After five and more, Ukrainian and Polish use the genitive plural, which rarely ends in a vowel, while an
    /// uncounted food ("200 рису", "150 ryżu") does.
    static func isCounted(_ value: Rational, _ word: String) -> Bool {
        guard value <= 40, word.count >= 2 else { return false }
        guard let number = value.intValue else { return value < 10 }
        let last = number % 10, isTeen = (11...14).contains(number % 100)
        if number <= 4 || (!isTeen && (1...4).contains(last)) { return true }
        if ["суші", "ківі", "авокадо", "манго", "роли", "канапе", "sushi", "kiwi"].contains(word) { return true }
        return !(word.last.map { "аяуюиіїеєоaeiouy".contains($0) } ?? true)
    }

    /// "Банан 120 г, 2 шт" is two bananas of 120 g. "Котлети 160 г, 2 шт" may weigh that much together.
    static func isSingular(_ word: String) -> Bool {
        guard let last = word.last else { return false }
        if ("a"..."z").contains(last) { return !"syi".contains(last) }
        return !"иії".contains(last) && !word.hasSuffix("ів")
            && !["яйця", "яєць", "яблука", "тістечка", "крильця", "стегна", "ребра"].contains(word)
    }
}
