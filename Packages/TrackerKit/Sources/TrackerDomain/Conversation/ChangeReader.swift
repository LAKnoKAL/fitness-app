import Foundation

/// Finds out whether a message changes something that is already in the diary, and what exactly.
///
/// `nil` means the message is about new food. Every change names the version of the record the person saw.
struct ChangeReader {
    let context: ConversationContext
    let note: ConversationNote

    private var engine: ConversationEngine { ConversationEngine(context) }
    private var isCorrection: Bool { note.message.mode == .correction }

    /// The first rule that fits. What was left or thrown away comes before what was eaten.
    func reply() -> ConversationReply? {
        let rules = [
            skipped, unfinished, split, unitCorrection, replacement, removal, leftover, addition, moved, takenAway, corrected,
        ]
        return rules.lazy.compactMap { $0() }.first
    }

    // MARK: Finding what is meant

    private enum Place {
        case meal(Versioned<MealEntry>, MealComponent)
        case batch(Versioned<Batch>, MealComponent)

        var component: MealComponent {
            switch self {
            case .meal(_, let component), .batch(_, let component): component
            }
        }

        var ownerID: UUID {
            switch self {
            case .meal(let meal, _): meal.id
            case .batch(let batch, _): batch.id
            }
        }
    }

    /// Entries the message can be about, nearest first: the ones being discussed, then the stated or shown day, then
    /// the days around it.
    private func circles(slot: MealSlot?, day: LocalDate?) -> [[Versioned<MealEntry>]] {
        if let id = note.message.answers.entryID { return [context.meals.filter { $0.id == id }] }
        func fits(_ meal: Versioned<MealEntry>) -> Bool {
            (slot.map { meal.value.slot == $0 } ?? true) && (day.map { context.day(of: meal.value) == $0 } ?? true)
        }
        let onScreen = context.reviewed.compactMap { id in context.meals.first { $0.id == id } }
        let open = context.meals.filter { $0.value.state != .skipped && fits($0) }
        let shown = context.selectedDay
        let near = open.filter { abs(context.day(of: $0.value).days(until: shown)) <= 2 }
        let saved = day == nil
            ? [open.filter { $0.id == context.focusedMealID }, near.filter { context.day(of: $0.value) == shown }, near] : [open]
        // Another meal than the one on screen was named, so that one comes first.
        return onScreen.filter(fits).map { [$0] } + saved + onScreen.filter { !fits($0) }.map { [$0] }
    }

    /// What was left, kept or half eaten belongs to a meal of that day or of the last hours. Only a correction can be about the
    /// same dish of the day before.
    private func isRecent(_ meal: MealEntry) -> Bool {
        let age = context.now.timeIntervalSince(meal.instant)
        return meal.state == .planned || context.day(of: meal) == (note.entryDay ?? context.selectedDay) || (age >= 0 && age <= 12 * 3600)
    }

    /// Foods that fit the name in the nearest circle that has one. Ingredients of shared dishes count too.
    private func places(named name: String, slot: MealSlot?, day: LocalDate?, onlyRecent: Bool = false) -> [Place] {
        for closeness in FoodRelation.Closeness.allCases {
            let relation = FoodRelation(name, closeness)
            let found = places(slot: slot, day: day, onlyRecent: onlyRecent, fit: relation.fit)
            if !found.isEmpty { return found }
        }
        return []
    }

    private func places(slot: MealSlot?, day: LocalDate?, onlyRecent: Bool, fit: (MealComponent) -> Double) -> [Place] {
        for meals in circles(slot: slot, day: day) {
            var found: [(place: Place, score: Double)] = []
            for meal in meals where !onlyRecent || isRecent(meal.value) {
                for component in meal.value.components {
                    if let chosen = note.message.answers.componentID, chosen != component.id { continue }
                    let score = fit(component)
                    if score >= FoodFinder.threshold, component.link?.batchID == nil {
                        found.append((.meal(meal, component), score))
                    } else if let batch = context.batches.first(where: { $0.id == component.link?.batchID }) {
                        let ingredient = batch.value.ingredients.map { ($0, fit($0)) }
                            .filter { $0.1 >= FoodFinder.threshold }.max { $0.1 < $1.1 }
                        if let ingredient {
                            found.append((.batch(batch, ingredient.0), ingredient.1))
                        } else if score >= FoodFinder.threshold {
                            found.append((.meal(meal, component), score))
                        }
                    }
                }
            }
            guard let best = found.map(\.score).max() else { continue }
            var seen: Set<UUID> = []
            return found.filter { $0.score >= best - 0.08 }.map(\.place).filter { seen.insert($0.component.id).inserted }
        }
        return []
    }

    /// The one place, a question when several fit equally well, or `nil`.
    private func resolve(_ places: [Place], _ use: (Place) -> ConversationReply?) -> ConversationReply? {
        guard let first = places.first else { return nil }
        guard places.count > 1 else { return use(first) }
        if Set(places.map(\.ownerID)).count == 1 {
            return ask(.component, places.prefix(5).map { place in
                (.component(place.component), { $0.componentID = place.component.id })
            })
        }
        let entries = places.compactMap { place -> MealEntry? in
            if case .meal(let meal, _) = place { return meal.value }
            return nil
        }
        guard entries.count == places.count else { return use(first) }
        return askWhich(entries)
    }

    private func askWhich(_ entries: [MealEntry]) -> ConversationReply? {
        ask(.entry, entries.prefix(5).map { entry in (.entry(entry), { $0.entryID = entry.id }) })
    }

    private func ask(
        _ topic: ConversationQuestion.Topic,
        _ options: [(label: ConversationQuestion.Label, answer: (inout ConversationMessage.Answers) -> Void)]
    ) -> ConversationReply {
        .question(ConversationQuestion(topic: topic, options: options.map { option in
            var message = note.message
            option.answer(&message.answers)
            return .init(label: option.label, message: message)
        }))
    }

    /// The entry a message without a name is about. What was eaten comes before what is only planned.
    private func current(where fits: (MealEntry) -> Bool = { _ in true }) -> Versioned<MealEntry>? {
        // In a review "обід" says when it was, and in the diary "половину обіду" which one is meant.
        let slot = context.isReviewing ? nil : note.namedMeal
        for circle in circles(slot: slot, day: nil) {
            let found = circle.filter { !$0.value.components.isEmpty && fits($0.value) && (slot == nil || $0.value.slot == slot) }
            if let meal = found.first(where: { $0.value.state == .consumed }) ?? found.first { return meal }
        }
        return nil
    }

    private static func isPoured(_ meal: MealEntry) -> Bool {
        meal.components.contains { $0.portion.entered.unit == .milliliter || $0.food.basis.unit == .milliliter }
    }

    private func change(_ command: DiaryCommand, unused: [String] = []) -> ConversationReply {
        .change(ChangeProposal(command: command, unused: unused))
    }

    /// Whether a name means a food, in any way the diary may call it.
    private func isMeant(_ name: String) -> (MealComponent) -> Bool {
        let relations = FoodRelation.Closeness.allCases.map { FoodRelation(name, $0) }
        return { component in relations.contains { $0.fit(component) >= FoodFinder.threshold } }
    }

    // MARK: "Не снідав"

