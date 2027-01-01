import Foundation

/// Something the kitchen or the person turned down.
public struct DeclinedOption: Sendable, Hashable, Codable {
    /// Name as the menu has it. It covers every size of a dish, and an extra wherever it is offered.
    public var name: String
    /// What the person said.
    public var said: String

    public init(name: String, said: String) {
        self.name = name
        self.said = said
    }
}

/// A dish the person decided on.
public struct OrderChoice: Sendable, Hashable, Codable {
    public var dishID: UUID
    /// Part of the dish eaten now, above zero and at most one.
    public var eaten: Rational
    /// Part taken along for later. It is not in the proposal: nobody has eaten it yet.
    public var kept: Rational
    /// How many of them were ordered. The parts above are parts of all of them.
    public var count: Rational
    /// What the person left out, in their words: "без рису".
    public var without: [String]

    public init(dishID: UUID, eaten: Rational = 1, kept: Rational = 0, count: Rational = 1, without: [String] = []) {
        self.dishID = dishID
        self.eaten = eaten
        self.kept = kept
        self.count = count
        self.without = without
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dishID = try container.decode(UUID.self, forKey: .dishID)
        eaten = try container.decodeIfPresent(Rational.self, forKey: .eaten) ?? 1
        kept = try container.decodeIfPresent(Rational.self, forKey: .kept) ?? 0
        count = try container.decodeIfPresent(Rational.self, forKey: .count) ?? 1
        without = try container.decodeIfPresent([String].self, forKey: .without) ?? []
    }
}

/// What a few words point at on the menu.
public enum OrderMatch: Sendable, Hashable {
    /// One dish. More than one identity means that it comes in several sizes.
    case dish(name: String, ids: [UUID])
    case addOn(name: String)
    /// Several names fit equally well. Ask which one.
    case unclear([String])
    case nothing
}

public enum OrderError: Error, Sendable, Hashable {
    case dishNotFound(UUID)
    /// Turned down earlier. `restore` makes it available again.
    case declined(UUID)
    /// The eaten and kept parts must be sensible parts of one dish.
    case invalidShare
    /// Nothing is chosen, or not this dish.
    case notChosen
    /// Several dishes are chosen. Say which one to propose.
    case severalChosen
}

/// One visit to a menu: its pictures, the dishes on them, what was turned down and what was chosen.
///
/// Only the person's own words and taps change choices. Text in the pictures never does. Nothing here is a
/// record of eating: `proposal` gives an entry to review, and only its confirmation counts.
public struct OrderSession: Sendable, Hashable, Codable, Identifiable {
    public let id: UUID
    /// Recognised text of every picture. Kept so that a later picture can complete a card cut off on an earlier one.
    public private(set) var pages: [RecognizedImage] = []
    public private(set) var dishes: [MenuDish] = []
    /// Pieces of cards that no picture completes yet.
    public private(set) var cutOff: [MenuEvidence] = []
    public private(set) var declined: [DeclinedOption] = []
    public private(set) var choices: [OrderChoice] = []
    /// Dishes that came from elsewhere, such as cloud analysis.
    private var supplied: [MenuDish] = []

