/// What a stretch of label text is about. Keeps "cukier, sól" in the ingredients apart from the nutrition table.
enum LabelTopic: Sendable, Hashable {
    case none, nutrition, ingredients, mayContain, contains
    case netContent, drainedWeight, servingSize, servingCount
    /// Storage, dates, producer, directions.
    case unrelated

    /// Topics that state one number and end with it.
    var isMeasure: Bool { [.netContent, .drainedWeight, .servingSize, .servingCount].contains(self) }
}

struct LabelPassage: Sendable {
    struct Part: Sendable {
        let line: Int
        var tokens: Range<Int>
    }

    let topic: LabelTopic
    let block: Int
    var parts: [Part] = []
    /// Number of tokens in the words that announced the topic: "Masa netto".
    var introduction = 0
}

/// Cuts every paragraph of a label into passages about one topic.
struct LabelPassages: Sendable {
    private(set) var all: [LabelPassage] = []
    private var topics: [[LabelTopic]]

    init(_ layout: LabelLayout) {
        topics = layout.lines.map { Array(repeating: .none, count: $0.tokens.count) }
        for (number, block) in layout.blocks.enumerated() { read(block, number, layout) }
    }

    func topic(_ line: Int, _ token: Int) -> LabelTopic { topics[line][token] }

    private mutating func read(_ block: [Int], _ number: Int, _ layout: LabelLayout) {
        var current = LabelPassage(topic: .none, block: number)
        var hasNumber = false
        func isFinished(after token: TextToken, next: TextToken?) -> Bool {
            if current.topic == .none || current.topic == .nutrition { return false }
            // The next line is the next statement, unless it is running text such as the ingredients.
            if current.topic.isMeasure { return next == nil || (hasNumber && token.isSymbol([".", ";", ","])) }
            return token.isSymbol([".", ";"]) && (next == nil || next?.isCapitalized == true)
        }
        for (position, line) in block.enumerated() {
            let tokens = layout.lines[line].tokens
            var index = 0
            if current.topic == .ingredients || current.topic == .mayContain, Self.startsBasis(tokens),
               block[position...].prefix(2).contains(where: { Self.namesNutrient(layout.lines[$0].tokens) }) {
                close(&current)
                current = LabelPassage(topic: .nutrition, block: number)
                hasNumber = false
            }
            while index < tokens.count {
                var end = index + 1
                if let start = Self.start(tokens, at: index) {
                    // "Masa netto po odsączeniu" goes on where "masa netto" would have stopped.
                    close(&current)
                    current = LabelPassage(topic: start.topic, block: number, introduction: start.length)
                    hasNumber = false
                    end = index + start.length
                }
                hasNumber = hasNumber || tokens[index..<end].contains { $0.kind == .number }
                Self.append(line, index..<end, to: &current)
                if isFinished(after: tokens[end - 1], next: end < tokens.count ? tokens[end] : nil) {
                    close(&current)
                    current = LabelPassage(topic: .none, block: number)
                }
                index = end
            }
        }
        close(&current)
    }

    private static func append(_ line: Int, _ tokens: Range<Int>, to passage: inout LabelPassage) {
        if let last = passage.parts.last, last.line == line {
            passage.parts[passage.parts.count - 1].tokens = last.tokens.lowerBound..<tokens.upperBound
        } else {
            passage.parts.append(.init(line: line, tokens: tokens))
        }
    }

    private mutating func close(_ passage: inout LabelPassage) {
        guard !passage.parts.isEmpty else { return }
        for part in passage.parts { for token in part.tokens { topics[part.line][token] = passage.topic } }
        all.append(passage)
    }

    // MARK: Words that announce a topic

    private struct Opening {
        let topic: LabelTopic
        let words: [String]
    }

