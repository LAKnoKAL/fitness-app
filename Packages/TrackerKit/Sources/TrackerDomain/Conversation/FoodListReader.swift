import Foundation

/// Reads "200 г риби, 2 скибки хліба і чай" as three foods.
enum FoodListReader {
    static func read(_ text: String) -> [NamedFood] {
        let reader = FoodClauses(text)
        var list = FoodList(text)
        var end = text.startIndex
        for clause in reader.clauses {
            for (position, part) in reader.parts(of: clause).enumerated() {
                let read = reader.read(part, isAddition: position > 0)
                list.add(read, separatedBy: position == 0 ? String(text[end..<part.range.lowerBound]) : ",")
                end = part.range.upperBound
            }
        }
        return list.finished()
    }
}

/// One part of a message with everything the parsers found in it.
private struct FoodClause {
    enum Statement {
        case amount(QuantityMention), number(QuantityReading.BareNumber), nutrient(QuantityReading.StatedNutrient)

        var range: Range<String.Index> {
            switch self {
            case .amount(let mention): mention.range
            case .number(let number): number.range
            case .nutrient(let nutrient): nutrient.range
            }
        }
    }

    var name: String
    let range: Range<String.Index>
    /// In the order they were said.
    let statements: [Statement]
    /// "З'їв", "їм", "had"
    let verbs: [String.Index]
    /// "Курка і рис, по 100 г": for each of several foods.
    let isForEach: Bool
    /// "200 г компоту", "тарілка борщу"
    let unitBefore: MeasureUnit?
    let isWhole: Bool
    let isWeighedWithBones: Bool
    let isIngredient: Bool
    let isRest: Bool
    let isPartOpen: Bool
    let saysTotal: Bool
    let fatPercentage: Rational?

    var amounts: [QuantityMention] { statements.compactMap { if case .amount(let mention) = $0 { mention } else { nil } } }
    var hasNutrients: Bool { statements.contains { if case .nutrient = $0 { true } else { false } } }
    /// "Залишив 100 г рису", "рис не доїв"
    var isAboutLeftovers: Bool {
        statements.isEmpty ? isPartOpen : statements.allSatisfy { statement in
            switch statement {
            case .amount(let mention): mention.deduction != nil
            case .number(let number): number.deduction != nil
            case .nutrient: false
            }
        }
    }
    /// "По 3 в упаковці", "упаковка 300 г"
    var isAboutPack: Bool {
        !statements.isEmpty && statements.count == amounts.count
            && amounts.allSatisfy { $0.role == .packageNet || $0.role == .perPackageCount }
    }
}

/// Cuts a message into clauses and those into foods: dictated lists have no commas.
private struct FoodClauses {
    let clauses: [Range<String.Index>]
    private let text: String
    private let tokens: TokenizedText
    private let meals: [Range<Int>]
    private let reading: QuantityReading

    init(_ text: String) {
        self.text = text
        reading = QuantityParser.parse(text)
        tokens = TokenizedText(text)
        let moments = MomentLexer.pieces(in: tokens)
        meals = moments.filter { $0.meanings.contains { if case .meal = $0 { true } else { false } } }.map(\.tokens)
        clauses = ClauseSplitter.clauses(of: tokens.tokens, keeping: moments.map(\.tokens)).map(tokens.sourceRange)
    }

    /// One food of a clause.
    struct Part {
        var range: Range<String.Index>
        /// "Салат з 2 огірків": what the food before it is made of.
        var isIngredient = false
    }

    /// "Борщ 350 г зі сметаною 20 г" and "курка 150 рис 200" name two foods without a comma. "Скибка хліба 30 г" names one.
    func parts(of clause: Range<String.Index>) -> [Part] {
        let amounts = (reading.mentions.filter { $0.role == .consumed && !$0.quantity.isShare }.map(\.range)
            + reading.bareNumbers.filter { $0.deduction == nil }.map(\.range))
            .filter { clause.contains($0.lowerBound) }.sorted { $0.lowerBound < $1.lowerBound }
        var starts = additions(in: clause)
        if amounts.count > 1 {
            let startsWithAmount = !text[clause.lowerBound..<amounts[0].lowerBound].contains(where: \.isLetter)
            starts += (startsWithAmount ? amounts.dropFirst().map(\.lowerBound) : amounts.dropLast().map(\.upperBound))
                .map { Part(range: $0..<clause.upperBound) }
        }
        starts.sort { $0.range.lowerBound < $1.range.lowerBound }
        var parts = [Part(range: clause)]
        for start in starts {
            // "Банан 120 г 2 шт яблуко 100 г": an amount without a name goes on about the food before it.
            let last = parts.count - 1, end = starts.first { $0.range.lowerBound > start.range.lowerBound }?.range.lowerBound ?? clause.upperBound
            guard !words(in: start.range.lowerBound..<end).isEmpty else { continue }
            parts[last].range = parts[last].range.lowerBound..<start.range.lowerBound
            parts.append(start)
        }
        // "150 г 2 яйця" is one food. In "30 г на 300 мл води" the first amount is of something else.
        let isNamed = !words(in: parts[0].range).isEmpty, link = TextNormalizer.words(String(text[parts[0].range])).last ?? ""
        return isNamed || ["на", "в", "у", "in", "into", "na", "w"].contains(link) ? parts : [Part(range: clause)]
    }