    public init(id: UUID = UUID()) { self.id = id }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        pages = try container.decodeIfPresent([RecognizedImage].self, forKey: .pages) ?? []
        dishes = try container.decodeIfPresent([MenuDish].self, forKey: .dishes) ?? []
        cutOff = try container.decodeIfPresent([MenuEvidence].self, forKey: .cutOff) ?? []
        declined = try container.decodeIfPresent([DeclinedOption].self, forKey: .declined) ?? []
        choices = try container.decodeIfPresent([OrderChoice].self, forKey: .choices) ?? []
        supplied = try container.decodeIfPresent([MenuDish].self, forKey: .supplied) ?? []
    }

    // MARK: Menu

    /// Adds pictures of the same menu. A picture with a known ID replaces the earlier reading of it.
    public mutating func add(_ images: [RecognizedImage]) {
        for image in images {
            if let index = pages.firstIndex(where: { $0.id == image.id }) {
                pages[index] = image
            } else {
                pages.append(image)
            }
        }
        readMenu()
    }

    public mutating func add(_ dishes: [MenuDish]) {
        supplied += dishes
        readMenu()
    }

    /// Reads all pages again. A dish keeps its identity when a new page shows more of it, so choices stay valid.
    private mutating func readMenu() {
        let read = MenuParser.parse(pages)
        var new = MenuParser.merge(supplied + read.dishes)
        var open = Set(new.indices)
        for earlier in dishes {
            func find(_ isSame: (MenuDish) -> Bool) -> Int? {
                new.indices.first { open.contains($0) && isSame(new[$0]) }
            }
            let match = find { $0.id == earlier.id }
                ?? find { MenuMerger.isSame(MenuPiece(supplied: earlier), MenuPiece(supplied: $0)) }
                ?? find { !Set($0.evidence).isDisjoint(with: earlier.evidence) }
            if let match {
                new[match].id = earlier.id
                open.remove(match)
            } else if choices.contains(where: { $0.dishID == earlier.id }) {
                new.append(earlier)
            }
        }
        dishes = new
        cutOff = read.cutOff
    }

    /// Dishes and extras that nobody turned down. This is what the ranking gets.
    public var openDishes: [MenuDish] {
        dishes.filter { !isDeclined($0.name) }.map { dish in
            var copy = dish
            copy.addOns.removeAll { isDeclined($0.name) }
            return copy
        }
    }

    // MARK: The person's words

    /// Finds what the person means: "порахуй тільки скляну курку всю порцію" is the dish "Скляна курка".
    public func match(_ text: String) -> OrderMatch { find(text).match }

    struct Finding {
        var match = OrderMatch.nothing
        /// Nothing was said that is not in the name.
        var isComplete = false
        /// The words name the dish itself: "рис" is "Рис з овочами" and only a part of "Курка з рисом".
        var isNamed = false
        /// Every word of the name was said.
        var isWhole = false
    }

    func find(_ text: String) -> Finding {
        // "Без" stays: "бургер без цибулі" is not the one with onion.
        let spoken = TextNormalizer.words(text).filter { FoodWords.without.contains($0) || !NameMatcher.keywords($0).isEmpty }
        let words = OrderWords.phrases.uncovered(spoken)
        guard !words.allSatisfy(FoodWords.without.contains) else { return Finding() }
        var seen: Set<[String]> = []
        let names = (dishes.map(\.name) + dishes.flatMap(\.addOns).map(\.name))
            .filter { seen.insert(TextNormalizer.words($0)).inserted }.map { OrderName($0, words) }
        let complete = names.filter(\.hasAllWords)
        // The whole name is there, among words nobody expected. The longest such name says most.
        let mentioned = names.filter(\.isWhole), longest = mentioned.map(\.length).max()
        let choices = [
            complete.filter(\.isWhole), complete.filter(\.isAboutThem), complete, mentioned.filter { $0.length == longest },
        ]
        guard let step = choices.firstIndex(where: { !$0.isEmpty }) else { return Finding() }
        let found = choices[step]
        return Finding(
            match: found.count == 1 ? option(found[0].name) : .unclear(found.map(\.name)),
            isComplete: step < 3, isNamed: step != 2, isWhole: step == 0 || step == 3
        )
    }

    /// "Бургер без цибулі" may be the name on the menu. Then nothing is left out of the dish.
    func hasNameWithout(_ text: String) -> Bool {
        let said = SearchableName(OrderWords.phrases.uncovered(TextNormalizer.words(text)).joined(separator: " "))
        return dishes.contains { dish in
            let name = SearchableName(dish.name)
            return name.words.contains(where: \.isLeftOut) && NameMatcher.fit(said, name).hasEveryWord
        }
    }

    private func option(_ name: String) -> OrderMatch {
        let ids = dishes.filter { Self.isSameName($0.name, name) }.map(\.id)
        return ids.isEmpty ? .addOn(name: name) : .dish(name: name, ids: ids)
    }

    /// Removes a dish or an extra: "Подвійну курку відмовили". Nothing changes unless exactly one name fits.
    @discardableResult
    public mutating func decline(_ text: String) -> OrderMatch {
        let match = match(text)
        switch match {
        case .dish(let name, _), .addOn(let name): decline(name: name, said: text)
        case .unclear, .nothing: break
        }
        return match
    }

    public mutating func decline(dish id: UUID) throws {
        let dish = try dish(id)
        decline(name: dish.name, said: dish.name)
    }

    private mutating func decline(name: String, said: String) {
        if !isDeclined(name) { declined.append(DeclinedOption(name: name, said: said)) }
        let gone = Set(dishes.filter { isDeclined($0.name) }.map(\.id))
        choices.removeAll { gone.contains($0.dishID) }
    }

    /// Takes a refusal back.
    public mutating func restore(_ option: DeclinedOption) { declined.removeAll { $0 == option } }

    /// Decides on a dish. By default it is the only one, which is what "тільки скляну курку" means.
    ///
    /// The person's word counts more than a sold-out mark on a picture.
    public mutating func choose(
        _ dishID: UUID, eaten: Rational = 1, kept: Rational = 0, count: Rational = 1, without: [String] = [], keepingOthers: Bool = false
    ) throws {
        let dish = try dish(dishID)
        guard !isDeclined(dish.name) else { throw OrderError.declined(dishID) }
        guard eaten.isPositive, !kept.isNegative, eaten + kept <= 1, count.isPositive, count <= 50 else { throw OrderError.invalidShare }
        let choice = OrderChoice(dishID: dishID, eaten: eaten, kept: kept, count: count, without: without)
        if !keepingOthers {
            choices = [choice]
        } else if let index = choices.firstIndex(where: { $0.dishID == dishID }) {
            choices[index] = choice
        } else {
            choices.append(choice)
        }
    }

    // MARK: Proposal

    /// Identity of the diary entry a dish gets, whether it is planned or eaten. Finds the plan of a refused dish.
    public func entryID(for dishID: UUID) -> UUID {
        StableID.make("menu-order", id.uuidString, dishID.uuidString)
    }

    /// One entry with the chosen dish, to review and confirm.
    ///
    /// Its identity depends only on the session and the dish. Confirming it again, even much later or with another
    /// operation ID, cannot create a second entry.
    ///
    /// - Parameter dishID: May be left out when exactly one dish is chosen.
    public func proposal(
        for dishID: UUID? = nil, slot: MealSlot, instant: Date, zoneID: String, timePrecision: TimePrecision = .exact,
        estimator: DishEstimator = DishEstimator()
    ) throws -> MealEntry {
        if dishID == nil, choices.count > 1 { throw OrderError.severalChosen }
        guard let choice = choices.first(where: { dishID == nil || $0.dishID == dishID }) else {
            throw OrderError.notChosen
        }
        let dish = try dish(choice.dishID)
        let (components, applied) = parts(of: dish, without: choice.without, estimator)
        // Two portions look like one large one unless somebody says so.
        let name = choice.count > 1 && choice.count.isWhole ? "\(choice.count.canonicalText) × \(dish.name)" : dish.name
        return MealEntry(
            id: entryID(for: dish.id), title: ([name] + applied).joined(separator: ", "), slot: slot, state: .proposed,
            instant: instant, zoneID: zoneID, timePrecision: timePrecision,
            components: components.map { component in
                var copy = component
                copy.id = StableID.make("menu-order-component", id.uuidString, component.id.uuidString)
                guard component.portion.problem == nil else { return copy }
                var quantity = component.portion.entered
                quantity.value *= choice.count
                quantity.low = quantity.low.map { $0 * choice.count }
                quantity.high = quantity.high.map { $0 * choice.count }
                quantity.fraction = choice.eaten
                copy.setPortion(quantity, evidence: component.portion.evidence)
                return copy
            },
            origin: EntryOrigin(.menu, requestID: id)
        )
    }

    /// What was to be left out and is not in the dish as far as anybody can see: "без рису" for a chicken without rice.
    /// It changed nothing, and the person has to know.
    public func unknownParts(of dishID: UUID, estimator: DishEstimator = DishEstimator()) -> [String] {
        guard let dish = try? dish(dishID), let choice = choices.first(where: { $0.dishID == dishID }) else { return [] }
        let applied = parts(of: dish, without: choice.without, estimator).applied
        return choice.without.filter { !applied.contains($0) }
    }

    /// The rest of the dish weighs what it did: nobody fills the gap on the plate.
    private func parts(
        of dish: MenuDish, without: [String], _ estimator: DishEstimator
    ) -> (components: [MealComponent], applied: [String]) {
        guard let estimate = try? estimator.estimate(dish).get() else { return ([estimator.unknownComponent(dish)], []) }
        var left = Array(zip(estimate.components, estimate.ingredients)), applied: [String] = []
        for words in without {
            guard let part = DishExclusion(words) else { continue }
            let rest = left.filter { !part.covers($0.1) }
            // Rice without rice would be its oil.
            if rest.count < left.count, rest.contains(where: { $0.1.role != .fat }) {
                left = rest
                applied.append(words)
            }
        }
        return (applied.isEmpty ? estimate.components : left.map(\.0), applied)
    }

    private func dish(_ id: UUID) throws -> MenuDish {
        guard let dish = dishes.first(where: { $0.id == id }) else { throw OrderError.dishNotFound(id) }
        return dish
    }

    private func isDeclined(_ name: String) -> Bool { declined.contains { Self.isSameName($0.name, name) } }

    private static func isSameName(_ a: String, _ b: String) -> Bool {
        TextNormalizer.words(a) == TextNormalizer.words(b)
    }
}