    private func skipped() -> ConversationReply? {
        // "Не буду вечеряти" names the meal with a verb.
        let refused = note.has(IntentWords.negation) ? note.words.lazy.compactMap { IntentWords.toEat[$0] }.first : nil
        guard let slot = refused ?? note.slots.first, refused != nil || (note.names.isEmpty && note.denied.isEmpty),
              note.reading.mentions.isEmpty, !note.has(IntentWords.remove) else { return nil }
        let isNegated = zip(note.words, note.words.dropFirst()).contains { first, next in
            // "Обід не доїв" is a lunch that was eaten in part.
            (IntentWords.negation.contains(first) && !IntentWords.finish.contains(next)
                && (EatingVerbs.tense(next) != nil || ["have", "eat"].contains(next)))
                || (IntentWords.without.contains(first) && MomentParser.parse(next, now: context.now, calendar: context.calendar).slot != nil)
        }
        let day = context.day(of: engine.moment(of: note.moments.first, in: note))
        let sameMeal = context.meals.filter { $0.value.slot == slot && context.day(of: $0.value) == day }
        let mark = sameMeal.first { $0.value.state == .skipped }
        guard isNegated || refused != nil || note.has(IntentWords.skip) else {
            // "Сніданок був о 9": it was not skipped after all.
            guard let mark, note.tense(of: note.moments.first) == .past, !sameMeal.contains(where: { $0.value.state == .consumed })
            else { return nil }
            return change(.setState(meal: RecordVersion(mark), .voided))
        }
        if let plan = sameMeal.first(where: { $0.value.state == .planned }) {
            return change(.setState(meal: RecordVersion(plan), .skipped))
        }
        // Something was already logged as eaten, so the two statements disagree and the person decides.
        if let eaten = sameMeal.first(where: { $0.value.state == .consumed }) {
            return change(.setState(meal: RecordVersion(eaten), .voided))
        }
        guard mark == nil else { return .nothing(.unchanged(note.message.text)) }
        return change(.addSkipped(MealEntry(
            id: StableID.make("conversation-entry", note.message.id.uuidString, "0"), slot: slot, state: .skipped,
            instant: context.calendar.instant(on: day, at: slot.typicalTime), zoneID: context.calendar.zoneID,
            timePrecision: .mealSlot, components: [], origin: EntryOrigin(.conversation, requestID: note.message.id)
        )))
    }

    // MARK: "Решту не допив", "решту коктейлю вилив"

    /// The rest of a shared dish that nobody ate. It confirms no plan: the plan is skipped, and what was poured out is gone.
    private func unfinished() -> ConversationReply? {
        let isThrown = note.has(IntentWords.thrownAway) || note.has(IntentWords.spoiled)
        let isNotFinished = note.has(IntentWords.unfinished) || note.clauses.contains { clause in
            clause.hasNegation && (clause.has(IntentWords.finish) || (clause.hasVerb && clause.has(IntentWords.rest)))
        }
        guard isThrown || isNotFinished, note.saysRest || note.reading.mentions.isEmpty else { return nil }
        let name = (note.names + note.denied.map(\.name)).first ?? ""
        guard note.saysRest || !name.isEmpty || note.has(IntentWords.drinkVerbs) else { return nil }
        guard let shared = engine.openBatch(named: name), shared.left.isPositive else {
            // Planned food that went into the bin was not eaten.
            let isMeant = isMeant(name)
            guard isThrown, !name.isEmpty, let plan = current(where: { $0.components.contains(where: isMeant) }), plan.value.state == .planned
            else { return nil }
            return change(.setState(meal: RecordVersion(plan), .skipped))
        }
        let plan = shared.plans.first
        if isThrown {
            return change(.discard(
                batch: RecordVersion(shared.batch), shared.left * (note.share ?? 1), note.has(IntentWords.spoiled) ? .spoiled : .leftover,
                plan: note.share == nil ? plan.map { RecordVersion($0) } : nil
            ))
        }
        return plan.map { change(.setState(meal: RecordVersion($0), .skipped)) } ?? .nothing(.unchanged(shared.batch.value.name))
    }

    // MARK: "Половину випив ввечері, решту доп'ю завтра"

    private func split() -> ConversationReply? {
        guard let share = note.share, share < 1, !note.has(IntentWords.thrownAway) else { return nil }
        let later = note.moments.last { engine.moment(of: $0, in: note).isPlan }
        let isDrink = note.has(IntentWords.drinkVerbs)
        // Half of a shake is drunk, and the other half can still be. Of other food only the amount changes.
        let isOneHalf = !note.saysRest && later == nil
        guard !isOneHalf || (isDrink && !context.isReviewing) else { return nil }
        // New food that was divided at once has amounts of its own.
        if note.foods.contains(where: { !$0.name.isEmpty && $0.quantity.map { !$0.isShare } ?? false }) { return nil }
        let isNamed = note.names.first.map(isMeant)
        func fits(_ meal: MealEntry) -> Bool {
            guard isRecent(meal), !meal.components.contains(where: { $0.link?.batchID != nil }),
                  !isOneHalf || (meal.components.count > 1 && Self.isPoured(meal)) else { return false }
            guard let isNamed else { return !isDrink || Self.isPoured(meal) }
            return meal.components.contains(where: isNamed) || NameMatcher.score(note.names[0], against: meal.title ?? "") >= FoodFinder.threshold
        }
        guard let meal = current(where: fits) else {
            if isOneHalf { return nil }
            // "Половину коктейлю залишив на завтра", and that half is planned already.
            if let later, let name = note.names.first, let plan = engine.openBatch(named: name)?.plans.first {
                return engine.moved(plan, later, engine.moment(of: later, in: note))
            }
            return engine.divided(note) ?? note.names.first.map { .nothing(.notFound($0)) }
        }
        // "Половину залишив на завтра" names the part that is left.
        let shareClause = note.clauses.first { clause in
            note.reading.mentions.contains { $0.quantity.isShare && $0.range.overlaps(clause.range) }
        }
        let isRestNamed = !note.saysRest && later.map { later in
            shareClause.map { clause in later.ranges.contains(where: clause.range.overlaps) } ?? false
        } ?? false
        let eaten = isRestNamed ? 1 - share : share
        if let isNamed, meal.value.components.count > 1, !(isDrink && Self.isPoured(meal.value)),
           let part = meal.value.components.first(where: isNamed) {
            // Half of the soup is not half of the lunch.
            return later.flatMap { divide(meal, [part.id: 1 - eaten], to: destination(of: $0, keeping: meal.value.slot)) }
        }
        // A drink stays one thing that is finished later. Of other food each part keeps an amount of its own.
        if let later, !Self.isPoured(meal.value) {
            let shares = Dictionary(uniqueKeysWithValues: meal.value.components.map { ($0.id, 1 - eaten) })
            if let divided = divide(meal, shares, to: destination(of: later, keeping: meal.value.slot)) { return divided }
        }
        let rest = later.map { later in
            let place = destination(of: later, keeping: meal.value.slot)
            return PortionSplit.Rest(instant: place.instant, slot: place.slot)
        }
        let earlier = note.moments.first { !$0.isEmpty && !engine.moment(of: $0, in: note).isPlan }
        let isPlanned = meal.value.state == .planned
        return change(.split(meal: RecordVersion(meal), PortionSplit(
            eaten: eaten, rest: rest,
            eatenAt: earlier.map { engine.moment(of: $0, in: note).instant } ?? (isPlanned ? min(context.now, meal.value.instant) : nil)
        )))
    }

    /// A time for food that is moved or kept. A day without a meal keeps the meal it had.
    private func destination(of reading: MomentReading, keeping slot: MealSlot) -> ConversationEngine.Moment {
        var when = engine.moment(of: reading, in: note)
        guard reading.time == nil else { return when }
        var named: [MealSlot] = []
        for case .slot(let slots) in reading.ambiguities { named += slots }
        if let goal = named.last(where: { $0 != note.namedMeal }) {
            // "Половину обіду забрав на вечерю" names both meals, and the food goes to the second.
            when.slot = goal
        } else if reading.slot == nil, reading.dayPart == nil {
            when.slot = slot
        }
        when.instant = when.slot.instant(on: context.day(of: when), isPlan: when.isPlan, now: context.now, in: context.calendar)
        when.precision = .mealSlot
        return when
    }