    /// Where "з" starts a food of its own: "чай з 2 ложками цукру", "2 скибки хліба з маслом 10 г". "Вареники з картоплею 250 г" and
    /// "200 г курки з рисом" stay one dish.
    private func additions(in clause: Range<String.Index>) -> [Part] {
        let links = tokens.tokens.indices.filter { FoodList.with.contains(tokens.tokens[$0].folded) }.map { tokens.sourceRange($0..<$0 + 1) }
            .filter { clause.contains($0.lowerBound) }
        return links.enumerated().compactMap { position, link in
            let end = position + 1 < links.count ? links[position + 1].lowerBound : clause.upperBound
            let names = words(in: link.upperBound..<end), amounts = reading.mentions.filter { mention in
                (link.upperBound..<end).contains(mention.range.lowerBound) && mention.deduction == nil && [.consumed, .unclear].contains(mention.role)
            }
            guard let name = names.first, let amount = amounts.first, !words(in: clause.lowerBound..<link.lowerBound).isEmpty else { return nil }
            let addition = Part(range: link.lowerBound..<clause.upperBound)
            guard text[link.upperBound..<amount.range.lowerBound].contains(where: \.isLetter) else {
                // "З двох яєць" is made of them, "з двома яйцями" comes with them. A weight behind it is of the whole: "омлет з 3 яєць 150 г".
                let isWith = text[link].lowercased() == "with" || FoodList.isInstrumental(name)
                guard amount.quantity.unit == .piece, !isWith else { return addition }
                let head = words(in: clause.lowerBound..<link.lowerBound).last ?? ""
                return amounts.count == 1 || FoodWords.isFriedEggs(head) ? Part(range: addition.range, isIngredient: true) : nil
            }
            // Ten grams are the butter, not the sandwiches with it.
            let quantity = amount.quantity, isSmall = quantity.unit.needsCalibration || (quantity.unit == .gram && quantity.value <= 20)
                || (quantity.unit == .milliliter && quantity.value <= 50)
            return isSmall && names.contains(where: FoodWords.isCondiment) ? addition : nil
        }
    }

    private func words(in part: Range<String.Index>) -> [String] {
        reading.names.filter { part.contains($0.lowerBound) }.map { String(text[$0]) }
    }

    func read(_ entire: Part, isAddition: Bool) -> FoodClause {
        let part = entire.range
        let inside = tokens.tokens.indices.filter { part.overlaps(tokens.sourceRange($0..<$0 + 1)) }
        var mentions = reading.mentions.filter { part.overlaps($0.range) }
        // "2 скибки хліба з маслом 10 г": seen from the butter alone nothing is unclear.
        if isAddition, let first = mentions.first, first.role == .unclear, first.deduction == nil, [.gram, .milliliter].contains(first.quantity.unit) {
            mentions[0].role = .consumed
        }
        let statements = (mentions.map(FoodClause.Statement.amount) + (reading.bareNumbers.map(FoodClause.Statement.number)
            + reading.nutrients.map(FoodClause.Statement.nutrient)).filter { part.overlaps($0.range) })
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
        var name = name(in: part, isAddition: isAddition)
        let hasNutrients = statements.contains { if case .nutrient = $0 { true } else { false } }
        // "Обід 500 ккал": the meal is all there is to name it.
        if name.isEmpty, hasNutrients, let meal = meals.first(where: { inside.contains($0.lowerBound) }) {
            name = tokens.sourceText(meal.upperBound - 1..<meal.upperBound)
        }
        let isLeft = inside.contains { FoodWords.leaving.contains(tokens.tokens[$0].folded) || FoodWords.leftovers.contains(tokens.tokens[$0].folded) }
        return FoodClause(
            name: name, range: part, statements: statements,
            verbs: inside.filter { EatingVerbs.isEating(tokens.tokens[$0].text) }.map { tokens.sourceRange($0..<$0 + 1).lowerBound },
            isForEach: TextNormalizer.words(String(text[part])).first.map(Self.forEach.contains) ?? false,
            unitBefore: reading.names.first { part.contains($0.lowerBound) }.flatMap { first in
                reading.mentions.first { part.overlaps($0.range) && $0.range.upperBound <= first.lowerBound && Self.isMeasured($0.quantity) }
            }?.quantity.unit,
            isWhole: inside.contains { FoodWords.isWhole(tokens.tokens[$0].folded) },
            isWeighedWithBones: reading.weightsWithBones.contains(where: part.overlaps), isIngredient: entire.isIngredient,
            isRest: !isLeft && reading.remainders.contains(where: part.overlaps),
            isPartOpen: reading.openLeftovers.contains(where: part.overlaps),
            saysTotal: inside.contains { FoodWords.total.contains(tokens.tokens[$0].folded) },
            fatPercentage: reading.percentages.first { $0.isFat && part.overlaps($0.range) }?.value
        )
    }