    /// Longest first, so "masa netto po odsączeniu" is not read as "masa netto".
    private static let openings: [Opening] = [
        (LabelTopic.nutrition, """
            wartosc* odzywcz*|skladnik* odzywcz*|informacj* zywieniow*|харчов* цінн*|поживн* цінн*|харчов* та енергетичн*|\
            поживн* та енергетичн*|енергетичн* цінн*|пищев* ценн*|энергетическ* ценн*|nutrition|nutritional|supplement facts|\
            typical values|average values|wartosc* energetyczn*|skladnik* aktywn*|активн* речовин*|активн* компонент*|\
            active ingredient*
            """),
        (.ingredients, "skladniki|sklad|ingredients|склад|інгредієнти|состав|ингредиенты"),
        (.mayContain, """
            moze zawierac|moga wystapic|може містити|можуть бути сліди|можливий вміст|можливі сліди|may contain|may also contain|\
            может содержать|возможны следы|w zakladzie|na linii|in a facility|in a factory|на підприємстві|на обладнанні
            """),
        (.contains, "zawiera|містить|contains|alergeny|алергени|allergens|содержит"),
        (.netContent, """
            opakowanie|opakowanie zawiera|zawartosc opakowania|упаковка|упаковка містить|вміст упаковки|pack contains|\
            package contains|masa netto|waga netto|netto|masa|waga|zawartosc netto|objetosc|objetosc netto|pojemnosc|\
            маса нетто|вага нетто|нетто|маса|вага|об'єм|масса нетто|вес нетто|масса|объем|net|net wt|net weight|net content|net contents|net volume
            """),
        (.drainedWeight, """
            masa netto po odsaczeniu|masa po odsaczeniu|waga netto po odsaczeniu|waga po odsaczeniu|po odsaczeniu|\
            masa netto po odcieku|masa po odcieku|waga po odcieku|po odcieku|masa odsaczona|drained|drained weight|\
            net drained weight|drained net weight|маса без рідини|маса нетто без рідини|без рідини|маса без розсолу|без розсолу|\
            маса без заливки|маса основного продукту|маса основної сировини|маса сухого залишку|масса основного продукта
            """),
        (.servingSize, """
            wielkosc porcji|rozmiar porcji|masa porcji|zalecana porcja|sugerowana porcja|porcja|porcja dzienna|dzienna porcja|\
            розмір порції|вага порції|маса порції|рекомендована порція|порція|добова порція|serving size|размер порции|порция
            """),
        (.servingCount, """
            liczba porcji|ilosc porcji|porcji w opakowaniu|кількість порцій|порцій в упаковці|порцій у упаковці|\
            servings per container|servings per pack|servings per package|number of servings|количество порций
            """),
        (.unrelated, """
            przechowywac|przechowywanie|warunki przechowywania|najlepiej spozyc|nalezy spozyc|spozyc do|termin|producent|\
            wyprodukowano|dystrybutor|importer|sposob uzycia|sposob przygotowania|przygotowanie|stosowanie|зберігати|\
            умови зберігання|краще спожити|спожити до|вжити до|термін|строк|виробник|вироблено|імпортер|спосіб приготування|\
            спосіб вживання|спосіб застосування|рекомендації|store|storage|keep|best before|use by|manufactured|distributed|\
            directions|preparation|хранить|срок|изготовитель|производитель|способ приготовления
            """),
    ].flatMap { topic, list in
        list.split(separator: "|").map { Opening(topic: topic, words: $0.split(separator: " ").map(String.init)) }
    }.sorted { $0.words.count > $1.words.count }

    private static func start(_ tokens: [TextToken], at index: Int) -> (topic: LabelTopic, length: Int)? {
        if startsEnergy(tokens, at: index) { return (.nutrition, 1) }
        guard tokens[index].kind == .word, let opening = openings.first(where: { opening in
            let end = index + opening.words.count
            return end <= tokens.count && zip(tokens[index..<end], opening.words).allSatisfy {
                $0.kind == .word && MeasureLexicon.matches($0.folded, $1)
            }
        }) else { return nil }
        let end = index + opening.words.count
        guard accepts(opening.topic, tokens, from: end, isShort: opening.words.count == 1) else { return nil }
        // "Nie zawiera mleka" stays in one piece, so that the denial is not lost.
        if opening.topic == .contains, index > 0, tokens[index - 1].isWord(["nie", "не", "not"]) { return nil }
        return (opening.topic, opening.words.count)
    }

    private static func accepts(_ topic: LabelTopic, _ tokens: [TextToken], from end: Int, isShort: Bool) -> Bool {
        let next = tokens[end...].prefix(5)
        switch topic {
        case .ingredients:
            // "Składniki mineralne" and "Склад на 1 капсулу" are headings of the nutrition table.
            let other = ["mineral", "odzywcz", "aktywn", "мінеральн", "активн", "поживн", "минеральн"]
            guard let first = next.first else { return true }
            let isBasis = first.isWord(["na", "w", "на", "в", "у"]) && next.dropFirst().first?.kind == .number
            return first.kind != .number && !isBasis && !other.contains(where: first.folded.hasPrefix)
        case .netContent where isShort:
            // "Masa kakaowa" is an ingredient.
            return next.isEmpty || next.contains { $0.kind == .number }
        case .servingSize:
            return next.isEmpty || next.contains { $0.kind == .number }
        default:
            return true
        }
    }

    /// "На 100 г: 53 ккал" or "100 г продукту містить" at the beginning of a line. Small packs print it right after the
    /// ingredients, without a heading and often without a full stop.
    private static func startsBasis(_ tokens: [TextToken]) -> Bool {
        let isIntroduced = tokens.first?.isWord(["на", "в", "у", "w", "na", "per", "in"]) == true
        let rest = tokens.dropFirst(isIntroduced ? 1 : 0)
        guard let number = rest.first, number.value == 100, LabelLexicon.measure(tokens, at: rest.startIndex + 1)?.isWeightOrVolume == true
        else { return false }
        return isIntroduced || rest.dropFirst(2).prefix(2).contains { token in
            ["продукт", "produkt", "product", "містит", "zawiera", "contain"].contains(where: token.folded.hasPrefix)
        }
    }

    private static func namesNutrient(_ tokens: [TextToken]) -> Bool {
        tokens.indices.contains { LabelLexicon.name(tokens, at: $0)?.nutrient != nil }
    }

    /// "Енергія 544 кДж" starts the nutrition facts even when nothing announced them.
    private static func startsEnergy(_ tokens: [TextToken], at index: Int) -> Bool {
        guard let name = LabelLexicon.name(tokens, at: index), name.nutrient == .energy,
              LabelLexicon.unit(tokens[index].text) == nil else { return false }
        let next = tokens[(index + 1)...].prefix(8)
        let hasUnit = next.contains { $0.kind == .word && LabelLexicon.unit($0.text)?.isEnergy == true }
        return hasUnit && next.contains { $0.kind == .number }
    }
}

extension NutrientUnit {
    var isEnergy: Bool { self == .kcal || self == .kJ }
}