    /// Takes shares of some foods out of an entry and plans them for later.
    private func divide(
        _ meal: Versioned<MealEntry>, _ shares: [UUID: Rational], to when: ConversationEngine.Moment, unused: [String] = []
    ) -> ConversationReply? {
        var kept: [MealComponent] = [], taken: [MealComponent] = []
        for component in meal.value.components {
            guard let share = shares[component.id] else {
                kept.append(component)
                continue
            }
            guard component.portion.problem != .missing(.amount), share.isPositive else { return nil }
            func part(_ share: Rational, id: UUID) -> MealComponent {
                var part = component
                part.id = id
                part.setPortion(component.portion.entered.scaled(by: share), evidence: component.portion.evidence)
                return part
            }
            if share < 1 { kept.append(part(1 - share, id: component.id)) }
            taken.append(part(share, id: StableID.make("conversation-item", note.message.id.uuidString, component.id.uuidString)))
        }
        guard !kept.isEmpty, !taken.isEmpty else { return nil }
        return change(.divide(meal: RecordVersion(meal), kept: kept, later: MealEntry(
            id: StableID.make("conversation-entry", note.message.id.uuidString, "0"), slot: when.slot, state: .planned,
            instant: when.instant, zoneID: context.calendar.zoneID, timePrecision: when.precision, components: taken, origin: meal.value.origin
        ), isEaten: note.saysEaten), unused: unused)
    }

    // MARK: "Чайні, не столові"

    private func unitCorrection() -> ConversationReply? {
        guard let correction = note.reading.unitCorrection else { return nil }
        func matches(_ component: MealComponent) -> Bool { component.portion.entered.unit == correction.from }
        guard let meal = current(where: { $0.components.contains(where: matches) }) else {
            return isCorrection ? .nothing(.notUnderstood) : nil
        }
        let places = meal.value.components.filter { matches($0) && (note.message.answers.componentID ?? $0.id) == $0.id }
            .map { Place.meal(meal, $0) }
        return resolve(places) { place in
            var quantity = place.component.portion.entered
            quantity.unit = correction.to
            quantity.originalText = nil
            return change(.setQuantity(meal: RecordVersion(meal), componentID: place.component.id, quantity))
        }
    }

    // MARK: "Замість молока вода", "заміни гречку на рис"

    private func replacement() -> ConversationReply? {
        guard let (oldName, newText) = replacedPair() else { return nil }
        let found = places(named: oldName, slot: note.slots.first, day: note.entryDay)
        guard !found.isEmpty else { return note.has(IntentWords.replace) ? .nothing(.notFound(oldName)) : nil }
        return resolve(found) { place in
            guard let named = FoodListReader.read(newText).first(where: { !$0.name.isEmpty }) else { return nil }
            let resolved = ItemResolver(context: context).resolve(named, id: place.component.id).component
            guard named.quantity == nil else { return put(resolved, at: place) }
            // The amount stays as it is, also what was left of it and that it is still unknown.
            var swapped = place.component
            swapped.setFood(resolved.food)
            (swapped.link, swapped.assumptions) = (resolved.link, resolved.assumptions)
            return put(swapped, at: place)
        }
    }

    /// What goes and what comes, from "замість X Y", "Y замість X", "заміни X на Y" and "не X, а Y".
    private func replacedPair() -> (old: String, new: String)? {
        let text = note.message.text
        let tokens = TokenizedText(text)
        func words(_ range: Range<Int>) -> String {
            range.isEmpty ? "" : String(text[tokens.sourceRange(range)])
        }
        func namesFood(_ words: String) -> Bool { FoodListReader.read(words).contains { !$0.name.isEmpty } }
        let list = tokens.tokens
        if let marker = list.firstIndex(where: { $0.isWord(IntentWords.instead) }) {
            let before = words(0..<marker)
            if namesFood(before) {
                // "180 г курки замість 200": the number that was wrong names no food.
                let old = words(marker + 1..<list.count)
                return namesFood(old) ? (old, before) : nil
            }
            // "Замість молока вода": the shortest beginning that names something in the diary is what goes.
            for end in marker + 2..<max(marker + 2, list.count) {
                let old = words(marker + 1..<end)
                if !places(named: old, slot: note.slots.first, day: note.entryDay).isEmpty { return (old, words(end..<list.count)) }
            }
            return nil
        }
        if let verb = list.firstIndex(where: { $0.isWord(IntentWords.replace) }) {
            let marks = list.indices.filter { $0 > verb + 1 && $0 + 1 < list.count && list[$0].isWord(["на", "to", "with", "for", "by", "na"]) }
            let pairs = marks.map { (old: words(verb + 1..<$0), new: words($0 + 1..<list.count)) }.filter { namesFood($0.old) && namesFood($0.new) }
            // "Кашу на воді на кашу на молоці"
            return pairs.first { !places(named: $0.old, slot: note.slots.first, day: note.entryDay).isEmpty } ?? pairs.first
        }
        // The amounts in "не 200 г, а 150 г" are read by the quantity parser.
        guard list.first?.isWord(IntentWords.negation) == true, let but = list.firstIndex(where: { $0.isWord(IntentWords.but) }), but > 1,
              but + 1 < list.count, !list[1..<but].contains(where: { $0.kind == .number }) else { return nil }
        return (words(1..<but), words(but + 1..<list.count))
    }

    // MARK: "Відміни соус", "курку відмовили", "банан не їв"

    private func removal() -> ConversationReply? {
        let isOrder = note.has(IntentWords.remove)
        let startsWithout = note.words.first.map(IntentWords.without.contains) ?? false
        let isDenied = !note.denied.isEmpty && note.names.isEmpty
        guard isOrder || startsWithout || isDenied else { return nil }
        guard note.reading.mentions.isEmpty || isDenied else { return isOrder ? lessened() : nil }
        let names = (isDenied ? note.denied.map(\.name) : note.names).map(withoutPreposition)
            .filter { !TextNormalizer.words($0).allSatisfy(IntentWords.everything.contains) }
        guard let name = names.first else { return isOrder ? removedEntry() : nil }
        // "Хліба немає" takes the bread off an order, and says nothing about the bread that was eaten at lunch.
        let isMissing = isDenied && note.has(IntentWords.missing)
        let places = names.map { name in
            places(named: name, slot: note.slots.first, day: note.entryDay).filter { place in
                guard isMissing, case .meal(let meal, _) = place else { return true }
                return meal.value.state == .planned
            }
        }
        guard let first = places.first(where: { !$0.isEmpty }) else {
            guard let meal = current(where: { NameMatcher.score(name, against: $0.title ?? "") >= FoodFinder.threshold }) else {
                return .nothing(.notFound(name))
            }
            return change(.setState(meal: RecordVersion(meal), .voided))
        }
        if names.count > 1, case .meal(let meal, _) = first[0] {
            let gone = Set(places.compactMap { found in found.first { $0.ownerID == meal.id }?.component.id })
            var edited = meal.value
            edited.components.removeAll { gone.contains($0.id) }
            return change(
                edited.components.isEmpty ? .setState(meal: RecordVersion(meal), .voided) : .edit(meal: RecordVersion(meal), edited),
                unused: zip(names, places).filter(\.1.isEmpty).map(\.0)
            )
        }
        if isDenied, saysNotYet, case .meal(let meal, let component) = first[0] {
            // "Сібаса ще не їв": it is still ahead.
            guard meal.value.state == .consumed else { return .nothing(.unchanged(component.food.name)) }
            return takeAway(meal, [component], engine.nextMeal(after: meal.value))
        }
        let neverCame = note.denied.contains { food in
            note.clauses(about: food).contains { $0.has(IntentWords.refused) || $0.has(IntentWords.bring) }
        }
        return resolve(first) { place in
            switch place {
            case .meal(let meal, let component):
                // A plan nobody ate was skipped. A dish the kitchen never brought was no meal at all.
                if isDenied, !neverCame, meal.value.state == .planned, meal.value.components.count == 1 {
                    return change(.setState(meal: RecordVersion(meal), .skipped))
                }
                return change(.removeComponent(meal: RecordVersion(meal), componentID: component.id))
            case .batch(let batch, let component):
                var edited = batch.value
                edited.ingredients.removeAll { $0.id == component.id }
                return edited.ingredients.isEmpty ? nil : change(.editBatch(RecordVersion(batch), edited))
            }
        }
    }