    /// "2 шматки торту" stands before a genitive, "2 вареники" does not.
    private static func isMeasured(_ quantity: EnteredQuantity) -> Bool {
        quantity.unit != .piece || TextNormalizer.words(quantity.originalText ?? "").last.flatMap(MeasureLexicon.match(word:)) != nil
    }

    private static let forEach: Set<String> = ["по", "кожен", "кожна", "кожне", "кожного", "кожної", "each", "po"]

    /// The words that name the food, without orders to the app such as "додай" or "порахуй".
    private func name(in part: Range<String.Index>, isAddition: Bool) -> String {
        func plain(_ word: String) -> String { TextNormalizer.words(word).first ?? "" }
        func isNoise(_ word: String) -> Bool {
            let word = plain(word)
            return IntentWords.fillers.contains(word) || word.hasPrefix("вчорашн") || word == "yesterday's" || word.hasPrefix("wczorajsz")
        }
        var words = words(in: part)
        let start = TextNormalizer.words(String(text[part])).first ?? ""
        if isAddition, FoodList.with.contains(start), words.first.map(plain) == start { words.removeFirst() }
        while let first = words.first, isNoise(first) { words.removeFirst() }
        while let last = words.last, isNoise(last) { words.removeLast() }
        guard !words.isEmpty else { return "" }
        // The quantity parser drops the "з" of "2 з сиром", but here it says that the head noun was left out.
        let spoken = TextNormalizer.words(String(text[part])).first { $0.contains(where: \.isLetter) }
        if !isAddition, let spoken, FoodList.with.contains(spoken), plain(words[0]) != spoken { words.insert(spoken, at: 0) }
        return words.joined(separator: " ")
    }
}

/// Puts the clauses together: what stands after a comma mostly belongs to the food before it.
private struct FoodList {
    private let text: String
    private var foods: [NamedFood] = []
    /// Facts about packs in a clause of their own hold for every food counted before: "2 з маком, 2 з сиром, по 3 в упаковці".
    private var pack: (facts: NamedFood, end: Int)?
    /// "Сендвіч 350 ккал: хліб 60 г, …" lists what the sandwich is made of. Its own calories count.
    private var isListingParts = false

    init(_ text: String) { self.text = text }

    mutating func add(_ clause: FoodClause, separatedBy separator: String) {
        if separator.contains(where: { ".\n;".contains($0) }) { isListingParts = false }
        guard clause.name.isEmpty else { return name(clause, separatedBy: separator) }
        guard let last = foods.last, !last.name.isEmpty, !clause.isRest else {
            // "Решту залишив" after an amount says nothing new.
            if !clause.statements.isEmpty || clause.isRest { foods.append(food(clause)) }
            return
        }
        if clause.isAboutPack, pack != nil || clause.amounts.contains(where: { $0.role == .perPackageCount }) {
            var facts = pack?.facts ?? NamedFood(name: "", range: clause.range)
            for mention in clause.amounts { facts.take(mention, isEaten: false) }
            pack = (facts, foods.count)
            return
        }
        guard !isListingParts, !(clause.saysTotal && clause.hasNutrients && foods.count > 1) else { return }
        if clause.isForEach, let each = clause.amounts.first, each.role == .consumed || each.role == .each,
           each.quantity.unit == .gram || each.quantity.unit == .milliliter {
            // "2 котлети, по 80 г", and "курка і рис, по 100 г" for both.
            for index in foods.indices.reversed() where index == foods.count - 1 || foods[index].quantity == nil {
                var size = each
                size.role = .each
                foods[index].take(size, isEaten: false)
                if foods[..<index].last?.quantity != nil { break }
            }
            return
        }
        guard let index = owner(of: clause) else { return }
        take(clause, into: &foods[index], isOwn: false, isSure: index != foods.count - 1)
    }