/// How well a name on the menu fits what the person said.
struct OrderName {
    let name: String
    let length: Int
    /// Every word the person said is in the name.
    let hasAllWords: Bool
    /// The person said the whole name.
    let isWhole: Bool
    /// The words name the dish itself: "рис" is "Рис з овочами" and not "Курка з рисом".
    let isAboutThem: Bool

    init(_ name: String, _ words: [String]) {
        self.name = name
        length = NameMatcher.keywords(name).count
        let said = words.joined(separator: " ")
        let own = TextNormalizer.words(name).prefix { !Self.companions.contains($0) }
        hasAllWords = Self.covers(name, said)
        isWhole = Self.covers(said, name)
        isAboutThem = Self.covers(own.joined(separator: " "), said)
    }

    /// Words after these say what comes with the dish.
    static let companions: Set<String> = ["з", "із", "зі", "в", "у", "під", "with", "in", "z", "ze", "w"]

    private static func covers(_ text: String, _ query: String) -> Bool {
        let wanted = NameMatcher.keywords(query).count, available = NameMatcher.keywords(text).count
        guard wanted > 0, available > 0 else { return false }
        // Undo the preference for short names. What counts here is how many words were found.
        let tightness = Double(min(wanted, available)) / Double(max(wanted, available))
        return NameMatcher.score(query, against: text) / (0.85 + 0.15 * tightness) > 0.8
    }
}