    /// "Видали сніданок", "прибери пропуск", "видали останній запис", and a bare "видали" right after saving.
    private func removedEntry() -> ConversationReply? {
        let day = note.entryDay ?? context.selectedDay
        if note.slots.first != nil || note.has(IntentWords.skipMark) {
            let meals = context.meals.filter { meal in
                (note.slots.first.map { meal.value.slot == $0 } ?? true) && context.day(of: meal.value) == day
            }
            let marks = meals.filter { $0.value.state == .skipped }, entries = meals.filter { $0.value.state != .skipped }
            let meant = note.has(IntentWords.skipMark) || entries.isEmpty ? marks : entries
            guard meant.count <= 1 else { return askWhich(meant.map(\.value)) }
            return meant.first.map { change(.setState(meal: RecordVersion($0), .voided)) } ?? .nothing(.notUnderstood)
        }
        if let id = note.message.answers.entryID, let meal = context.meals.first(where: { $0.id == id }) {
            return change(.setState(meal: RecordVersion(meal), .voided))
        }
        if let meal = context.focusedMeal { return change(.setState(meal: RecordVersion(meal), .voided)) }
        let entries = context.meals.filter { $0.value.state != .skipped }
        // The last entry is the one written last, whenever it was eaten.
        if note.has(IntentWords.last), let latest = entries.max(by: { $0.updatedAt < $1.updatedAt }) {
            return change(.setState(meal: RecordVersion(latest), .voided))
        }
        let shown = entries.filter { context.day(of: $0.value) == day }
        return shown.isEmpty ? nil : askWhich(shown.map(\.value))
    }

    /// "Прибери 50 г рису": that much less of it.
    private func lessened() -> ConversationReply? {
        guard let food = note.foods.first(where: { !$0.name.isEmpty }), let less = food.quantity else { return nil }
        let found = places(named: food.name, slot: note.slots.first, day: note.entryDay)
        guard !found.isEmpty else { return .nothing(.notFound(food.name)) }
        return resolve(found) { place in
            let entered = place.component.portion.entered
            guard place.component.portion.problem != .missing(.amount) else { return nil }
            var edited = place.component
            if less.isShare {
                edited.setPortion(entered.scaled(by: 1 - less.fraction), evidence: edited.portion.evidence)
            } else {
                guard entered.unit == less.unit, entered.value * entered.fraction > less.value * less.fraction else { return nil }
                edited.setPortion(EnteredQuantity(entered.value * entered.fraction - less.value * less.fraction, entered.unit))
            }
            return put(edited, at: place)
        }
    }

    private func withoutPreposition(_ name: String) -> String {
        let words = name.split(separator: " ")
        guard let first = words.first, words.count > 1, IntentWords.without.contains(first.lowercased()) else { return name }
        return words.dropFirst().joined(separator: " ")
    }

    // MARK: "Залишив 50 г рису", "половину рису викинув", "рис не доїв"

    /// The entry keeps what was served, and what was left is taken off it.
    private func leftover() -> ConversationReply? {
        guard let clause = note.clauses.first(where: isLeftover) else { return nil }
        // "Залишив на вечерю" keeps it for later, and "обід не доїв" names the meal it was left at.
        let isKept = clause.has(IntentWords.leave) && note.moments.contains { moment in moment.ranges.contains(where: clause.range.overlaps) }
        // "Половину з'їв, решту викинув": the half says it all.
        guard !isKept, !clause.has(IntentWords.rest) || note.reading.mentions.isEmpty else { return nil }
        // "З'їв сібаса, 50 г залишив" names the food a clause earlier.
        let name = (note.foods + note.denied).first { !$0.name.isEmpty && $0.range.overlaps(clause.range) }?.name ?? note.names.last
        // "Курка 300 г, залишив 100 г" is new food, and what was left belongs to it.
        guard !note.foods.contains(where: {
            !$0.name.isEmpty && $0.quantity != nil && (!$0.deductions.isEmpty || !$0.range.overlaps(clause.range))
        }) else { return nil }
        let left = note.message.answers.left ?? note.reading.mentions.first { $0.range.overlaps(clause.range) }?.quantity
        let reason: PortionDeduction.Reason = clause.has(IntentWords.spoiled) ? .spoiled : .leftover
        func reduced(_ component: MealComponent) -> MealComponent? {
            guard component.portion.problem == nil, let left else { return nil }
            var edited = component
            let quantity = left.isShare ? component.portion.entered.scaled(by: left.fraction) : left
            edited.setPortion(
                component.portion.entered, deductions: component.portion.deductions + [PortionDeduction(reason: reason, quantity: quantity)],
                evidence: component.portion.evidence
            )
            return edited.portion.problem == nil ? edited : nil
        }
        func less(_ place: Place) -> ConversationReply? {
            guard case .meal(let meal, let component) = place else { return nil }
            guard let left else { return askHowMuch(of: component.food.name) }
            // All of it was left.
            if left.unit == .serving, left.value == 1, left.fraction == 1 {
                return change(.removeComponent(meal: RecordVersion(meal), componentID: component.id))
            }
            return reduced(component).map { served(meal, with: [$0]) }
        }
        if let name {
            let found = places(named: name, slot: note.slots.first, day: note.entryDay, onlyRecent: true)
            // What still lies ahead has not been left on a plate.
            let served = found.filter { place in
                guard case .meal(let meal, _) = place else { return false }
                return meal.value.state == .consumed
            }
            return found.isEmpty ? .nothing(.notFound(name)) : resolve(served.isEmpty ? found : served, less)
        }
        let named = note.slots.first.flatMap { slot -> Versioned<MealEntry>? in
            let found = circles(slot: slot, day: note.entryDay).joined().filter { $0.value.slot == slot && isRecent($0.value) }
            return found.first { $0.value.state == .consumed } ?? found.first
        }
        guard let meal = named ?? current(where: isRecent) else { return nil }
        if meal.value.components.count == 1 { return less(.meal(meal, meal.value.components[0])) }
        // A share holds for the whole plate, a weight only for one food.
        guard let left else { return askHowMuch(of: meal.value.displayName) }
        guard left.isShare else { return resolve(meal.value.components.map { .meal(meal, $0) }, less) }
        var edited = meal.value
        edited.components = edited.components.map { reduced($0) ?? $0 }
        return edited == meal.value ? nil : served(meal, with: edited.components)
    }

    /// The entry with these amounts. Food that was left on the plate was served, so a plan came true.
    private func served(_ meal: Versioned<MealEntry>, with components: [MealComponent]) -> ConversationReply {
        var edited = meal.value
        edited.components = edited.components.map { old in components.first { $0.id == old.id } ?? old }
        guard meal.value.state == .planned else { return change(.edit(meal: RecordVersion(meal), edited)) }
        return change(engine.confirming(meal, edited.components, nil))
    }

    private func askHowMuch(of name: String) -> ConversationReply {
        ask(.leftover(name), [Rational(1, 4), Rational(1, 2), Rational(3, 4), 1].map { share in
            (.share(share), { $0.left = EnteredQuantity(1, .serving, fraction: share) })
        })
    }

    private func isLeftover(_ clause: ConversationNote.Clause) -> Bool {
        clause.has(IntentWords.leave) || clause.has(IntentWords.thrownAway) || clause.has(IntentWords.unfinished)
            || (clause.hasNegation && clause.has(IntentWords.finish))
    }

    // MARK: "Додай до обіду 2 скибки хліба"

    private func addition() -> ConversationReply? {
        guard note.has(IntentWords.add) || (note.has(IntentWords.more) && context.focusedMeal != nil) else { return nil }
        let foods = note.foods.filter { !$0.name.isEmpty }
        // "50 g more buckwheat" makes the portion bigger.
        guard !foods.isEmpty, !foods.contains(where: { SpokenAmount(note, of: $0).isDifference }) else { return nil }
        let day = note.entryDay ?? context.selectedDay
        let target: Versioned<MealEntry>? = if let slot = note.slots.first {
            context.meals.first {
                $0.value.slot == slot && context.day(of: $0.value) == day && $0.value.state == .consumed
            }
        } else {
            context.focusedMeal
        }
        guard let target, target.value.state != .skipped else { return nil }
        return change(.addComponents(meal: RecordVersion(target), new(foods)))
    }

