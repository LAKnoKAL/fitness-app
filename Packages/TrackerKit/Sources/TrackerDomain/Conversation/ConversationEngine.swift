import Foundation

/// Works out what a message means for the diary. It runs on the phone, gives the same answer for the same input,
/// and only proposes: every reply is reviewed before anything is stored.
public struct ConversationEngine: Sendable {
    public let context: ConversationContext

    public init(_ context: ConversationContext) { self.context = context }

    public func reply(to message: ConversationMessage) -> ConversationReply {
        let note = ConversationNote(message, in: context)
        guard !note.words.isEmpty else { return .nothing(.notUnderstood) }
        switch message.mode {
        case .menu: return .needsMenu
        case .label: return .needsPicture
        case .log, .correction, nil: break
        }
        if note.isSmallTalk { return .nothing(.notUnderstood) }
        if note.isAboutMedicine { return .medicine }
        if let kilograms = note.bodyWeight {
            return .weight(kilograms: kilograms, at: min(context.now, moment(of: note.moments.first, in: note).instant))
        }
        if message.mode == nil, note.asksAboutTheDay { return .daySummary(note.entryDay ?? context.selectedDay) }
        if message.mode == nil, note.asksForSuggestion { return .needsMenu }
        if let days = dayChoices(note) {
            return .question(ConversationQuestion(topic: .day, options: days.map { day in
                var answered = message
                answered.answers.day = day
                return .init(label: .day(day), message: answered)
            }))
        }
        if message.mode != .correction, note.asksToRepeat {
            if let copy = copy(note) {
                return isPlannedAlready(copy) ? .nothing(.unchanged(copy.meal.displayName)) : .entries([copy])
            }
            // "Те саме, що вчора на вечерю", and nothing was logged for that dinner.
            if note.names.allSatisfy(Self.isReference), note.has(IntentWords.same) || !note.slots.isEmpty {
                return .nothing(.notFound(message.text.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        if message.mode != .log, let reply = ChangeReader(context: context, note: note).reply() { return reply }
        if message.mode == .correction || (message.mode == nil && note.has(IntentWords.correctOrder)) {
            return .nothing(note.names.first.map(ConversationReply.Reason.notFound) ?? .notUnderstood)
        }
        return log(note)
    }

    /// Mode offered for a message. The person sees it and can change it.
    public func suggestedMode(for message: ConversationMessage) -> AssistantMode {
        var open = message
        open.mode = nil
        return switch reply(to: open) {
        case .needsMenu: .menu
        case .needsPicture: .label
        case .change(let proposal): if case .confirmPlan = proposal.command { .log } else { .correction }
        case .question(let question):
            switch question.topic {
            case .day, .liquid: .log
            case .entry, .component, .amountScope, .leftover: .correction
            }
        case .entries, .medicine, .weight, .daySummary, .nothing: .log
        }
    }

    // MARK: New food

    private func log(_ note: ConversationNote) -> ConversationReply {
        if let divided = divided(note) { return divided }
        if note.names.count > 1, let (clause, share) = note.shareOfEverything {
            return log(ConversationNote(note.without([clause]), in: context)).eating(share)
        }
        let foods = note.foods.filter { !$0.name.isEmpty || $0.isRest }
        guard !foods.isEmpty else {
            return eatenAsPlanned(note) ?? .nothing(note.denied.first.map { .notFound($0.name) } ?? .notUnderstood)
        }
        let groups = grouped(foods, in: note).map { (foods: $0.foods, reading: $0.moment, when: moment(of: $0.moment, in: note)) }
        if groups.count == 1 {
            if let question = whichPlan(foods, groups[0].reading, groups[0].when, note) { return question }
            if let match = plan(for: foods, groups[0].reading, groups[0].when, note) {
                let repeats = repeats(in: match.added)
                return .change(ChangeProposal(
                    command: .confirmPlan(
                        meal: RecordVersion(match.plan), components: match.components, at: match.instant, slot: match.slot
                    ),
                    leftOut: match.leftOut, possibleRepeats: match.added.components.filter { added in
                        repeats.contains { $0.componentID == added.id }
                    }
                ))
            }
            if foods.count == 1, let shared = sharedPortion(foods[0], groups[0].reading, groups[0].when, note) { return shared }
            // "Решту рису доїм завтра", and the rest is planned already.
            if foods.count == 1, foods[0].isRest, groups[0].when.isPlan,
               let match = openPlans(with: [(foods[0].name, true)], on: nil, at: nil).first {
                return moved(match.plan, groups[0].reading, groups[0].when)
            }
            if let known = loggedAlready(foods, groups[0].reading, groups[0].when) { return .nothing(.unchanged(known)) }
            if let (plan, edited) = replanned(foods, groups[0].reading, groups[0].when, note) {
                if edited == plan.value { return .nothing(.unchanged(plan.value.displayName)) }
                return .change(ChangeProposal(command: .edit(meal: RecordVersion(plan), edited)))
            }
        }
        var planned: [String] = []
        let entries = groups.enumerated().compactMap { index, group -> EntryProposal? in
            // One of several meals can still be the one that was planned.
            if groups.count > 1, let match = plan(for: group.foods, group.reading, group.when, note) { return entry(match, isPlan: false) }
            if groups.count > 1, let (plan, edited) = replanned(group.foods, group.reading, group.when, note) {
                planned.append(plan.value.displayName)
                return edited == plan.value ? nil : EntryProposal(meal: edited, isPlan: true, items: [], plan: plan)
            }
            let named = group.foods.filter { !$0.name.isEmpty }
            return named.isEmpty ? nil : entry(named, group.when, note.message, index: index)
        }
        guard !entries.isEmpty else { return .nothing(planned.first.map { .unchanged($0) } ?? .notUnderstood) }
        return withLiquid(entries, note)
    }

    /// New food of which a part is kept: "курка 300 г, половину залишив на вечерю", "купив курку 500 г, з'їв 200 г, решту на
    /// завтра". Both parts together are never more than the whole.
    func divided(_ note: ConversationNote) -> ConversationReply? {
        func stated(_ clause: ConversationNote.Clause) -> EnteredQuantity? {
            note.reading.mentions.first { clause.range.overlaps($0.range) }?.quantity
        }
        guard let kept = note.clauses.last(where: { $0.has(IntentWords.rest) || $0.has(IntentWords.leave) || $0.has(IntentWords.carry) }),
              let later = note.moments.last(where: { reading in
                  reading.ranges.contains(where: kept.range.overlaps) && moment(of: reading, in: note).isPlan
              }) else { return nil }
        // "З'їв 200 г" and "половину випив" say how much of it was eaten.
        let eaten = note.clauses.first { clause in
            clause.range != kept.range && !note.namesFood(clause) && stated(clause).map { $0.isShare || clause.saysEaten } ?? false
        }
        // "Курка 300 г, залишив на вечерю" keeps all of it.
        guard kept.has(IntentWords.rest) || eaten != nil || stated(kept) != nil else { return nil }
        let whole = log(ConversationNote(note.without([eaten, kept].compactMap(\.self)), in: context))
        if case .question(let question) = whole {
            return .question(ConversationQuestion(topic: question.topic, options: question.options.map { option in
                var message = option.message
                message.text = note.message.text
                return .init(label: option.label, message: message)
            }))
        }
        guard case .entries(let entries) = whole, entries.count == 1, !entries[0].isPlan else { return nil }
        var now = entries[0]
        let named = FoodListReader.read(String(note.message.text[kept.range])).first { !$0.name.isEmpty }.map { FoodRelation($0.name) }
        var shared = now.meal.components.indices.filter { index in
            named.map { $0.fit(now.meal.components[index]) >= FoodFinder.threshold } ?? true
        }
        // A share holds for the whole plate, a weight for the food that was named last.
        if let part = stated(kept) ?? eaten.flatMap(stated), !part.isShare { shared = shared.suffix(1) }
        var rest: [MealComponent] = []
        for index in shared {
            let component = now.meal.components[index]
            let whole = component.portion.problem == .missing(.amount) ? nil : component.portion.entered
            let parts = Self.parts(of: whole, eaten: eaten.flatMap(stated), kept: stated(kept))
            func part(_ quantity: EnteredQuantity?, id: UUID) -> MealComponent {
                let food = component.food, evidence = component.portion.evidence
                return MealComponent(
                    id: id, food: food, portion: quantity.map { Portion($0, evidence: evidence, for: food) } ?? .unknown(for: food),
                    link: component.link, assumptions: component.assumptions
                )
            }
            now.meal.components[index] = part(parts.eaten, id: component.id)
            rest.append(part(parts.kept, id: StableID.make("conversation-item", component.id.uuidString, "rest")))
        }
        guard !rest.isEmpty else { return nil }
        now.possibleRepeats = repeats(in: now.meal)
        return .entries([now, self.kept(rest, of: now, for: later, in: note)])
    }

    /// What was eaten and what is kept. `nil` is asked for in the review.
    private static func parts(
        of whole: EnteredQuantity?, eaten: EnteredQuantity?, kept: EnteredQuantity?
    ) -> (eaten: EnteredQuantity?, kept: EnteredQuantity?) {
        guard let part = kept ?? eaten else {
            // "Половину піци з'їв, решту на завтра" and "рис 200 г, решту доїм завтра"
            return (whole, whole.flatMap { $0.fraction < 1 ? $0.eating(1 - $0.fraction) : nil })
        }
        let taken: EnteredQuantity?, left: EnteredQuantity?
        if part.isShare {
            (taken, left) = (whole?.scaled(by: part.fraction), whole?.scaled(by: 1 - part.fraction))
        } else {
            taken = part
            // "Зварив суп 2 л, з'їв 300 г": how much two litres weigh is not known.
            left = whole.flatMap { whole in
                let rest = whole.value * whole.fraction - part.value * part.fraction
                return whole.unit == part.unit && rest.isPositive ? EnteredQuantity(rest, whole.unit) : nil
            }
        }
        return kept == nil ? (taken, left) : (left, taken)
    }

    private func kept(
        _ rest: [MealComponent], of entry: EntryProposal, for later: MomentReading, in note: ConversationNote
    ) -> EntryProposal {
        var plan = entry
        let when = moment(of: later, in: note)
        plan.meal.id = StableID.make("conversation-entry", note.message.id.uuidString, "rest")
        if later.slot != nil || later.dayPart != nil || later.time != nil { plan.meal.slot = when.slot }
        plan.meal.instant = later.time != nil
            ? when.instant : plan.meal.slot.instant(on: context.day(of: when), isPlan: true, now: context.now, in: context.calendar)
        plan.meal.timePrecision = later.time != nil ? .exact : .mealSlot
        plan.meal.components = rest
        (plan.isPlan, plan.items, plan.possibleRepeats) = (true, [], [])
        return plan
    }

    /// "Вівсянка на сніданок, а на вечерю сібас" is two entries.
    private func grouped(_ foods: [NamedFood], in note: ConversationNote) -> [(foods: [NamedFood], moment: MomentReading?)] {
        guard let first = note.moments.first else { return [(foods, nil)] }
        var groups: [(foods: [NamedFood], moment: MomentReading?)] = []
        for food in foods {
            func starts(_ moment: MomentReading) -> String.Index? { moment.ranges.map(\.lowerBound).min() }
            let own = note.moments.first { $0.ranges.contains { food.range.overlaps($0) } }
            let near = note.moments.last { moment in starts(moment).map { $0 < food.range.lowerBound } ?? false } ?? first
            // "З'їв яблуко, на вечерю буде сібас": the apple has a verb of its own, and dinner is not about it.
            let words = note.clauses.filter { $0.range.overlaps(food.range) }.flatMap(\.words)
            let isElsewhere = own == nil && self.moment(of: near, in: note).isPlan && words.contains { EatingVerbs.tense($0) == .past }
            let moment = isElsewhere ? nil : own ?? near
            if let last = groups.last, last.moment == moment {
                groups[groups.count - 1].foods.append(food)
            } else {
                groups.append(([food], moment))
            }
        }
        return groups
    }

    private func entry(_ foods: [NamedFood], _ when: Moment, _ message: ConversationMessage, index: Int) -> EntryProposal {
        let resolver = ItemResolver(context: context)
        let resolved = foods.enumerated().map { position, food in
            resolver.resolve(food, id: StableID.make("conversation-item", message.id.uuidString, "\(index)-\(position)"))
        }
        let meal = MealEntry(
            id: StableID.make("conversation-entry", message.id.uuidString, String(index)), slot: when.slot,
            state: .proposed, instant: when.instant, zoneID: context.calendar.zoneID, timePrecision: when.precision,
            components: resolved.map(\.component), origin: EntryOrigin(.conversation, requestID: message.id)
        )
        return EntryProposal(
            meal: meal, isPlan: when.isPlan, items: resolved.map(\.item), possibleRepeats: when.isPlan ? [] : repeats(in: meal)
        )
    }

    /// Food that is already in the diary that day, in the same amount. `isSeen` is food in a picture, whose amount is only an
    /// estimate or missing.
    func repeats(in meal: MealEntry, isSeen: Bool = false) -> [EntryProposal.PossibleRepeat] {
        let sameDay = context.meals.map(\.value).filter {
            $0.id != meal.id && $0.state == .consumed && context.day(of: $0) == context.day(of: meal)
        }
        return meal.components.compactMap { component in
            let earlier = sameDay.first { other in
                other.components.contains { known in
                    let isSameFood = NameMatcher.score(component.food.name, against: known.food.name) >= 0.9
                        || FoodRelation.isSameKind(component.food.name, FoodRelation.head(of: known.food.name))
                    return isSameFood && Self.isSameAmount(component, known, isSeen: isSeen)
                }
            }
            return earlier.map { .init(componentID: component.id, earlierMealID: $0.id) }
        }
    }

    private static func isSameAmount(_ new: MealComponent, _ known: MealComponent, isSeen: Bool) -> Bool {
        guard let amount = known.portion.resolved?.amount, let portion = new.portion.resolved else { return isSeen }
        guard new.food.basis.unit == known.food.basis.unit else { return false }
        if isSeen, let low = portion.low, let high = portion.high { return low <= amount && amount <= high }
        return portion.amount == amount
    }

    // MARK: "Те саме, що вчора на вечерю"

    /// The named meal again, for now. With a food in the message only that food is copied.
    /// "Те саме", "to samo co": words that point at an entry and name no food.
    private static func isReference(_ name: String) -> Bool {
        let words = [IntentWords.same, IntentWords.that, IntentWords.question, ["як", "like", "jak", "for"]]
        return TextNormalizer.words(name).allSatisfy { word in words.contains { $0.contains(word) } }
    }

    private func copy(_ note: ConversationNote) -> EntryProposal? {
        let slot = note.slots.first
        let name = note.names.first { !Self.isReference($0) }
        let source = context.meals.map(\.value).first { meal in
            meal.state == .consumed && !meal.components.isEmpty
                && (slot.map { meal.slot == $0 } ?? true) && (note.entryDay.map { context.day(of: meal) == $0 } ?? true)
                && (name.map { name in meal.components.contains { Self.score(name, $0) >= FoodFinder.threshold } } ?? true)
        }
        guard let source else { return nil }
        // "Повтори сніданок" said at noon is about the breakfast nobody logged yet.
        let isLogged = context.meals.contains {
            $0.value.state == .consumed && $0.value.slot == slot && context.day(of: $0.value) == context.selectedDay
        }
        var reading = MomentReading()
        if !isLogged { reading.slot = slot }
        let when = moment(of: reading.slot == nil ? nil : reading, tense: nil)
        // Yesterday's shake is not today's shake, so a copy never draws from the same batch.
        let components = source.components
            .filter { component in name.map { Self.score($0, component) >= FoodFinder.threshold } ?? true }
            .enumerated().map { position, component in
                MealComponent(
                    id: StableID.make("conversation-item", note.message.id.uuidString, "0-\(position)"), food: component.food,
                    portion: component.portion, link: component.link?.batchID == nil ? component.link : nil,
                    assumptions: component.assumptions
                )
            }
        let meal = MealEntry(
            id: StableID.make("conversation-entry", note.message.id.uuidString, "0"), title: name == nil ? source.title : nil,
            slot: when.slot, state: .proposed, instant: when.instant, zoneID: context.calendar.zoneID,
            timePrecision: when.precision, components: components, origin: EntryOrigin(.repeated, requestID: note.message.id)
        )
        return EntryProposal(meal: meal, isPlan: when.isPlan, items: [], possibleRepeats: when.isPlan ? [] : repeats(in: meal))
    }

    // MARK: When

    /// When something was or will be eaten. The hour is kept only when somebody said it.
    struct Moment: Equatable {
        var instant: Date
        var slot: MealSlot
        var precision: TimePrecision
        /// It lies ahead, and nothing says it was eaten.
        var isPlan: Bool
    }

    func moment(of reading: MomentReading?, in note: ConversationNote) -> Moment { moment(of: reading, tense: note.tense(of: reading)) }

    /// What was not said comes from the day on screen, and from the clock when that day is today.
    func moment(of reading: MomentReading?, tense: VerbTense?) -> Moment {
        let day = day(of: reading, tense), now = context.now
        let isToday = day == context.today, isAhead = day > context.today
        if let reading, let time = reading.time {
            let stated = context.calendar.instant(on: day, at: time), isPlan = isAhead || (tense != .past && stated > now)
            return Moment(
                instant: isPlan ? stated : min(stated, now), slot: reading.slot ?? .suggested(for: time), precision: .exact, isPlan: isPlan
            )
        }
        if let reading, let slot = reading.slot ?? reading.dayPart.map({ .suggested(for: $0.typicalTime) }) {
            let isPlan = isAhead || (isToday && tense != .past && (tense == .future || hoursUntilStart(of: reading) > 0))
            // "На обід" written at 12:30 is not about 13:00.
            return Moment(
                instant: slot.instant(on: day, isPlan: isPlan, now: now, in: context.calendar), slot: slot, precision: .mealSlot, isPlan: isPlan
            )
        }
        guard isToday else {
            return Moment(instant: context.calendar.instant(on: day, at: .noon), slot: .snack, precision: .dayOnly, isPlan: isAhead)
        }
        return Moment(
            instant: now, slot: .suggested(for: context.calendar.localTime(of: now)), precision: .exact, isPlan: tense == .future
        )
    }

    private func day(of reading: MomentReading?, _ tense: VerbTense?) -> LocalDate {
        if let day = reading?.day { return day }
        // Nobody has eaten anything tomorrow, whatever day is on screen.
        if tense == .past, context.selectedDay > context.today { return context.today }
        if isAboutLastEvening(reading, tense: tense) { return context.selectedDay.adding(days: -1) }
        return tense == .future && isOver(reading) ? context.today.adding(days: 1) : context.selectedDay
    }

    /// "На сніданок з'їм вівсянку", said in the evening, is about tomorrow. Lunch at two is only late.
    private func isOver(_ reading: MomentReading?) -> Bool {
        guard let reading, context.selectedDay == context.today,
              let time = reading.time ?? reading.slot?.typicalTime ?? reading.dayPart?.typicalTime else { return false }
        let margin: TimeInterval = reading.time == nil ? 4 * 3600 : 0
        return context.calendar.instant(on: context.today, at: time).addingTimeInterval(margin) < context.now
    }

    /// Food of the day before that was told late: "на вечерю сібас" at half past midnight, "о 22:00 з'їв яблуко" or "повечеряв"
    /// at nine in the morning.
    func isAboutLastEvening(_ reading: MomentReading?) -> Bool {
        isAboutLastEvening(reading, tense: reading?.isFuture.map { $0 ? .future : .past })
    }

    private func isAboutLastEvening(_ reading: MomentReading?, tense: VerbTense?) -> Bool {
        guard let reading, reading.day == nil, tense != .future, context.selectedDay == context.today else { return false }
        let clock = context.calendar.localTime(of: context.now), isNight = clock.hour < 4
        if let time = reading.time { return time > clock && (tense == .past || (isNight && time.hour >= 17)) }
        return (isNight && (reading.slot == .dinner || reading.dayPart == .evening)) || (tense == .past && hoursUntilStart(of: reading) >= 4)
    }

    /// "Пообідав" at ten may be an early lunch or yesterday's. Only the person knows.
    private func dayChoices(_ note: ConversationNote) -> [LocalDate]? {
        if let days = note.dayChoices { return days }
        guard note.moments.count == 1, note.moments[0].day == nil, note.moments[0].time == nil, context.selectedDay == context.today,
              !isAboutLastEvening(note.moments[0], tense: note.tense(of: note.moments[0])),
              note.tense(of: note.moments[0]) == .past, hoursUntilStart(of: note.moments[0]) > 0 else { return nil }
        return [context.today.adding(days: -1), context.today]
    }

    /// Hours until the named meal or part of the day can begin, 0 once it can be under way.
    private func hoursUntilStart(of reading: MomentReading) -> Int {
        let start = switch (reading.slot, reading.dayPart) {
        case (.breakfast, _), (nil, .morning): 4
        case (.lunch, _): 11
        case (nil, .afternoon): 12
        case (.dinner, _), (nil, .evening): 17
        case (nil, .night): 21
        case (.snack, _), (nil, nil): 0
        }
        return max(0, start - context.calendar.localTime(of: context.now).hour)
    }

    /// Food kept for later without a word about when is for the next main meal.
    func nextMeal(after meal: MealEntry?) -> Moment {
        let isDinnerAhead = context.calendar.localTime(of: context.now).hour < 17 && meal?.slot != .dinner
        let day = isDinnerAhead ? context.today : context.today.adding(days: 1), slot: MealSlot = isDinnerAhead ? .dinner : .lunch
        return Moment(
            instant: slot.instant(on: day, isPlan: true, now: context.now, in: context.calendar), slot: slot, precision: .mealSlot, isPlan: true
        )
    }

    // MARK: Plans

    /// A plan that came true, with what was really eaten.
    struct FulfilledPlan {
        let plan: Versioned<MealEntry>
        let components: [MealComponent]
        /// Food that was not planned.
        let added: MealEntry
        /// Parts of the plan that were not mentioned. They are left out and shown.
        let leftOut: [MealComponent]
        /// `nil` keeps the time of the plan.
        let instant: Date?
        /// Set when it was eaten at another meal than planned.
        let slot: MealSlot?
    }

    /// Eating what was planned confirms the plan, so the food exists once.
    private func plan(
        for foods: [NamedFood], _ reading: MomentReading?, _ when: Moment, _ note: ConversationNote
    ) -> FulfilledPlan? {
        guard !when.isPlan else { return nil }
        let isNamed = reading.map { $0.slot != nil || $0.dayPart != nil || $0.time != nil } ?? false
        guard let match = fittingPlans(foods, reading, when, note).first else { return nil }
        let isDrink = note.has(IntentWords.drinkVerbs)
        var components: [MealComponent] = [], leftOut: [MealComponent] = []
        for component in match.plan.value.components {
            if let index = match.matched[component.id] {
                components.append(match.whole.contains(index) ? component : eaten(foods[index], of: component, note))
            } else if isDrink, Self.isLiquid(component) {
                components.append(component)
            } else {
                leftOut.append(component)
            }
        }
        let resolver = ItemResolver(context: context)
        let added = match.extra.filter { !foods[$0].name.isEmpty }.enumerated().map { position, index in
            resolver.resolve(
                foods[index], id: StableID.make("conversation-item", note.message.id.uuidString, "extra-\(position)")
            ).component
        }
        return fulfilled(match.plan, components, added: added, leftOut: leftOut, isNamed ? when : nil)
    }

    /// "Повечеряв" and "усе за планом" name no food, and mean what was planned.
    private func eatenAsPlanned(_ note: ConversationNote) -> ConversationReply? {
        let saysPlanned = note.has(IntentWords.asPlanned), isPast = note.tense(of: note.moments.first) == .past
        guard note.denied.isEmpty, note.slots.count == 1 || (note.slots.isEmpty && saysPlanned),
              isPast || (saysPlanned && note.has(IntentWords.everything)) else { return nil }
        let when = moment(of: note.moments.first, in: note), slot = note.slots.first
        let plan = context.meals.first { meal in
            // Without a name it is the meal whose time has come.
            let isMeant = slot.map { $0 == meal.value.slot } ?? (meal.value.instant.timeIntervalSince(context.now) <= 3 * 3600)
            return meal.value.state == .planned && !meal.value.components.isEmpty && isMeant && context.day(of: meal.value) == context.day(of: when)
        }
        guard !when.isPlan, let plan else { return nil }
        return .change(ChangeProposal(command: confirming(plan, plan.value.components, nil)))
    }

    /// "На вечерю лосось", and that dinner is planned already: the plan takes the new amounts and foods, and no second one is made.
    private func replanned(
        _ foods: [NamedFood], _ reading: MomentReading?, _ when: Moment, _ note: ConversationNote
    ) -> (plan: Versioned<MealEntry>, edited: MealEntry)? {
        guard when.isPlan else { return nil }
        let isNamed = reading.map { $0.slot != nil || $0.dayPart != nil || $0.time != nil } ?? false
        let matches = openPlans(with: foods.map { ($0.name, $0.isRest) }, on: context.day(of: when), at: isNamed ? when.slot : nil)
        guard let match = matches.first(where: { !isNamed || $0.plan.value.slot == when.slot }) else { return nil }
        let resolver = ItemResolver(context: context)
        var edited = match.plan.value
        edited.components = edited.components.map { component in
            match.matched[component.id].map { match.whole.contains($0) ? component : eaten(foods[$0], of: component, note) } ?? component
        } + match.extra.filter { !foods[$0].name.isEmpty }.map { index in
            resolver.resolve(foods[index], id: StableID.make("conversation-item", note.message.id.uuidString, "plan-\(index)")).component
        }
        return (match.plan, edited)
    }

    /// "На обід була гречка з куркою", and today's lunch is called just that.
    private func loggedAlready(_ foods: [NamedFood], _ reading: MomentReading?, _ when: Moment) -> String? {
        guard foods.count == 1, foods[0].quantity == nil, !foods[0].isRest, !when.isPlan, reading?.slot != nil else { return nil }
        return context.meals.first { meal in
            meal.value.state == .consumed && meal.value.slot == when.slot && context.day(of: meal.value) == context.day(of: when)
                && NameMatcher.score(foods[0].name, against: meal.value.title ?? "") >= FoodFinder.threshold
        }?.value.displayName
    }

    /// "Повтори вчорашню вечерю", when the same dinner is planned.
    private func isPlannedAlready(_ entry: EntryProposal) -> Bool {
        func content(_ meal: MealEntry) -> Set<String> {
            Set(meal.components.map { $0.food.name + " " + ($0.portion.resolved?.amount.canonicalText ?? "") })
        }
        return entry.isPlan && context.meals.contains { meal in
            meal.value.state == .planned && meal.value.slot == entry.meal.slot && context.day(of: meal.value) == context.day(of: entry.meal)
                && content(meal.value) == content(entry.meal)
        }
    }

    /// Plans that fit what was eaten equally well.
    private func fittingPlans(
        _ foods: [NamedFood], _ reading: MomentReading?, _ when: Moment, _ note: ConversationNote
    ) -> [PlanMatch] {
        let isNamed = reading.map { $0.slot != nil || $0.dayPart != nil || $0.time != nil } ?? false
        let day = reading?.day ?? (isNamed && context.day(of: when) != context.selectedDay ? context.day(of: when) : nil)
        let matches = openPlans(with: foods.map { ($0.name, $0.isRest) }, on: day, at: isNamed ? when.slot : nil)
        return note.message.answers.entryID.map { id in matches.filter { $0.plan.id == id } } ?? matches
    }

    /// "Match a single known plan", and with several ask which one came true.
    private func whichPlan(
        _ foods: [NamedFood], _ reading: MomentReading?, _ when: Moment, _ note: ConversationNote
    ) -> ConversationReply? {
        guard !when.isPlan else { return nil }
        let matches = fittingPlans(foods, reading, when, note)
        guard matches.count > 1 else { return nil }
        return .question(ConversationQuestion(topic: .entry, options: matches.prefix(5).map { match in
            var answered = note.message
            answered.answers.entryID = match.plan.id
            return .init(label: .entry(match.plan.value), message: answered)
        }))
    }

    /// "Половину сібаса" is half of the planned one, and "150 г" replaces what was planned.
    private func eaten(_ food: NamedFood, of component: MealComponent, _ note: ConversationNote) -> MealComponent {
        guard food.isRest, let share = note.share else {
            return SpokenAmount(note, of: food).applied(to: component, replacesShare: false) ?? component
        }
        // "Половину решти": the plan is the rest.
        var half = component
        half.setPortion(component.portion.entered.scaled(by: share), evidence: component.portion.evidence)
        return half
    }

    /// `when` is what the person said about it. Without words the plan keeps its time, unless that still lies ahead.
    func fulfilled(
        _ plan: Versioned<MealEntry>, _ components: [MealComponent], added: [MealComponent], leftOut: [MealComponent], _ when: Moment?
    ) -> FulfilledPlan {
        var new = plan.value
        new.components = added
        new.instant = when?.instant ?? min(plan.value.instant, context.now)
        // Dinner that was eaten at two in the afternoon was lunch.
        let isEarly = when == nil && plan.value.instant.timeIntervalSince(context.now) > 3 * 3600
        let slot = when?.slot ?? (isEarly ? .suggested(for: context.calendar.localTime(of: context.now)) : plan.value.slot)
        return FulfilledPlan(
            plan: plan, components: components + added, added: new, leftOut: leftOut,
            instant: new.instant == plan.value.instant ? nil : new.instant, slot: slot == plan.value.slot ? nil : slot
        )
    }

    func confirming(_ plan: Versioned<MealEntry>, _ components: [MealComponent], _ when: Moment?) -> DiaryCommand {
        let done = fulfilled(plan, components, added: [], leftOut: [], when)
        return .confirmPlan(meal: RecordVersion(plan), components: done.components, at: done.instant, slot: done.slot)
    }

    /// The same as an entry that can be edited before it is confirmed.
    func entry(_ match: FulfilledPlan, isPlan: Bool, items: [ProposedItem] = [], isSeen: Bool = false) -> EntryProposal {
        var meal = match.plan.value
        meal.components = match.components
        if let instant = match.instant { meal.instant = instant }
        if let slot = match.slot { meal.slot = slot }
        return EntryProposal(
            meal: meal, isPlan: isPlan, items: items, possibleRepeats: repeats(in: match.added, isSeen: isSeen), plan: match.plan,
            leftOut: match.leftOut
        )
    }

    struct PlanMatch {
        let plan: Versioned<MealEntry>
        /// Index of the food for each part of the plan.
        let matched: [UUID: Int]
        let extra: [Int]
        /// Foods that name the plan itself, so a stated amount cannot belong to one of its parts.
        let whole: Set<Int>
    }

    /// The open plans with most of these foods, more than one when they fit equally well. Without a day they are of today or
    /// yesterday, and the meal that was named comes first.
    func openPlans(with foods: [(name: String, isRest: Bool)], on day: LocalDate?, at slot: MealSlot?) -> [PlanMatch] {
        let plans = context.meals.filter { meal in
            guard meal.value.state == .planned else { return false }
            let planned = context.day(of: meal.value)
            return day.map { planned == $0 }
                ?? (planned <= max(context.today, context.selectedDay) && planned.days(until: context.selectedDay) <= 1)
        }
        let relations = foods.map { FoodRelation($0.name) }
        var found: [PlanMatch] = []
        for plan in plans {
            // "Риба" and nothing more is the planned sea bass when it is eaten at that meal. At another one it may be any fish.
            let isSameMeal = slot == nil || slot == plan.value.slot
            var matched: [UUID: Int] = [:], extra: [Int] = [], whole: Set<Int> = []
            for (index, food) in foods.enumerated() {
                func fit(_ component: MealComponent) -> Double {
                    let isSameKind = isSameMeal && NameMatcher.keywords(food.name).count == 1
                        && FoodRelation.isSameKind(food.name, FoodRelation.head(of: component.food.name))
                    return max(relations[index].fit(component), isSameKind ? FoodFinder.threshold : 0)
                }
                let open = plan.value.components.filter { matched[$0.id] == nil && fit($0) >= FoodFinder.threshold }
                if let component = open.max(by: { fit($0) < fit($1) }) {
                    matched[component.id] = index
                } else if food.isRest, plan.value.components.count == 1 {
                    matched[plan.value.components[0].id] = index
                } else if matched.isEmpty, NameMatcher.score(food.name, against: plan.value.title ?? "") >= FoodFinder.threshold {
                    // "Лосось з картоплею" is what the plan is called.
                    for component in plan.value.components { matched[component.id] = index }
                    if plan.value.components.count > 1 { whole.insert(index) }
                } else {
                    extra.append(index)
                }
            }
            if !matched.isEmpty { found.append(PlanMatch(plan: plan, matched: matched, extra: extra, whole: whole)) }
        }
        func rank(_ match: PlanMatch) -> Int { match.matched.count * 2 + (match.plan.value.slot == slot ? 1 : 0) }
        let best = found.map(rank).max()
        return found.filter { rank($0) == best }
    }

    static func score(_ name: String, _ component: MealComponent) -> Double {
        let wanted = SearchableName(name)
        let shown = [component.food.name, component.food.brand.map { $0 + " " + component.food.name }].compactMap { $0 }.map(SearchableName.init)
        // "З'їв сібаса" also finds what the diary calls "Сибас запечений".
        let names = shown + (ReferenceFoods.food(of: component.food)?.searchable ?? [])
        return names.map { NameMatcher.score(wanted, against: $0) }.max() ?? 0
    }

    private static func isLiquid(_ component: MealComponent) -> Bool {
        component.portion.entered.unit == .milliliter || component.food.basis.unit == .milliliter
    }

    // MARK: Shared dishes

    /// "Допив решту коктейлю": the part comes from the batch, so its ingredients are not logged again.
    private func sharedPortion(
        _ food: NamedFood, _ reading: MomentReading?, _ when: Moment, _ note: ConversationNote
    ) -> ConversationReply? {
        let isRest = food.isRest || note.has(IntentWords.finish)
        guard isRest || note.share != nil, let shared = openBatch(named: food.name) else { return nil }
        guard shared.left.isPositive else { return .nothing(.batchFinished(shared.batch.value.name)) }
        let share = isRest ? shared.left * (note.share ?? 1) : note.share ?? shared.left
        // The rest is usually planned already. That plan moves or comes true, and no second one is made.
        if isRest, let holder = shared.plans.first {
            // With several plans each keeps its own part.
            let parts = holder.value.components.filter { $0.link?.batchID == shared.batch.id }.compactMap { $0.portion.resolved?.amount }
            let whole = shared.plans.count == 1 ? shared.left : parts.sum()
            return rest(of: shared.batch.value, whole * (note.share ?? 1), in: holder, reading, when)
        }
        let component = DiaryEditor.component(
            of: shared.batch.value, EnteredQuantity(1, .batch, fraction: share),
            id: StableID.make("conversation-item", note.message.id.uuidString, "0-0")
        )
        var when = when
        if when.precision == .dayOnly, let earlier = shared.portions.last {
            // "Решту доп'ю завтра" is for the same meal as the first half.
            when.slot = earlier.value.slot
            when.instant = when.slot.instant(on: context.day(of: when), isPlan: when.isPlan, now: context.now, in: context.calendar)
            when.precision = .mealSlot
        }
        let meal = MealEntry(
            id: StableID.make("conversation-entry", note.message.id.uuidString, "0"), title: shared.batch.value.name,
            slot: when.slot, state: .proposed, instant: when.instant, zoneID: context.calendar.zoneID,
            timePrecision: when.precision, components: [component], origin: EntryOrigin(.batch, requestID: note.message.id)
        )
        return .entries([EntryProposal(meal: meal, isPlan: when.isPlan, items: [])])
    }

    struct SharedDish {
        let batch: Versioned<Batch>
        /// Neither eaten nor thrown away.
        let left: Rational
        /// Entries that took part of it, oldest first.
        let portions: [Versioned<MealEntry>]
        var plans: [Versioned<MealEntry>] { portions.filter { $0.value.state == .planned } }
    }

    /// The latest shared dish with this name.
    func openBatch(named name: String) -> SharedDish? {
        let open = context.batches.filter { batch in
            let age = context.now.timeIntervalSince(batch.value.createdAt)
            return age >= 0 && age < 14 * 86_400 && (name.isEmpty || NameMatcher.score(name, against: batch.value.name) >= FoodFinder.threshold)
        }.sorted { $0.value.createdAt > $1.value.createdAt }
        guard let batch = open.first else { return nil }
        let portions = context.meals.filter { meal in
            [.planned, .consumed].contains(meal.value.state) && meal.value.components.contains { $0.link?.batchID == batch.id }
        }
        let left = BatchLedger(batch: batch.value, meals: context.meals.map(\.value)).available
        return SharedDish(batch: batch, left: left, portions: portions.reversed())
    }

    /// The plan that holds the rest of a dish, eaten now or moved to another time.
    private func rest(
        of batch: Batch, _ share: Rational, in plan: Versioned<MealEntry>, _ reading: MomentReading?, _ when: Moment
    ) -> ConversationReply {
        let isNamed = reading.map { $0.slot != nil || $0.dayPart != nil || $0.time != nil } ?? false
        var edited = plan.value
        for index in edited.components.indices where edited.components[index].link?.batchID == batch.id {
            edited.components[index].setPortion(EnteredQuantity(1, .batch, fraction: share), evidence: edited.components[index].portion.evidence)
        }
        guard when.isPlan else {
            return .change(ChangeProposal(command: confirming(plan, edited.components, isNamed || reading?.day != nil ? when : nil)))
        }
        return moved(plan, reading, when, components: edited.components)
    }

    /// The plan at another time, with a part of its food when only that was meant.
    func moved(
        _ plan: Versioned<MealEntry>, _ reading: MomentReading?, _ when: Moment, components: [MealComponent]? = nil
    ) -> ConversationReply {
        var edited = plan.value
        if let components { edited.components = components }
        if let reading, reading.slot != nil || reading.dayPart != nil || reading.time != nil { edited.slot = when.slot }
        edited.instant = reading?.time != nil
            ? when.instant : edited.slot.instant(on: context.day(of: when), isPlan: true, now: context.now, in: context.calendar)
        edited.timePrecision = reading?.time != nil ? .exact : .mealSlot
        guard context.day(of: edited) != context.day(of: plan.value) || edited.slot != plan.value.slot || reading?.time != nil
                || edited.components != plan.value.components else { return .nothing(.unchanged(plan.value.displayName)) }
        return .change(ChangeProposal(command: edited.components == plan.value.components
            ? .move(meal: RecordVersion(plan), to: edited.instant, slot: edited.slot, precision: edited.timePrecision)
            : .edit(meal: RecordVersion(plan), edited)))
    }

    // MARK: Powder without a liquid

    /// Asks what a powder was drunk with, or adds what the person answered.
    private func withLiquid(_ entries: [EntryProposal], _ note: ConversationNote) -> ConversationReply {
        guard let index = entries.firstIndex(where: { PowderDrink.powder(in: $0.meal.components, saying: note.words) != nil }),
              note.has(IntentWords.drinkVerbs), let powder = PowderDrink.powder(in: entries[index].meal.components, saying: note.words)
        else { return .entries(entries) }
        var entries = entries
        let id = StableID.make("conversation-item", note.message.id.uuidString, "liquid")
        switch note.message.answers.liquid {
        case .water: break
        case .named(let words):
            guard var named = FoodListReader.read(words).first(where: { !$0.name.isEmpty }) else { break }
            named.name = named.name.split(separator: " ").drop { FoodRelation.isCompanion(String($0)) }.joined(separator: " ")
            let resolved = ItemResolver(context: context).resolve(named, id: id)
            entries[index].meal.components.append(resolved.component)
            entries[index].items.append(resolved.item)
        case .unknown: entries[index].meal.components.append(PowderDrink.unknown(id: id, context.language))
        case nil:
            func option(_ label: ConversationQuestion.Label, _ liquid: ConversationMessage.Liquid) -> ConversationQuestion.Option {
                var answered = note.message
                answered.answers.liquid = liquid
                return .init(label: label, message: answered)
            }
            return .question(ConversationQuestion(
                topic: .liquid(powder.food.name),
                options: [option(.water, .water)] + PowderDrink.milk(in: context).map { option(.liquid($0), .named($0.name)) }
                    + [option(.otherLiquid, .unknown)]
            ))
        }
        return .entries(entries)
    }
}

extension ConversationReply {
    /// "…, випив половину": that part of every food.
    fileprivate func eating(_ share: Rational) -> ConversationReply {
        guard case .entries(var entries) = self else { return self }
        for entry in entries.indices {
            for index in entries[entry].meal.components.indices {
                let portion = entries[entry].meal.components[index].portion
                guard portion.problem != .missing(.amount) else { continue }
                entries[entry].meal.components[index].setPortion(portion.entered.scaled(by: share), evidence: portion.evidence)
            }
        }
        return .entries(entries)
    }
}

extension ConversationContext {
    func day(of moment: ConversationEngine.Moment) -> LocalDate { calendar.localDate(of: moment.instant) }
}
