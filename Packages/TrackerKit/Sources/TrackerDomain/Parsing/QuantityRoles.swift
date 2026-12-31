/// Second step of the quantity parser: decides what every amount refers to by looking at its neighbours.
/// Whatever cannot be told apart from the words alone becomes `.unclear`, never a guess.
struct QuantityRoles {
    var context: QuantityContext
    var found: [FoundQuantity]
    /// Numbers without a unit. They only take part in telling what was not eaten.
    let bareNumbers: [Range<Int>]
    /// Why an amount was not eaten, by its first token.
    private(set) var deductions: [Int: PortionDeduction.Reason] = [:]
    /// Clauses that say something was left without saying how much.
    private(set) var openLeftovers: [Range<Int>] = []

    private typealias Role = QuantityMention.Role

    init(context: QuantityContext, found: [FoundQuantity], bareNumbers: [Range<Int>]) {
        self.context = context
        self.found = found
        self.bareNumbers = bareNumbers
    }

    mutating func settle() {
        for clause in context.clauses { findLeftovers(in: clause) }
        for position in found.indices {
            let tokens = found[position].tokens
            found[position].isOfEach = context.isEvery(after: tokens.upperBound) || context.every(before: tokens.lowerBound) != nil
            found[position].deduction = deductions[tokens.lowerBound]
        }
        for position in found.indices where found[position].role == .consumed {
            if let role = role(of: position) { found[position].role = role }
        }
        found = found.filter { item in !isOnlyDescribed(item) }
        joinVessels()
        settleStates()
    }

    private func clause(of item: FoundQuantity) -> Range<Int> { context.clause(containing: item.tokens.lowerBound) }

    /// The mention before `position` in the same clause, or the one it measures from behind a comma.
    private func earlier(_ position: Int) -> FoundQuantity? {
        let clause = clause(of: found[position])
        return found[..<position].last { clause.contains($0.tokens.lowerBound) } ?? counted(before: position)
    }

    /// The two cutlets in "2 котлети, по 80 г", the packs in "2 packs, 3 pieces each". An amount with a food, a time or a
    /// verb of its own is about something else.
    private func counted(before position: Int) -> FoundQuantity? {
        let item = found[position], clause = clause(of: item)
        guard position > 0, let previous = context.clause(before: clause),
              previous.contains(found[position - 1].tokens.lowerBound) else { return nil }
        let counted = found[position - 1]
        guard !counted.isWeight else { return nil }
        let start = context.every(before: item.tokens.lowerBound) ?? item.tokens.lowerBound
        guard !(clause.lowerBound..<start).contains(where: context.isName),
              !clause.contains(where: { context.isMoment[$0] || context.isEatingVerb($0) }) else { return nil }
        if item.isWeight {
            // The 200 ml in "кава, 1 ложка цукру, 200 мл" are not a spoonful.
            let fits = !counted.quantity.unit.needsCalibration || item.quantity.value <= 100
            return fits && !isNamed(item) ? counted : nil
        }
        // "2 cutlets, 3 eggs each" are two foods. Only a pack or a serving holds pieces.
        return isPerThing(item) && [.package, .serving].contains(counted.quantity.unit) ? counted : nil
    }

    private func isPerThing(_ item: FoundQuantity) -> Bool { item.isPerThing || item.isOfEach }

    /// "200 г курки", "200 g of chicken"
    private func isNamed(_ item: FoundQuantity) -> Bool {
        var next = item.tokens.upperBound
        while context.isWord(next, ["of", "the", "my"]) { next += 1 }
        return context.isName(next)
    }

    /// `nil` keeps the amount as eaten.
    private mutating func role(of position: Int) -> Role? {
        let item = found[position]
        let start = item.tokens.lowerBound
        if context.isWord(start - 1, ["не", "not", "nie"]) || repeatsWeight(position) || isReplaced(item) { return .context }
        if item.isContradictory || item.deduction != nil { return .unclear }
        if item.isWeight { return weightRole(position) }
        return item.isPack || item.isVessel ? nil : countRole(position)
    }