    private func new(_ foods: [NamedFood]) -> [MealComponent] {
        let resolver = ItemResolver(context: context)
        return foods.enumerated().map { position, food in
            resolver.resolve(food, id: StableID.make("conversation-item", note.message.id.uuidString, "0-\(position)")).component
        }
    }

    // MARK: "Сібас забрав додому на вечерю"

    private func takenAway() -> ConversationReply? {
        guard let clause = note.clauses.first(where: { clause in
            [IntentWords.carry, IntentWords.leave, IntentWords.move, IntentWords.take].contains(where: clause.has)
        }) else { return nil }
        let isOrder = clause.has(IntentWords.move)
        let destination = note.moments.first { moment in
            (moment.slot != nil || moment.day != nil || moment.dayPart != nil) && (isOrder || moment.ranges.contains(where: clause.range.overlaps))
        }
        // "Забрав каву" is a coffee, "залишив рис" was left on the plate, and "взяв суп на обід" is for later only while that
        // lunch lies ahead.
        let isAlong = destination != nil || clause.has(IntentWords.along)
        let isKept = isOrder || (isAlong && (clause.has(IntentWords.carry) || clause.has(IntentWords.leave)))
            || (clause.has(IntentWords.take) && clause.has(IntentWords.along))
        guard isKept || (destination.map { engine.moment(of: $0, in: note).isPlan } ?? false) else { return nil }
        func when(for meal: MealEntry?) -> ConversationEngine.Moment {
            guard let destination else { return engine.nextMeal(after: meal) }
            var when = self.destination(of: destination, keeping: meal?.slot ?? .dinner)
            // Whatever was taken along has not been eaten yet, even when that meal has begun.
            when.isPlan = true
            if destination.time == nil {
                when.instant = when.slot.instant(on: context.day(of: when), isPlan: true, now: context.now, in: context.calendar)
            }
            return when
        }
        // "Суп доїв, сібас забрав на вечерю": the soup has a verb of its own.
        let foods = note.foods.filter { food in
            !food.name.isEmpty && !note.clauses.contains { $0.range.overlaps(food.range) && $0.hasVerb }
        }
        guard !foods.isEmpty else {
            let stated = note.reading.mentions.first { $0.range.overlaps(clause.range) && $0.role != .context }?.quantity
            let part = note.message.answers.left ?? stated
            return current().flatMap { meal in
                // "Решту забрав на вечерю": nobody knows how much that is.
                part == nil && note.saysRest ? askHowMuch(of: meal.value.displayName) : takenAlong(meal, part, when(for: meal.value))
            }
        }
        // "Курка 300 г, половину залишив на вечерю" has an amount of its own, so it is new food.
        if !isCorrection, foods.contains(where: { $0.quantity != nil && !$0.range.overlaps(clause.range) }), let divided = engine.divided(note) {
            return divided
        }
        // The meal that is named says where the food goes, not where it is.
        let found = foods.map { places(named: $0.name, slot: nil, day: nil, onlyRecent: true) }
        guard let first = found.first(where: { !$0.isEmpty }) else {
            // "Суп з'їв, сібас забрав на вечерю", and neither is in the diary: two entries.
            return isKept && foods.count == note.names.count ? planned(foods, when(for: nil)) : nil
        }
        if first.count > 1 { return resolve(first) { _ in nil } }
        // Food that is planned already is eaten now, or is new.
        guard case .meal(let meal, _) = first[0], isKept || meal.value.state == .consumed else { return nil }
        var shares: [UUID: Rational] = [:], unused: [String] = []
        for (food, places) in zip(foods, found) {
            if let component = places.first(where: { $0.ownerID == meal.id })?.component {
                shares[component.id] = share(of: component, food.quantity)
            } else {
                unused.append(food.name)
            }
        }
        // "З'їв лосось, картоплю залишив на завтра": of a planned dinner the salmon came true.
        let isPartEaten = meal.value.state == .planned && note.saysEaten && shares.count < meal.value.components.count
        if shares.values.allSatisfy({ $0 == 1 }), !isPartEaten {
            return takeAway(meal, meal.value.components.filter { shares[$0.id] != nil }, when(for: meal.value), unused: unused)
        }
        return divide(meal, shares, to: when(for: meal.value), unused: unused)
    }

    /// "Половину залишив на вечерю", "залишив 200 г на вечерю": that part of the entry goes, and without an amount all of it.
    private func takenAlong(_ meal: Versioned<MealEntry>, _ part: EnteredQuantity?, _ when: ConversationEngine.Moment) -> ConversationReply? {
        let components = meal.value.components
        guard let part else { return takeAway(meal, components, when) }
        if !part.isShare, components.count == 1, components[0].portion.problem == .missing(.amount) {
            // Nobody has said how much there was, only how much is kept.
            var edited = meal.value
            edited.components[0].setPortion(ItemResolver.fit(part, [], to: components[0].food))
            (edited.instant, edited.slot, edited.timePrecision) = (when.instant, when.slot, when.precision)
            if edited.state != .planned { try? edited.transition(to: .planned, at: context.now) }
            return change(.edit(meal: RecordVersion(meal), edited))
        }
        guard part.isShare || components.count == 1 else { return resolve(components.map { .meal(meal, $0) }) { _ in nil } }
        let shares = Dictionary(uniqueKeysWithValues: components.map { ($0.id, share(of: $0, part)) })
        return shares.values.allSatisfy { $0 == 1 } ? takeAway(meal, components, when) : divide(meal, shares, to: when)
    }

    private func takeAway(
        _ meal: Versioned<MealEntry>, _ components: [MealComponent], _ when: ConversationEngine.Moment, unused: [String] = []
    ) -> ConversationReply {
        change(.takeAway(
            Set(components.map(\.id)), meal: RecordVersion(meal), to: when.instant, slot: when.slot, precision: when.precision
        ), unused: unused)
    }

    /// "Половину сібаса", "50 г сібаса". Without an amount all of it goes.
    private func share(of component: MealComponent, _ quantity: EnteredQuantity?) -> Rational {
        guard let quantity else { return 1 }
        if quantity.isShare { return quantity.fraction }
        guard let whole = component.portion.resolved?.amount, whole.isPositive,
              let part = Portion(quantity, for: component.food).resolved?.amount else { return 1 }
        return min(1, part / whole)
    }

    /// Nothing like it was logged, so it becomes a plan of its own.
    private func planned(_ foods: [NamedFood], _ when: ConversationEngine.Moment) -> ConversationReply? {
        guard !isCorrection else { return nil }
        let resolver = ItemResolver(context: context)
        let resolved = foods.enumerated().map { position, food in
            var whole = food
            // "Залишив на вечерю" says when, and not that something was left on the plate.
            (whole.deductions, whole.isPartOpen) = ([], false)
            return resolver.resolve(whole, id: StableID.make("conversation-item", note.message.id.uuidString, "0-\(position)"))
        }
        let meal = MealEntry(
            id: StableID.make("conversation-entry", note.message.id.uuidString, "0"), slot: when.slot, state: .proposed,
            instant: when.instant, zoneID: context.calendar.zoneID, timePrecision: when.precision,
            components: resolved.map(\.component), origin: EntryOrigin(.conversation, requestID: note.message.id)
        )
        return .entries([EntryProposal(meal: meal, isPlan: true, items: resolved.map(\.item))])
    }

    // MARK: "Це було вчора", "не обід, а вечеря", "вчорашній сніданок перенеси на сьогодні"

    /// Where an entry goes. What was not said stays as it is.
    private struct Target {
        var slot: MealSlot?
        /// "О 3" may be night or afternoon.
        var times: [LocalTime] = []
        var part: DayPart?
        var day: LocalDate?
        var isEmpty: Bool { slot == nil && times.isEmpty && part == nil && day == nil }
    }