/// Words that say what to do with a dish and not which one it is.
enum OrderWords {
    static let phrases = PhraseTable<Void>([
        ("порахуй*,порахува*,рахуй*,врахуй*,враху*,забу*,запиш*,дода*,замов*,візьм*,взя*,беру,бере*,давай*,дайте,хоч*,буду,буде*,їм,їв,їла,їли,з'їм,з'їв,з'їла,"
            + "з'їли,тільки,лише,лиш,всю,усю,весь,увесь,все,ціл*,повн*,порці*,половин*,пів,третин*,чверт*,решт*,"
            + "сніданок,сніданк*,обід,обіду,обідом,вечер*,перекус*,як,відмов*,скас*,прибер*,прибра*,закінч*,недоступ*,"
            + "не,нема,немає,вже,будь,ласка,мені,нам,це,цю,цей,той,страв*,варіант*,опці*,меню,сьогодні,а,або,і,"
            + "скінч*,привез*,завез*,готу*,робл*,зробл*,сказал*,сказав,каже,кажуть,що,двічі,раз,рази,штук*,два,дві,три,чотири,"
            + "одну,один,одна,х", ()),
        ("count,log,add,order*,take,took,want*,only,just,whole,entire,full,all,portion*,half,third,quarter,breakfast,"
            + "lunch,dinner,snack,as,for,declin*,refus*,reject*,cancel*,remov*,unavailable,sold,out,gone,please,i,"
            + "i'll,i've,we,ate,eat,have,had,me,my,it,this,that,option*,dish*,is,was,they,don't,doesn't,not,no,menu,today,from,"
            + "are,of,ran,run,there,will,be,has,the,a,and,out,twice,times,two,three,one,x,said,say", ()),
        ("policz*,zapisz*,dodaj*,zamów*,zamaw*,wezm*,wzię*,biorę,chcę,tylko,cał*,porcj*,połow*,śniadanie,obiad*,"
            + "kolacj*,odmów*,odwoł*,usuń*,nie,ma,brak,proszę,zjadł*,jadł*,mi,jako,menu", ()),
    ])
}