    // MARK: Any amount

    /// "3 oz (85 g)", "200 г (половина пачки)"
    private func repeatsWeight(_ position: Int) -> Bool {
        let start = found[position].tokens.lowerBound
        guard opensParentheses(before: start), let earlier = earlier(position), earlier.isWeight else { return false }
        return !(earlier.tokens.upperBound..<start).contains(where: context.isName)
    }

    private func opensParentheses(before index: Int) -> Bool {
        context.isSymbol(index - 1, ["("]) || (context.isSymbol(index - 1, ["~", "≈", "="]) && context.isSymbol(index - 2, ["("]))
    }

    /// The first weight in "заміни 200 г на 150 г".
    private func isReplaced(_ item: FoundQuantity) -> Bool {
        let end = item.tokens.upperBound
        return item.isWeight && context.isWord(end, ["на", "to", "na", "with"])
            && found.contains { $0.quantity.unit == item.quantity.unit && $0.tokens.lowerBound == end + 1 && $0.quantity.value != 100 }
    }

    // MARK: Not eaten

    /// "Залишив 50 г", "не доїв половину", "з них 50 г кістки", "без 50 г". Of several amounts only the one next to the word is
    /// meant: "курка 300 г залишив 100 г".
    private mutating func findLeftovers(in clause: Range<Int>) {
        let amounts = (found.map(\.tokens) + bareNumbers).filter { clause.contains($0.lowerBound) }.sorted { $0.lowerBound < $1.lowerBound }
        for amount in amounts {
            if context.isWord(amount.lowerBound - 1, ["мінус", "minus", "без", "bez", "without"]) { deductions[amount.lowerBound] = .leftover }
            if let reason = loss(nextTo: amount) { deductions[amount.lowerBound] = reason }
        }
        guard let word = clause.first(where: isLeft) else { return }
        if !context.isLeaving(word), clause.contains(where: { context.isWord($0, Self.everything) }) {
            // "З'їв не все", "didn't eat it all"
            return openLeftovers.append(clause)
        }
        let before = amounts.filter { $0.upperBound <= word }
        let shares = Set(found.filter { $0.quantity.fraction != 1 }.map(\.tokens.lowerBound))
        if let amount = amounts.first(where: { $0.lowerBound > word }) ?? before.last(where: { shares.contains($0.lowerBound) }) ?? before.last {
            deductions[amount.lowerBound] = clause.contains { FoodWords.isSpoiled(context.word($0)) } ? .spoiled : .leftover
        } else if !clause.contains(where: { context.isWord($0, Self.remainders) }) {
            // "Рис 200 г, решту залишив" already says how much was eaten.
            openLeftovers.append(clause)
        }
    }

    private static let everything: Set<String> = [
        "все", "усе", "всю", "усю", "весь", "увесь", "всього", "усього", "all", "everything", "wszystko", "wszystkiego",
    ]
    static let remainders: Set<String> = ["решта", "решту", "решти", "залишок", "rest", "remainder", "reszta", "reszte"]

    private func isLeft(_ index: Int) -> Bool {
        if context.isLeaving(index) || context.isDeniedEating(index) { return true }
        if context.isWord(index, ["не", "not", "nie"]) { return context.isWord(index + 1, Self.everything) }
        // "100 г залишки". In "залишки рису 200 г" they are what was eaten.
        return context.isWord(index, FoodWords.leftovers) && !context.isName(index - 1) && !context.isName(index + 1)
            && !context.isWord(index + 1, ["of", "від", "з", "od"])
    }