    private func moved() -> ConversationReply? {
        let isOrder = note.has(IntentWords.move)
        let isSwap = note.has(IntentWords.negation) && note.slots.count > 1
        // "Решту доп'ю завтра" is about what is left, and the part that was drunk stays where it is.
        guard note.names.isEmpty, note.denied.isEmpty, note.reading.mentions.isEmpty, note.reading.bareNumbers.isEmpty, !note.moments.isEmpty,
              !note.saysRest, isOrder || isSwap || isCorrection || note.has(IntentWords.correct) || note.words.contains("це")
                  || (context.focusedMeal != nil && !note.has(IntentWords.mealVerbs) && !note.has(IntentWords.drinkVerbs)) else { return nil }
        if isOrder { return movedByOrder() }
        let last = note.moments[note.moments.count - 1]
        var slots = note.slots
        // "Вечеря, а не обід" names the wrong meal last, "це не обід, а вечеря" first.
        let wrong = note.moments.first { moment in
            moment.ranges.contains { range in
                TextNormalizer.words(String(note.message.text[..<range.lowerBound])).last.map(IntentWords.negation.contains) ?? false
            }
        }?.slot
        if isSwap, slots.last == wrong { slots.reverse() }
        let isTimed = note.moments.contains { $0.time != nil || $0.day != nil || $0.dayPart != nil }
        // "Обід був о 15:00" says which one, and "це була вечеря" what it was.
        let source = slots.count > 1 || isTimed ? slots.first : nil
        let named = source.flatMap { slot in
            context.meals.first { meal in
                meal.value.slot == slot && !meal.value.components.isEmpty && context.day(of: meal.value) == context.selectedDay
            }
        }
        guard let meal = named ?? (slots.count > 1 ? nil : current()) else { return nil }
        let target = Target(
            slot: slots.last, times: note.moments.compactMap(\.time).last.map { [$0] } ?? [], part: note.moments.compactMap(\.dayPart).last,
            day: note.moments.compactMap(\.day).last
        )
        return move(meal, to: target, isFuture: last.isFuture == true && note.tense(of: last) != .past)
    }