    /// The food an amount without a name belongs to. The 200 ml in "кава, 1 ложка цукру, 200 мл" are no spoonful, and nobody
    /// measures biscuits in millilitres.
    private func owner(of clause: FoodClause) -> Int? {
        let last = foods.count - 1
        guard let amount = clause.amounts.first(where: { ($0.role == .consumed || $0.role == .unclear) && $0.deduction == nil })?.quantity,
              amount.unit == .gram || amount.unit == .milliliter else { return last }
        let unit = foods[last].quantity?.unit
        let isPoured = amount.unit != .milliliter || Self.isLiquid(foods[last])
        let isSpoonful = !(unit?.needsCalibration ?? false) || amount.value <= 100
        let isWeighed = unit == .gram || unit == .milliliter
        guard !isPoured || !isSpoonful || (isWeighed && clause.verbs.isEmpty) else { return last }
        let open = foods.indices.dropLast().last { foods[$0].quantity == nil && (amount.unit == .gram || Self.isLiquid(foods[$0])) }
        return open ?? (isSpoonful && !isWeighed ? last : nil)
    }

    private static func isLiquid(_ food: NamedFood) -> Bool { NameMatcher.keywords(food.name).first.map(FoodWords.isLiquid) ?? false }

    private mutating func name(_ clause: FoodClause, separatedBy separator: String) {
        guard let last = foods.last else { return foods.append(food(clause)) }
        if clause.isAboutLeftovers, let index = foods.lastIndex(where: { Self.isAbout(clause, $0) }) {
            // "Рис 300 г, курка 200 г, залишив 100 г рису"
            return take(clause, into: &foods[index], isOwn: false)
        }
        if clause.isIngredient, last.quantity != nil || last.energy != nil || FoodWords.isFriedEggs(last.name) {
            // "Омлет 150 г з 3 яєць" is weighed already, and "яєчня з двох яєць" is two eggs.
            if FoodWords.isFriedEggs(last.name), FoodWords.isEgg(clause.name) { take(clause, into: &foods[foods.count - 1], isOwn: false) }
            return
        }
        if !last.name.isEmpty, separator.contains(":") || clause.isIngredient {
            // "Бутерброд: хліб 30 г, сир 20 г". The parts are counted, unless the whole has values of its own.
            isListingParts = last.energy != nil
            if !isListingParts, last.quantity == nil || !clause.statements.isEmpty { foods.removeLast() }
        }
        guard !isListingParts else { return }
        let spoken = TextNormalizer.words(clause.name)
        if let last = foods.last, last.name.isEmpty, !last.isRest, last.quantity != nil ? clause.amounts.isEmpty : !last.facts.isEmpty {
            // "200 г, риба", "350 ккал на порцію, борщ 2 порції"
            foods[foods.count - 1].name = clause.name
            take(clause, into: &foods[foods.count - 1], isOwn: false)
        } else if let last = foods.last, !last.name.isEmpty, spoken.first.map(FoodWords.without.contains) ?? false {
            // "Кава 200 г, без цукру"
            foods[foods.count - 1].name = last.name + " " + clause.name
            take(clause, into: &foods[foods.count - 1], isOwn: false)
        } else if !separator.contains(where: { ",;:\n.!?".contains($0) }), continuesPhrase(last, clause) {
            // "Картопля з м'ясом та грибами" is one dish, and "кава без молока і цукру" has neither.
            foods[foods.count - 1].name += " " + separator.trimmingCharacters(in: .whitespaces) + " " + clause.name
            take(clause, into: &foods[foods.count - 1], isOwn: false)
        } else {
            var next = food(clause)
            if let head = inheritedHead(from: last.name, for: next.name) { next.name = head + " " + next.name }
            foods.append(next)
        }
    }

    private func food(_ clause: FoodClause) -> NamedFood {
        var food = NamedFood(name: clause.name, range: clause.range)
        food.isRest = clause.isRest
        food.unitBefore = clause.unitBefore
        take(clause, into: &food, isOwn: true)
        return food
    }

