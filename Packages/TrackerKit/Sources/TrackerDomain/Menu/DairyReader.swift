/// Reads what a dish text says about dairy. It can find a reason to be careful. It can never find proof
/// of safety: only an explicit statement on the menu counts as "without".
enum DairyReader {
    private enum Hint: Sendable, Equatable {
        case contains, possible, harmless
        /// `isAdjective`: "безлактозний" speaks for the word next to it, "без лактози" can stand on its own.
        case claim(Claim, isAdjective: Bool)
    }

    private enum Claim: Sendable { case lactoseFree, dairyFree }

    private static let phrases = PhraseTable<Hint>([
        ("сир,сиру,сиром,сири,сирі,сирів,сирами,сирн*,сирник*,моцарел*,пармезан*,фета,фети,фету,фетою,бринз*,чедер*,"
            + "чеддер*,гауд*,горгонзол*,рікот*,маскарпоне,сулугун*,халумі,камамбер*,брі,дорблю,філадельфі*,чізбургер*,"
            + "чізкейк*,вершк*,сметан*,молок*,молоч*,кисломолочн*,йогурт*,кефір*,ряжанк*,бешамел*,творог*,творож*,морозив*,"
            + "тірамісу,масло,масла,маслом,маслі,масляні,гхі,капучино,капучіно,лате,латте,раф,флет вайт*,мілкшейк*,мілк-шейк*,"
            + "мілк шейк*", .contains),
        ("крем-чіз*,крем чіз*,крем-сир*,бурат*,буррат*,страчател*,страчетел*,дор блю,дор-блю,пекорін*,грана падано,пармідж*,рикот*,рокфор*,"
            + "халлум*,халум*,сливк*,сливок,сливочн*,айран*,згущ*,сгущ*,сирок,сирка,сирком,сирків,раклет*,пломбір*,філа,філу,філою,"
            + "адигейськ*,едам,едаму,ементал*,емментал*,маасдам*,масдам*,проволон*,грюєр*,блю-чіз*,блю чіз*,чіз,чізі,креметт*,крем-фреш,"
            + "крем фреш,дзадзик*,цацик*,тцатцик*,маслянк*,сироватк*,казеїн*,лактоза,лактози,лактозу,голландськ* соус*,соус* голландськ*,"
            + "голандськ* соус*,соус* голандськ*,голландез*,альфредо,капрез*,хачапур*,чізстейк*,крем-брюле,крем брюле,панакот*,панна кот*,"
            + "панна-кот*", .contains),
        ("cheese*,cheeseburger*,cream*,creamy,butter,buttery,buttermilk,milk*,yogurt*,yoghurt*,mozzarella,parmesan*,"
            + "feta,cheddar*,gouda,ricott*,mascarpone,halloumi,brie,custard,latte,cappuccino,ghee,tiramisu,burrat*,stracciatell*,"
            + "gorgonzol*,roquefort*,pecorin*,parmigian*,grana padano,gruyere*,gruyère*,emmental*,edam,provolone,camembert*,raclett*,"
            + "ice-cream,gelato,whey,casein*,lactose,ayran,kefir*,tzatziki,alfredo,bechamel,béchamel,hollandaise*,creme brulee,"
            + "crème brûlée,creme fraiche,crème fraîche,panna cotta,caprese,curd,paneer,flat white*", .contains),
        ("ser,sera,serem,sery,serów,serow*,sernik*,śmietan*,mlek*,mleczn*,masło,masła,masłem,maślan*,jogurt*,twaróg,"
            + "twarog*,mozzarell*,parmezan*,bryndz*,lody,serek,serka,serkiem,serki,oscyp*,maślank*,ementaler*,kazein*,laktoza,laktozy,"
            + "serwatk*,sos* holendersk*,mizeri*", .contains),
        ("соус*,заправк*,крем-суп*,крем суп*,пюре,омлет*,панір*,панко,клярі,кляр,млинц*,оладк*,десерт*,торт*,булочк*,"
            + "піц*,цезар*,карбонар*,лазан*,різот*,ризот*,тартар*,песто,ранч*,бургер*,бефстроганов*,жульєн*,мусак*,запіканк*,круасан*,"
            + "вафл*,смузі,какао,заварн* крем*,крем* заварн*", .possible),
        ("sauce*,dressing*,mash*,puree,purée,omelet*,breaded,pancake*,dessert*,cake*,pizza*,caesar*,carbonara,lasagn*,"
            + "risotto*,tartar*,pesto,ranch,burger*,curry,stroganoff,moussaka,casserole*,croissant*,waffle*,smoothie*,cocoa", .possible),
        ("sos,sosem,sosie,sosy,sosu,zupa krem,omlet*,panier*,naleśnik*,ciast*,cezar*,lazani*,burger*", .possible),
        // Look-alikes that hold no dairy.
        ("кокосов* молок*,кокосов* вершк*,мигдальн* молок*,вівсян* молок*,соєв* молок*,рослинн* молок*,"
            + "рослинн* вершк*,рослинн* сир,оливков* масл*,соняшников* масл*,рослинн* масл*,кунжутн* масл*,"
            + "арахісов* масл*,кокосов* масл*,маслин*,соєв* соус*,соус* теріякі,томатн* соус*,соус* соєв*,"
            + "соус* томатн*,устричн* соус*,без сиру,без молока,без соусу,без сметани,веган* опці*,веган* варіант*",
         .harmless),
        ("coconut milk,coconut cream,almond milk,oat milk,soy milk,peanut butter,vegan option*,soy sauce*,"
            + "teriyaki sauce*,tomato sauce*,oyster sauce*,no cheese,without cheese,no milk,without milk,no sauce,"
            + "without sauce",
         .harmless),
        ("mlek* kokosow*,mlek* migdałow*,mlek* owsian*,mlek* sojow*,masł* orzechow*,sos* sojow*,sos* teriyaki,"
            + "sos* pomidorow*,bez sera,bez mleka,bez sosu", .harmless),
        ("безлактозн*,lactose-free,lactose free,bezlaktozow*", .claim(.lactoseFree, isAdjective: true)),
        ("без лактози,не містить лактоз*,no lactose,bez laktozy", .claim(.lactoseFree, isAdjective: false)),
        ("веган*,vegan*,dairy-free,dairy free,non-dairy,plant-based,wegańsk*,wegan*",
         .claim(.dairyFree, isAdjective: true)),
        // "Без молока" is missing here on purpose: porridge without milk can still have butter in it.
        ("без молочн*,не містить молок*,не містить молоч*,bez nabiału", .claim(.dairyFree, isAdjective: false)),
    ])