    /// "На" and "to" stand before the place an entry goes to. Everything else says which entry it is.
    private func movedByOrder() -> ConversationReply? {
        let text = note.message.text, towards: Set<String> = ["на", "до", "to", "into", "till", "until", "na", "do"]
        var source = Target(), target = Target(), names: [String] = []
        for range in note.moments.flatMap(\.ranges).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let first = TextNormalizer.words(String(text[range])).first, before = TextNormalizer.words(String(text[..<range.lowerBound])).last
            let reading = MomentParser.parse(String(text[range]), now: context.now, calendar: context.calendar)
            func fill(_ place: inout Target) {
                place.slot = place.slot ?? reading.slot
                place.part = place.part ?? reading.dayPart
                place.day = place.day ?? reading.day
                if let time = reading.time { place.times = [time] }
                for case .time(let times) in reading.ambiguities { place.times = times }
            }
            if [first, before].contains(where: { $0.map(towards.contains) ?? false }) {
                fill(&target)
            } else {
                fill(&source)
                names.append(String(text[range]))
            }
        }
        // "Перенеси обід, 15:00"
        if target.isEmpty {
            (target.times, target.day) = (source.times, source.day)
            (source.times, source.day) = ([], nil)
        }
        if let word = text.split(whereSeparator: \.isWhitespace).first(where: { ConversationNote.isYesterdays(TextNormalizer.normalize(String($0))) }) {
            source.day = context.today.adding(days: -1)
            names.insert(String(word), at: 0)
        }
        guard !target.isEmpty else { return nil }
        guard source.slot != nil || source.day != nil else { return current().flatMap { move($0, to: target, isFuture: false) } }
        let day = source.day ?? context.selectedDay
        let meals = context.meals.filter { meal in
            !meal.value.components.isEmpty && context.day(of: meal.value) == day && (source.slot.map { meal.value.slot == $0 } ?? true)
                && (note.message.answers.entryID.map { meal.id == $0 } ?? true)
        }
        guard meals.count <= 1 else { return askWhich(meals.map(\.value)) }
        // Another entry is never moved in its place.
        return meals.first.map { move($0, to: target, isFuture: false) ?? .nothing(.unchanged($0.value.displayName)) }
            ?? .nothing(.notFound(names.joined(separator: " ")))
    }

    private func move(_ meal: Versioned<MealEntry>, to target: Target, isFuture: Bool) -> ConversationReply? {
        let current = context.calendar.localTime(of: meal.value.instant)
        func distance(_ time: LocalTime) -> Int { abs(time.minutesFromMidnight - current.minutesFromMidnight) }
        let time = target.times.min { distance($0) < distance($1) }
        let slot = target.slot ?? time.map { .suggested(for: $0) } ?? target.part.map { .suggested(for: $0.typicalTime) } ?? meal.value.slot
        let day = target.day ?? context.day(of: meal.value)
        let kept = slot == meal.value.slot && target.part == nil ? current : nil
        var instant = context.calendar.instant(on: day, at: time ?? kept ?? target.part?.typicalTime ?? slot.typicalTime)
        let precision: TimePrecision = time != nil ? .exact : kept == nil ? .mealSlot : meal.value.timePrecision
        // What lies ahead cannot have been eaten.
        let isPlan = isFuture || day > context.today || (time != nil && instant > context.now)
        if meal.value.state == .consumed {
            if isPlan {
                return change(.takeAway(
                    Set(meal.value.components.map(\.id)), meal: RecordVersion(meal), to: instant, slot: slot, precision: precision
                ))
            }
            instant = min(instant, context.now)
        }
        guard day != context.day(of: meal.value) || slot != meal.value.slot else {
            // "Сніданок був о 9": meals have a day and a name, and nobody sees the hour.
            return time != nil && meal.value.state == .consumed ? .nothing(.unchanged(meal.value.displayName)) : nil
        }
        return change(.move(meal: RecordVersion(meal), to: instant, slot: slot, precision: precision))
    }

    // MARK: "Молоко було 0,2%, 500 мл", "не 200, а 180 г курки", "а ні, 150"

    private func corrected() -> ConversationReply? {
        // "На обід був суп" is new food unless a soup is already there.
        let isStatement = isCorrection || takesBack || note.has(IntentWords.correct) || note.has(IntentWords.reduce) || note.has(IntentWords.enlarge)
        let named = note.foods.filter { !$0.name.isEmpty }
        // "З'їв половину" and "з'їв половину курки" can only be about food that is there.
        let isPart = note.share != nil && !note.saysRest
        guard isStatement || context.focusedMeal != nil || isPart else { return nil }
        guard !named.isEmpty else { return amountOnly() }
        if context.isReviewing {
            if let review = reviewed(named) { return review }
            guard isStatement else { return nil }
        }
        if !isStatement, isPart, named.count == 1, let part = partOfKnown(named[0]) { return part }
        // An eating verb means new food, unless it corrects something.
        guard isStatement || (context.focusedMeal != nil && !note.saysEaten && !note.has(IntentWords.mealVerbs) && !note.has(IntentWords.drinkVerbs))
        else { return nil }
        guard named.count == 1 else { return several(named) }
        let food = named[0]
        if let (base, added) = cookedWith(food) { return addedTo(base, added) }
        let stated = SpokenAmount(note, of: food)
        guard !stated.isEmpty || food.fatPercentage != nil else { return nil }
        var found = places(named: food.name, slot: note.slots.first, day: note.entryDay)
        // The wrong amount says which entry is meant.
        let wrong = rejected.map { wrong in found.filter { $0.component.portion.entered.value == wrong } } ?? []
        if !wrong.isEmpty { found = wrong }
        // Without words of correction, only the entry on screen is meant.
        if !isStatement, !found.contains(where: { $0.ownerID == context.focusedMealID }) { return nil }
        if found.isEmpty { return takesBack ? .nothing(.notFound(food.name)) : nil }
        return resolve(found) { place in
            guard let component = corrected(place.component, by: food, stated) else {
                if food.fatPercentage != nil, food.quantity == nil { return .nothing(.notFound(Self.wording(food))) }
                // Said again without a change it is a second helping, which is pointed out as a possible repeat.
                return isCorrection || takesBack ? .nothing(.unchanged(place.component.food.name)) : nil
            }
            if case .batch(let batch, let old) = place, let question = scopeQuestion(batch.value, old, component) { return question }
            return put(scaled(component, at: place), at: place)
        }
    }

    /// "З'їв половину курки" when chicken was eaten that day. A plan is confirmed instead, and a share of anything else is new food.
    private func partOfKnown(_ food: NamedFood) -> ConversationReply? {
        let stated = SpokenAmount(note, of: food), day = note.entryDay ?? context.selectedDay
        guard stated.isShareOfAll else { return nil }
        let found = places(named: food.name, slot: note.slots.first, day: day).filter { place in
            guard case .meal(let meal, let component) = place else { return false }
            return meal.value.state == .consumed && component.portion.problem != .missing(.amount)
        }
        return resolve(found) { place in
            stated.applied(to: place.component, replacesShare: false).flatMap { put($0, at: place) }
        }
    }

    /// "Не 200, а 180 г", "180 г, а не 200", "180 г замість 200" and "а ні, 150" take back an amount.
    private var takesBack: Bool {
        if rejected != nil { return true }
        let amounts = note.reading.mentions.map(\.range.lowerBound) + note.reading.bareNumbers.map(\.range.lowerBound)
        guard let amount = amounts.min() else { return false }
        // "Ні" does so only right before the amount: "no bread, 200 g rice" is about something else.
        let before = TextNormalizer.words(String(note.message.text[..<amount])).filter { !IntentWords.but.contains($0) }
        return before.first.map(IntentWords.oops.contains) ?? false
            && before.allSatisfy { IntentWords.oops.contains($0) || IntentWords.only.contains($0) || EatingVerbs.tense($0) != nil }
    }

    /// The wrong number in "не 200, а 180 г курки".
    private var rejected: Rational? {
        let tokens = TokenizedText(note.message.text).tokens
        let numbers = tokens.indices.filter { tokens[$0].kind == .number }
        guard numbers.count > 1 else { return nil }
        return numbers.first { index in
            index > 0 && (tokens[index - 1].isWord(IntentWords.negation) || tokens[index - 1].isWord(IntentWords.instead))
        }.flatMap { tokens[$0].value }
    }

    /// The same component with the stated amount and, when the message describes another product, its composition.
    private func corrected(_ component: MealComponent, by food: NamedFood, _ stated: SpokenAmount) -> MealComponent? {
        var edited = component
        if let percentage = food.fatPercentage {
            let match = FoodFinder(context: context).matches(food.name, fatPercentage: percentage).first
            if let match, match.food.name != component.food.name {
                edited.setFood(match.food)
                edited.link = match.link
            } else if match == nil, food.quantity == nil {
                return nil
            }
        }
        edited = stated.applied(to: edited, replacesShare: context.isReviewing || takesBack) ?? edited
        return edited == component ? nil : edited
    }

    /// Two or more foods of one entry, as in "риби було 150 г, а рису 200 г".
    private func several(_ foods: [NamedFood]) -> ConversationReply? {
        var edited: MealEntry?, version: RecordVersion?
        for food in foods {
            let candidates = places(named: food.name, slot: note.slots.first, day: note.entryDay)
            guard case .meal(let meal, let component)? = candidates.first(where: { version == nil || $0.ownerID == version?.id }),
                  let replacement = corrected(component, by: food, SpokenAmount(note, of: food)) else { return nil }
            var entry = edited ?? meal.value
            guard let index = entry.components.firstIndex(where: { $0.id == component.id }) else { return nil }
            entry.components[index] = replacement
            edited = entry
            version = version ?? RecordVersion(meal)
        }
        guard let edited, let version else { return nil }
        return change(.edit(meal: version, edited))
    }

    /// "Курка була на 10 г олії": the amount belongs to what comes after it, and the chicken keeps its own.
    private func cookedWith(_ food: NamedFood) -> (base: String, added: NamedFood)? {
        let text = note.message.text
        guard let amount = note.reading.mentions.first(where: { food.range.overlaps($0.range) && $0.role == .consumed && $0.quantity.isMeasured }),
              amount.range.lowerBound > food.range.lowerBound,
              let last = TextNormalizer.words(String(text[food.range.lowerBound..<amount.range.lowerBound])).last, FoodRelation.isCompanion(last),
              let base = FoodListReader.read(String(text[food.range.lowerBound..<amount.range.lowerBound])).first(where: { !$0.name.isEmpty }),
              let added = FoodListReader.read(String(text[amount.range.lowerBound..<food.range.upperBound])).first(where: { !$0.name.isEmpty })
        else { return nil }
        return (base.name, added)
    }

    private func addedTo(_ name: String, _ added: NamedFood) -> ConversationReply? {
        resolve(places(named: name, slot: note.slots.first, day: note.entryDay)) { place in
            guard case .meal(let meal, _) = place else { return nil }
            return change(.addComponents(meal: RecordVersion(meal), new([added])))
        }
    }

    // MARK: Amounts without a name

    /// "Було 150 г": the food is clear only when one amount in the entry can be meant. A share is about all of it.
    private func amountOnly() -> ConversationReply? {
        let stated = SpokenAmount(note), wrong = rejected
        if stated.isEmpty, saysNotYet || note.has(IntentWords.plan) { return current().flatMap { finish($0.value, of: $0) } }
        // "Половину випив" is a drink, and it was drunk today.
        let isDrink = note.has(IntentWords.drinkVerbs), isEvent = note.saysEaten && !isCorrection && !note.has(IntentWords.correct)
        func fits(_ meal: MealEntry) -> Bool {
            context.isReviewing || ((!isDrink || Self.isPoured(meal)) && (!isEvent || isRecent(meal)))
        }
        guard !stated.isEmpty, let meal = wrong.flatMap({ wrong in current { $0.components.contains { $0.portion.entered.value == wrong } } })
                ?? current(where: fits) else { return nil }
        let own = meal.value.components.filter { $0.link?.batchID == nil || meal.value.components.count == 1 }
            .filter { (note.message.answers.componentID ?? $0.id) == $0.id }
        let replacesShare = context.isReviewing || takesBack
        let open = own.filter(stated.answers)
        // "500 мл" is the milk and not the powder, although both wait for an amount.
        let settled = open.filter { stated.applied(to: $0, replacesShare: replacesShare)?.portion.problem == nil }
        let waiting = settled.isEmpty ? open : settled
        // "Усе" is the whole plate, and "по 150 г" is each food on it.
        let isForAll = waiting.isEmpty ? stated.isShareOfAll || own.count == 1
            : (stated.isForEach || stated.isShareOfAll) && waiting.allSatisfy { $0.portion.problem == .missing(.amount) }
        func applied(to components: [MealComponent]) -> MealEntry {
            var edited = meal.value
            for index in edited.components.indices where components.contains(where: { $0.id == edited.components[index].id }) {
                edited.components[index] = stated.applied(to: edited.components[index], replacesShare: replacesShare) ?? edited.components[index]
            }
            return edited
        }
        if isForAll { return finish(applied(to: waiting.isEmpty ? own : waiting), of: meal) }
        let unit = note.foods.first { $0.quantity != nil }?.quantity?.unit
        let sameKind = own.filter { component in
            guard let unit else { return false }
            return component.portion.entered.unit == unit || (component.portion.entered.unit.needsCalibration && unit.needsCalibration)
        }
        let mistaken = own.filter { $0.portion.entered.value == wrong }
        let fitting = !mistaken.isEmpty ? mistaken : !waiting.isEmpty ? waiting : sameKind.isEmpty ? own : sameKind
        return resolve(fitting.map { Place.meal(meal, $0) }) { finish(applied(to: [$0.component]), of: meal) }
    }

    /// The change with the day and meal that were said together with the amount, and the words that found no place in it.
    private func finish(_ edited: MealEntry, of meal: Versioned<MealEntry>, using foods: [NamedFood]? = nil) -> ConversationReply? {
        var edited = edited
        let used = (foods ?? note.foods.first { $0.quantity != nil }.map { [$0] } ?? []).map(\.range)
            + note.reading.mentions.filter { [.each, .packageNet, .perPackageCount].contains($0.role) }.map(\.range)
        func isUsed(_ clause: ConversationNote.Clause) -> Bool { used.isEmpty || used.contains(where: clause.range.overlaps) }
        // "200 г, решту завтра": tomorrow is about the rest.
        let moment = note.moments.first { moment in
            note.clauses.filter { clause in moment.ranges.contains(where: clause.range.overlaps) }.allSatisfy { isUsed($0) || isOnlyMoment($0) }
        }
        if let moment { time(&edited, by: moment) }
        if note.has(IntentWords.plan) || saysNotYet { try? edited.transition(to: .planned, at: context.now) }
        guard edited != meal.value else { return .nothing(.unchanged(meal.value.displayName)) }
        let unused = note.clauses.filter { clause in
            let isTime = isOnlyMoment(clause) && moment.map { $0.ranges.contains(where: clause.range.overlaps) } ?? false
            // What was thrown away was not eaten, and the amount says so already.
            let isGone = clause.has(IntentWords.rest) && (clause.has(IntentWords.thrownAway) || clause.has(IntentWords.leave))
                && !note.moments.contains { $0.ranges.contains(where: clause.range.overlaps) }
            return !isUsed(clause) && !isTime && !isGone && (
                clause.has(IntentWords.rest) || note.reading.mentions.contains { $0.role != .context && $0.range.overlaps(clause.range) }
                    || note.namesFood(clause) || note.moments.contains { $0.ranges.contains(where: clause.range.overlaps) }
            )
        }.map { String(note.message.text[$0.range]) }
        return change(command(edited, of: meal), unused: unused)
    }

    /// The smallest command that says the same.
    private func command(_ edited: MealEntry, of meal: Versioned<MealEntry>) -> DiaryCommand {
        var same = meal.value
        same.components = edited.components
        let changed = zip(edited.components, meal.value.components).filter { $0 != $1 }.map(\.0)
        guard same == edited, edited.components.map(\.id) == meal.value.components.map(\.id), changed.count == 1 else {
            return .edit(meal: RecordVersion(meal), edited)
        }
        return .replaceComponent(meal: RecordVersion(meal), changed[0])
    }

    private func isOnlyMoment(_ clause: ConversationNote.Clause) -> Bool {
        var rest = String(note.message.text[clause.range])
        for range in note.moments.flatMap(\.ranges) where clause.range.overlaps(range) {
            rest = rest.replacingOccurrences(of: String(note.message.text[range]), with: "")
        }
        return !rest.contains { $0.isLetter || $0.isNumber }
    }

    /// "Ще не їв"
    private var saysNotYet: Bool { note.has(IntentWords.notYet) && note.has(IntentWords.negation) }

    /// "Вчора на вечерю 200 г" also says when. The meal of the entry stays unless another one is named.
    private func time(_ meal: inout MealEntry, by reading: MomentReading) {
        let when = destination(of: reading, keeping: meal.slot)
        meal.slot = when.slot
        meal.instant = when.instant
        meal.timePrecision = when.precision
        let state: MealState = when.isPlan ? .planned : .consumed
        if meal.state != state { try? meal.transition(to: state, at: context.now) }
    }

    // MARK: Foods of a review on screen

    /// "200 г риби і хліб 40 г" while the fish is on screen: what is there gets its amount, and what is new joins it.
    /// `nil` when the words are about another meal.
    private func reviewed(_ named: [NamedFood]) -> ConversationReply? {
        for id in context.reviewed {
            guard let meal = context.meals.first(where: { $0.id == id }) else { continue }
            var edited = meal.value, unknown: [NamedFood] = [], isFound = false
            for food in named {
                let relation = FoodRelation(food.name)
                let index = edited.components.firstIndex { relation.fit($0) >= FoodFinder.threshold }
                    ?? edited.components.firstIndex { FoodRelation.isSameKind(food.name, FoodRelation.head(of: $0.food.name)) }
                guard let index else {
                    unknown.append(food)
                    continue
                }
                isFound = true
                edited.components[index] = corrected(edited.components[index], by: food, SpokenAmount(note, of: food)) ?? edited.components[index]
            }
            // "200 г, і хліб 40 г" after a label: the first amount is of the product on screen.
            if !isFound, let nameless = note.foods.first(where: { $0.name.isEmpty }), let quantity = nameless.quantity,
               let index = edited.components.firstIndex(where: { $0.portion.problem != nil }) {
                edited.components[index].setPortion(ItemResolver.fit(quantity, nameless.alternativeUnits, to: edited.components[index].food))
                isFound = true
            }
            let isWaiting = meal.value.components.contains { $0.portion.problem != nil }
            let when = note.moments.first.map { engine.moment(of: $0, in: note) }
            let isOtherMeal = when.map { $0.slot != meal.value.slot || context.day(of: $0) != context.day(of: meal.value) } ?? false
            // The same soup named for another meal is a second one, unless this one still waits for its amount.
            guard isFound, !isOtherMeal || (isWaiting && unknown.isEmpty) || note.has(IntentWords.correct) || takesBack else { continue }
            edited.components += new(unknown)
            return finish(edited, of: meal, using: note.foods)
        }
        return nil
    }

    // MARK: Shared dishes

    /// "500 мл" of a drink that was split may be all of it or one part. Asked only when the numbers differ and the
    /// message does not say.
    private func scopeQuestion(_ batch: Batch, _ old: MealComponent, _ new: MealComponent) -> ConversationReply? {
        guard note.message.answers.amountScope == nil, !note.has(IntentWords.total), !note.has(IntentWords.perPortion),
              new.portion.entered != old.portion.entered, new.portion.resolved?.amount != old.portion.resolved?.amount,
              let share = part(of: batch) else { return nil }
        return ask(.amountScope(new.portion.entered), [
            (.whole, { $0.amountScope = .whole }), (.portion(share), { $0.amountScope = .portion }),
        ])
    }

    private func scaled(_ component: MealComponent, at place: Place) -> MealComponent {
        guard case .batch(let batch, _) = place, let share = part(of: batch.value),
              note.message.answers.amountScope == .portion
                  || (note.message.answers.amountScope == nil && note.has(IntentWords.perPortion) && !note.has(IntentWords.total))
        else { return component }
        var whole = component
        var quantity = component.portion.entered
        quantity.value = quantity.value / share
        quantity.originalText = nil
        whole.setPortion(quantity)
        return whole
    }

    /// Size of the parts a batch was divided into, when they are equal.
    private func part(of batch: Batch) -> Rational? {
        let shares = Set(BatchLedger(batch: batch, meals: context.meals.map(\.value)).allocations.map(\.fraction))
        guard shares.count == 1, let share = shares.first, share < 1, share.isPositive else { return nil }
        return share
    }

    private func put(_ component: MealComponent, at place: Place) -> ConversationReply? {
        switch place {
        case .meal(let meal, _):
            // "Замість лосося був рис" at dinner time: the plan came true with rice.
            let isDue = meal.value.state == .planned && meal.value.instant.timeIntervalSince(context.now) <= 3 * 3600
            if isDue, !context.isReviewing, note.words.contains(where: { EatingVerbs.tense($0) == .past }) { return served(meal, with: [component]) }
            return change(.replaceComponent(meal: RecordVersion(meal), component))
        case .batch(let batch, _):
            var edited = batch.value
            guard let index = edited.ingredients.firstIndex(where: { $0.id == component.id }) else { return nil }
            edited.ingredients[index] = component
            return change(.editBatch(RecordVersion(batch), edited))
        }
    }

    private static func wording(_ food: NamedFood) -> String {
        guard let fat = food.fatPercentage else { return food.name }
        return food.name + " " + fat.canonicalText.replacingOccurrences(of: ".", with: ",") + " %"
    }
}