    /// - Parameter isSure: The amount was given to this food for a reason, so nothing about it is unclear any more.
    private func take(_ clause: FoodClause, into food: inout NamedFood, isOwn: Bool, isSure: Bool = false) {
        // In a clause of its own any verb says how much of it was eaten: "курка 300 г, 200 г з'їв".
        var said = isOwn ? clause.range.lowerBound : text.startIndex
        for statement in clause.statements {
            let isEaten = isOwn
                ? clause.verbs.contains { said < $0 && $0 < statement.range.lowerBound } && said != clause.range.lowerBound : !clause.verbs.isEmpty
            switch statement {
            case .amount(var mention):
                if isSure, mention.role == .unclear, mention.deduction == nil { mention.role = .consumed }
                food.take(mention, isEaten: isEaten)
            case .number(let number): food.take(number, isEaten: isEaten)
            case .nutrient(let nutrient): food.take(nutrient)
            }
            said = statement.range.lowerBound
        }
        food.isWhole = food.isWhole || clause.isWhole
        food.isWeighedWithBones = food.isWeighedWithBones || clause.isWeighedWithBones
        food.isPartOpen = food.isPartOpen || clause.isPartOpen
        food.fatPercentage = food.fatPercentage ?? clause.fatPercentage
        food.words = text[food.range.lowerBound..<max(food.range.upperBound, clause.range.upperBound)].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let with: Set<String> = ["з", "із", "зі", "with", "z", "ze"]

    /// "2 млинці з маком, 2 з сиром": the second amount is about pancakes too.
    private func inheritedHead(from name: String, for next: String) -> String? {
        let words = name.split(separator: " ").map(String.init)
        guard let first = next.split(separator: " ").first, Self.with.contains(first.lowercased()),
              let preposition = words.firstIndex(where: { Self.with.contains($0.lowercased()) }), preposition > 0 else { return nil }
        return words[..<preposition].joined(separator: " ")
    }

    /// Several ingredients after one "з" stand in one case: "картопля з м'ясом та грибами", "салат з огірків і помідорів". So do
    /// several things after one "без".
    private func continuesPhrase(_ food: NamedFood, _ clause: FoodClause) -> Bool {
        let words = food.name.lowercased().split(separator: " ").map(String.init)
        // "Кава з молоком і цукром 5 г": so little is only of the last one.
        let isOfLast = clause.amounts.contains { $0.quantity.unit.needsCalibration || ([.gram, .milliliter].contains($0.quantity.unit) && $0.quantity.value < 100) }
        guard clause.statements.isEmpty || (food.quantity == nil && !isOfLast),
              let next = clause.name.lowercased().split(separator: " ").last.map(String.init) else { return false }
        if let without = words.lastIndex(where: FoodWords.without.contains), without > 0, without < words.count - 1,
           !words[without...].contains(where: Self.with.contains) {
            return FoodWords.isAddOn(next)
        }
        guard let preposition = words.lastIndex(where: Self.with.contains), preposition > 0, preposition < words.count - 1 else { return false }
        if words[preposition] == "with" { return FoodWords.isAddOn(next) }
        let last = words[words.count - 1]
        func areBoth(_ endings: [String]) -> Bool { [last, next].allSatisfy { word in endings.contains(where: word.hasSuffix) } }
        return Self.isInstrumental(next) || areBoth(["ів", "їв", "ей", "ów", "и", "і", "ї"])
    }

    /// "З маслом", "з грибами", "z masłem"
    static func isInstrumental(_ word: String) -> Bool {
        ["ом", "ем", "єм", "ами", "ями", "ма", "ою", "ею", "єю", "ym", "em", "ami", "ą"].contains(where: word.lowercased().hasSuffix)
    }

    /// Whether a clause names a food of the list again. "Залишив 50 г жиру" is about the steak just named.
    private static func isAbout(_ clause: FoodClause, _ food: NamedFood) -> Bool {
        let said = SearchableName(clause.name), known = SearchableName(food.name)
        return NameMatcher.fit(said, known).hasEveryWord || NameMatcher.fit(known, said).hasEveryWord
            || FoodWords.nutrient(clause.name.lowercased()) != nil
    }

    func finished() -> [NamedFood] {
        var foods = foods
        if let pack {
            for index in foods.indices.prefix(pack.end) where !foods[index].name.isEmpty {
                let unit = foods[index].quantity?.unit
                guard unit == nil || unit == .piece || unit == .slice || unit == .package || unit == .serving else { continue }
                foods[index].packageNet = foods[index].packageNet ?? pack.facts.packageNet
                foods[index].piecesPerPackage = foods[index].piecesPerPackage ?? pack.facts.piecesPerPackage
                foods[index].servingsPerPackage = foods[index].servingsPerPackage ?? pack.facts.servingsPerPackage
            }
        }
        for index in foods.indices { foods[index].settle() }
        return foods.filter { !$0.name.isEmpty || $0.quantity != nil || $0.isRest }
    }
}