    /// "50 г кістки", "bones: 50 g", "50 г гниле". With another word next to it, as in "курячі кістки", it is a food.
    private mutating func loss(nextTo amount: Range<Int>) -> PortionDeduction.Reason? {
        if found.contains(where: { $0.tokens == amount && !$0.isWeight && $0.quantity.fraction == 1 }) { return nil }
        let links: Set<String> = ["of", "це", "було", "була", "були", "was", "were", "is", "are", "to"]
        var after = amount.upperBound, before = amount.lowerBound - 1
        while context.isWord(after, links) || context.isSymbol(after, ["."]) { after += 1 }
        while context.isWord(before, links) || context.isSymbol(before, [":", "-"]) { before -= 1 }
        for (index, neighbour) in [(after, after + 1), (before, before - 1)] where !context.isName(neighbour) {
            let isInedible = FoodWords.bones.contains(context.word(index))
            guard isInedible || FoodWords.isSpoiled(context.word(index)), !context.isUsed[index] else { continue }
            context.use(index..<index + 1)
            return isInedible ? .inedible : .spoiled
        }
        return nil
    }

    // MARK: Weights and volumes

    private mutating func weightRole(_ position: Int) -> Role? {
        let item = found[position]
        let start = item.tokens.lowerBound, end = item.tokens.upperBound
        if isBasis(item) { return .context }
        let earlier = earlier(position)
        let between = earlier.map { $0.tokens.upperBound..<max(start, $0.tokens.upperBound) } ?? start..<start
        let namesBetween = between.contains(where: context.isName)

        if earlier?.role == .consumed, statesTotal(item) { return nil }
        if !isPerThing(item), context.continuesPack(clause(of: item)) { return .packageNet }
        if isPerThing(item), let earlier, !earlier.isWeight {
            // "По 3 в упаковці по 300 г": what follows the pack is about the pack.
            let isOfPack = earlier.isPack || (earlier.role == .perPackageCount && earlier.isPerThing)
                || context.pack(before: start, allowsNames: false) != nil
            return isOfPack ? .packageNet : .each
        }
        if let earlier, opensParentheses(before: start), !namesBetween {
            return earlier.isOne ? (earlier.isPack ? .packageNet : .each) : .unclear
        }
        if let pack = context.pack(before: start, allowsNames: true),
           !found[..<position].contains(where: { $0.isWeight && $0.tokens.lowerBound > pack }) {
            guard (pack..<start).contains(where: context.isName), isNamed(item) else { return describedRole(position, pack: pack) }
            // "Банка тунця з 100 г рису": the rice is not in the can. Without "з" it could also be "пачка сиру 200 г Комо".
            if context.isWord(start - 1, ["з", "із", "зі", "with", "z", "ze"]) { return nil }
            let isDescription = context.tokens[end].isCapitalized || FoodWords.state(context.tokens, at: end) != nil
            return isDescription ? describedRole(position, pack: pack) : .unclear
        }
        if let pack = context.packReference(at: skipNames(from: end))
            ?? context.packReference(at: skipSeparators(from: end), allowsBareWord: true) {
            context.use(end..<pack)
            return .packageNet
        }
        if let earlier, earlier.isWeight, between.count == 1, context.isWord(between.lowerBound, ["з", "із", "of", "z"]),
           item.quantity.value > earlier.quantity.value,
           !(isNamed(item) && (clause(of: item).lowerBound..<earlier.tokens.lowerBound).contains(where: context.isName)) {
            return .packageNet  // "200 г з 500 г", but not "йогурт 150 г з 200 г ягід"
        }
        // "Банан 120 г 2 шт яблуко 100 г": the count closed the banana.
        if namesBetween, let count = found[..<position].indices.last, count > 0, !found[count].isWeight,
           found[count - 1].tokens.upperBound == found[count].tokens.lowerBound { return nil }
        // "1 банан 120 г" sizes the banana, "1 тост 20 г масла" adds butter.
        if let earlier, !earlier.isWeight, !(namesBetween && isNamed(item)) {
            guard earlier.isOne else { return .unclear }
            return earlier.isPack ? .packageNet : .each
        }
        let isSource = context.isWord(start - 1, QuantityContext.from) && !context.isName(start - 2) && !context.isName(end)
        let isPackNearby = context.clauses(nextTo: clause(of: item)).contains { $0.count == 1 && context.isPack($0.lowerBound) }
        // "З 300 г з'їв 200", "Риба 500 г, упаковка"
        if isSource || isPackNearby { return .unclear }
        // "Кожна 80 г" may answer a question about the cutlets of an earlier message.
        return item.isOfEach ? .each : nil
    }