    /// "Веганська страва" says as much as "веган".
    private static let general = PhraseTable<Void>([
        ("страв*,продукт*,інгредієнт*,повністю,dish*,product*,ingredient*,fully,dani*,produkt*,składnik*", ()),
    ])

    static func read(name: String, details: String?) -> MenuDairy {
        var findings = Findings()
        findings.read(name, isName: true)
        if let details {
            // "Може містити сліди молока" is a warning, not an ingredient.
            let (listed, traces) = cautionCues.lazy.compactMap { cue in
                details.range(of: cue, options: .caseInsensitive).map { (details[..<$0.lowerBound], details[$0.upperBound...]) }
            }.first ?? (details[...], "")
            findings.read(String(listed), isName: false)
            findings.read(String(traces), isName: false, areTraces: true)
        }
        if let numbered = AllergenNumbers.milk(in: [name, details].compactMap(\.self).joined(separator: ", ")) { findings.add(numbered) }
        // A list of ingredients without dairy says a little. A name alone says nothing.
        return findings.result(hasList: details?.contains(",") == true)
    }

    private static let cautionCues = ["може містити", "можуть бути сліди", "можливі сліди", "may contain", "traces of", "może zawierać"]

    private struct Findings {
        private var contains: [String] = [], possible: [String] = [], lactoseFreeItems: [String] = []
        /// What the menu says about the whole dish.
        private var claims: [Claim: String] = [:]