    /// "2 котлети, разом 160 г", "160 g in total"
    private func statesTotal(_ item: FoundQuantity) -> Bool {
        let start = item.tokens.lowerBound, end = item.tokens.upperBound
        return [start - 2, start - 1, end, end + 1].contains { context.isWord($0, FoodWords.total) }
    }

    /// A weight after a pack word is the pack's, unless there are several packs and nothing says "each".
    private func describedRole(_ position: Int, pack: Int) -> Role {
        let count = found[..<position].last { $0.isPack && $0.tokens.contains(pack) }
        guard count.map({ $0.quantity.value == 1 }) ?? true else { return .unclear }
        let source = count?.tokens.lowerBound ?? pack
        guard context.isWord(source - 1, QuantityContext.from) else { return .packageNet }
        // "З'їв з упаковки 500 г" may be the amount or the pack. In "2 млинці з упаковки 300 г" the amount came first.
        return isAmountStated(before: source, in: clause(of: found[position])) ? .packageNet : .unclear
    }

    private func isAmountStated(before index: Int, in clause: Range<Int>) -> Bool {
        found.contains { $0.role == .consumed && clause.contains($0.tokens.lowerBound) && $0.tokens.upperBound <= index }
    }

    /// "130 ккал на 100 г", "за 100 г", "375 kcal/100 g"
    private func isBasis(_ item: FoundQuantity) -> Bool {
        let start = item.tokens.lowerBound
        guard context.isWord(start - 1, ["на", "в", "у", "за", "per", "w", "na", "za"]) || context.isSymbol(start - 1, ["/"]) else {
            return false
        }
        return (item.quantity.value == 100 && item.quantity.fraction == 1)
            || FoodWords.isNotFood(context.word(start - 2)) || context.isCurrency(start - 2)
    }

    private func skipSeparators(from index: Int) -> Int {
        var next = index
        while context.isSymbol(next, ["-", ":", "(", ")"]) || context.isWord(next, ["нетто", "netto", "net"]) { next += 1 }
        return next
    }

    private func skipNames(from index: Int) -> Int {
        var next = index
        while next < index + 3, context.isName(next) { next += 1 }
        return skipSeparators(from: next)
    }

    // MARK: Pieces, slices and servings

    private mutating func countRole(_ position: Int) -> Role? {
        let item = found[position]
        let start = item.tokens.lowerBound, end = item.tokens.upperBound
        guard [.piece, .slice, .serving].contains(item.quantity.unit), item.quantity.fraction == 1, item.quantity.value.isWhole else {
            return nil
        }
        if item.quantity.unit == .serving, context.isWord(start - 1, ["на", "for", "na", "per"]) {
            return item.isOne ? .context : .unclear  // "350 ккал на 1 порцію", "рис на 4 порції"
        }
        let isHyphenated = context.isSymbol(end, ["-"]) && context.isPack(end + 1)
        if let last = isHyphenated ? end + 2 : context.packReference(at: skipNames(from: end)) {
            // "2 млинці в упаковці по 3": the two were eaten, the three are in the pack.
            if !item.isPerThing, found.contains(where: { $0.isPerThing && $0.tokens.lowerBound == last + 1 }) { return nil }
            if isHyphenated || !(end..<last).contains(where: context.isName) {
                found[position].tokens = (context.isEach(start - 1) ? start - 1 : start)..<last
            }
            context.use(end..<last)
            return .perPackageCount
        }
        if let pack = context.pack(before: start, allowsNames: false), !context.isWord(pack - 1, QuantityContext.from) {
            return .perPackageCount
        }
        if context.continuesPack(clause(of: item)) || followsPackWeight(position) { return .perPackageCount }
        guard isPerThing(item), let earlier = earlier(position), !earlier.isWeight else { return nil }
        return earlier.isPack ? .perPackageCount : .each
    }