        /// A few words that belong together, such as "безлактозним сиром" in "тост з безлактозним сиром".
        private struct Phrase {
            let words: [String]
            let matches: [PhraseTable<Hint>.Match]
            /// First words of the name or of an item on the list.
            let isLead: Bool
            let isAlone: Bool

            /// "Веганський безлактозний боул" makes two. The stronger one counts.
            var claim: (claim: Claim, isAdjective: Bool, words: Range<Int>)? {
                let all = matches.compactMap { match -> (claim: Claim, isAdjective: Bool, words: Range<Int>)? in
                    guard case .claim(let claim, let isAdjective) = match.value else { return nil }
                    return (claim, isAdjective, match.words)
                }
                return all.first { $0.claim == .dairyFree } ?? all.first
            }

            func text(_ range: Range<Int>) -> String { words[range].joined(separator: " ") }
        }

        mutating func add(_ hint: String) { contains.append(hint) }

        mutating func read(_ text: String, isName: Bool, areTraces: Bool) {
            guard areTraces else { return read(text, isName: isName) }
            var traces = Findings()
            traces.read(text, isName: isName)
            possible += traces.contains + traces.possible
        }

        mutating func read(_ text: String, isName: Bool) {
            for (index, part) in text.split(whereSeparator: { ",;:.•·|+&\n()/!?".contains($0) }).enumerated() {
                let pieces = TextNormalizer.words(String(part)).split(whereSeparator: DishLexicon.connectives.contains)
                let items = pieces.enumerated().map { position, words in
                    Phrase(
                        words: Array(words), matches: phrases.matches(in: Array(words)), isLead: position == 0,
                        isAlone: pieces.count == 1
                    )
                }
                for item in items {
                    // "Безлактозне капучино з вершками" promises nothing about the cream.
                    let hasOtherDairy = items.contains { other in
                        !other.isLead && other.claim == nil && other.matches.contains { $0.value == .contains }
                    }
                    read(item, isDishName: isName && index == 0 && item.isLead && !hasOtherDairy)
                }
            }
        }

        private mutating func read(_ item: Phrase, isDishName: Bool) {
            guard let (claim, isAdjective, claimed) = item.claim else {
                contains += item.matches.filter { $0.value == .contains }.map { item.text($0.words) }
                possible += item.matches.filter { $0.value == .possible }.map { item.text($0.words) }
                return
            }
            let others = Array(item.words[..<claimed.lowerBound] + item.words[claimed.upperBound...])
            let isAboutDish = isDishName
                || item.isLead && (isAdjective
                    ? others.isEmpty && item.isAlone || general.coversAll(others) : claimed.lowerBound == 0)
            if isAboutDish {
                claims[claim] = claims[claim] ?? item.text(claimed)
            } else if claim == .lactoseFree {
                lactoseFreeItems.append(item.words.joined(separator: " "))
            }
        }

        func result(hasList: Bool) -> MenuDairy {
            func dairy(_ status: DairyStatus, _ hints: [String], isStatedDairyFree: Bool = false) -> MenuDairy {
                MenuDairy(
                    status, isStatedDairyFree: isStatedDairyFree, hints: unique(hints),
                    lactoseFreeItems: unique(lactoseFreeItems)
                )
            }
            // A vegan dish with cream is a contradiction. The cream counts.
            if contains.isEmpty, let claim = claims[.dairyFree] {
                return dairy(.notListed, [claim], isStatedDairyFree: true)
            }
            if let claim = claims[.lactoseFree] { return dairy(.lactoseFree, [claim]) }
            if !contains.isEmpty { return dairy(.explicit, contains) }
            if !possible.isEmpty { return dairy(.possible, possible) }
            if !lactoseFreeItems.isEmpty { return dairy(.lactoseFree, lactoseFreeItems) }
            return dairy(hasList ? .notListed : .unknown, [])
        }
    }

    private static func unique(_ words: [String]) -> [String] {
        var seen: Set<String> = []
        return words.filter { seen.insert($0).inserted }
    }
}