    /// "2 млинці, упаковка 300 г, 3 штуки": the eaten ones were counted before, so these are in the pack.
    private func followsPackWeight(_ position: Int) -> Bool {
        guard position > 0, found[position - 1].role == .packageNet, !isNamed(found[position]) else { return false }
        let tokens = found[position - 1].tokens.upperBound..<max(found[position - 1].tokens.upperBound, found[position].tokens.lowerBound)
        guard tokens.allSatisfy({ index in
            context.isSymbol(index, [",", ".", "(", ")", ":", "-"]) || FoodWords.function.contains(context.word(index))
                || context.isWord(index, ["містить", "contains", "holds", "zawiera"])
        }),
              !clause(of: found[position]).contains(where: context.isEatingVerb) else { return false }
        return found[..<(position - 1)].contains { $0.role == .consumed && !$0.isPack } || !context.tokens.indices.contains(where: context.isName)
    }

    // MARK: Packs and glasses

    /// "500 г упаковка" names the pack. "З'їв упаковку 500 г" also says that one was eaten.
    private func isOnlyDescribed(_ item: FoundQuantity) -> Bool {
        guard item.isPack, item.role == .consumed, item.quantity.fraction == 1 else { return false }
        if context.isWord(item.tokens.lowerBound - 1, ["в", "у", "w", "in"]), item.quantity.value == 1 { return true }
        // "2 pancakes from a pack": where they came from.
        if context.isWord(item.tokens.lowerBound - 1, QuantityContext.from), item.quantity.value == 1,
           isAmountStated(before: item.tokens.lowerBound, in: clause(of: item)) { return true }
        guard item.isImplied, MeasureLexicon.match(context.tokens, at: item.tokens.lowerBound)?.isObject != true else { return false }
        let clause = clause(of: item)
        // A pack word alone between commas describes the weight next to it.
        let near = clause.count == 1 ? context.clauses(nextTo: clause) + [clause] : [clause]
        let isDescribed = found.contains { other in
            [.packageNet, .perPackageCount, .unclear].contains(other.role) && near.contains { $0.contains(other.tokens.lowerBound) }
        }
        return isDescribed && !clause.contains(where: context.isEatingVerb)
    }

    /// A glass has no size of its own. With a stated volume the total is known, without one it is a question.
    private mutating func joinVessels() {
        var joined: Set<Int> = []
        for position in found.indices where found[position].isVessel {
            let count = found[position].quantity, tokens = found[position].tokens
            guard let size = found.indices.first(where: {
                $0 > position && found[$0].role == .each && found[$0].isWeight && earlier($0)?.tokens == tokens
            }), count.value == 1 || isPerThing(found[size]) else {
                found[position].role = .unclear
                continue
            }
            let factor = count.value * count.fraction
            found[size].quantity.value *= factor
            found[size].quantity.low = found[size].quantity.low.map { $0 * factor }
            found[size].quantity.high = found[size].quantity.high.map { $0 * factor }
            found[size].role = .consumed
            joined.insert(position)
        }
        found = found.enumerated().filter { !joined.contains($0.offset) }.map(\.element)
    }

    // MARK: Raw, cooked, drained

    /// The state after an amount belongs to it ("200 г вареного рису"). The one before counts only at the start of a
    /// clause ("варений рис 200 г"), so it is never taken from the previous food.
    private mutating func settleStates() {
        for position in found.indices {
            let tokens = found[position].tokens, clause = clause(of: found[position])
            let isFood = { (item: FoundQuantity) in clause.contains(item.tokens.lowerBound) && item.role == .consumed }
            let end = found[(position + 1)...].first(where: isFood)?.tokens.lowerBound ?? clause.upperBound
            var places = Array(tokens.upperBound..<max(tokens.upperBound, end))
            if !found[..<position].contains(where: isFood) { places += clause.lowerBound..<max(clause.lowerBound, tokens.lowerBound) }
            let state = places.compactMap { FoodWords.state(context.tokens, at: $0) }.first
            if let state { found[position].quantity.state = state }
        }
    }
}
