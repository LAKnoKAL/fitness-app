import SwiftUI
import TrackerDomain

/// Advice for a menu: one order, what to take if it is gone, and how the day would look with it.
struct OrderBlock: View {
    @Environment(AppModel.self) private var app
    @Bindable var review: OrderReview
    let onSaved: () -> Void
    @State private var opened: RankedDish?
    @State private var isAdding = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            if let problem = review.problem { Notice(.problem, problem) }
            if !review.notCounted.isEmpty { Notice(.caution, tr("order.notInMenu", review.notCounted.joined(separator: ", "))) }
            if !review.notApplied.isEmpty { Notice(.caution, tr("order.notApplied", review.notApplied.joined(separator: ", "))) }
            if !review.unclear.isEmpty { whichOne }
            ForEach(review.entries) { ChosenDish(review: $0, onSaved: onSaved) }
            if review.entries.isEmpty || isAdding {
                offer
            } else {
                FlowLayout(spacing: Space.s) {
                    Button(tr("order.back")) { review.reconsider() }.accessibilityIdentifier("order.back")
                    Button(tr("order.addDish")) { isAdding = true }.accessibilityIdentifier("order.addDish")
                }
                .compactActionStyle()
            }
        }
        .task(id: review.question(in: app)) { await review.refresh(in: app) }
        #if DEBUG
        .onChange(of: review.advice?.recommendation?.id, initial: true) {
            if DebugScreens.opensDish { opened = review.advice?.recommendation }
        }
        #endif
        .sheet(item: $opened) { dish in
            NavigationStack {
                LabelPage { DishOffer(dish: dish, decline: { decline(dish) }) }
                    .bottomAction { Button(tr("order.take")) { take(dish) }.accessibilityIdentifier("order.take") }
                    .navigationTitle(tr("order.dish"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("common.close")) { opened = nil } } }
            }
            .labelStyles()
        }
    }

    private var whichOne: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(tr("order.which")).fontWeight(.semibold)
            ForEach(review.unclear, id: \.self) { name in
                Button(name) { _ = review.hear(name, in: app) }.buttonStyle(ChoiceButtonStyle(isChosen: false))
            }
        }
    }

    /// What was ruled out for this order only. A tap takes it back.
    @ViewBuilder private var conditions: some View {
        if !review.without.isEmpty {
            FlowLayout(spacing: Space.s) {
                ForEach(review.without, id: \.self) { food in
                    Button { review.allow(food) } label: { Label(tr("order.without", food), systemImage: "xmark") }
                        .buttonStyle(ChoiceButtonStyle(isChosen: true))
                        .accessibilityLabel(tr("order.withoutRemove", food))
                        .accessibilityIdentifier("order.without." + food)
                }
            }
        }
    }

    @ViewBuilder private var offer: some View {
        conditions
        if let advice = review.advice {
            if let best = advice.recommendation {
                LabelSection(tr("order.best")) {
                    DishOffer(
                        dish: best, isShort: true, reasons: advice.why, rival: advice.fallback, take: { take(best) },
                        decline: { decline(best) }
                    )
                }
                if let fallback = advice.fallback {
                    LabelSection(tr("order.fallback")) { row(fallback) }
                }
                Projection(dish: best)
                appetite
            } else {
                EmptyNote(
                    tr(review.session.dishes.isEmpty ? "order.noDishes" : "order.noAdvice"),
                    hint: tr(review.session.dishes.isEmpty ? "order.noDishesHint" : "order.noAdviceHint")
                )
            }
            VStack(alignment: .leading, spacing: 0) {
                others(advice)
                leftOut(advice)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private func row(_ dish: RankedDish) -> some View {
        Button { opened = dish } label: {
            LabelRow(
                name: dish.dish.name, value: app.display.energy(dish.estimate.usual.totals[.energy].knownValue),
                detail: app.display.sizeAndPrice(dish.dish), opens: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("order.row")
    }

    private var appetite: some View {
        LabelSection(tr("order.refine")) { answers.padding(.top, Space.s) }
    }

    private var answers: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            choices(tr("order.appetite"), OrderSize.allCases, isChosen: { review.size == $0 }) { size in
                tr("order.size.\(size.rawValue)")
            } choose: { review.size = review.size == $0 ? nil : $0 }
            choices(tr("order.nextMeal"), [Rational(2), 4, 6], isChosen: { review.hoursToNextMeal == $0 }) { hours in
                tr("order.hours", app.display.number(hours, places: 0)) + (hours == 6 ? "+" : "")
            } choose: { review.hoursToNextMeal = review.hoursToNextMeal == $0 ? nil : $0 }
            choices(tr("order.protein"), [Rational(30), 40, 50], isChosen: { review.proteinGoal == $0 }) { grams in
                app.display.nutrient(.protein, grams)
            } choose: { review.proteinGoal = review.proteinGoal == $0 ? nil : $0 }
            if review.proteinGoal == nil, let goal = review.advice?.proteinGoal {
                FootNote(tr("order.proteinFromDay", app.display.nutrient(.protein, goal.rounded(places: 0))))
            }
        }
    }

    private func choices<Value: Hashable>(
        _ title: String, _ values: [Value], isChosen: @escaping (Value) -> Bool, name: @escaping (Value) -> String,
        choose: @escaping (Value) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(title)
            FlowLayout(spacing: Space.s) {
                ForEach(values, id: \.self) { value in
                    Button(name(value)) { choose(value) }
                        .buttonStyle(ChoiceButtonStyle(isChosen: isChosen(value)))
                        .accessibilityAddTraits(isChosen(value) ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder private func others(_ advice: OrderAdvice) -> some View {
        let rest = advice.alternatives + advice.outranked.map(\.dish).filter { $0.id != advice.fallback?.id }
        if !rest.isEmpty {
            Rule()
            DisclosureGroup {
                VStack(spacing: 0) {
                    ForEach(rest) { dish in
                        Rule()
                        row(dish)
                    }
                }
            } label: {
                Text(tr("order.others", rest.count)).padding(.vertical, Space.s).accessibilityIdentifier("order.others")
            }
            .labelDisclosure()
        }
    }

    /// Sold out, unsuitable or unknown. A menu is never shortened without saying so.
    @ViewBuilder private func leftOut(_ advice: OrderAdvice) -> some View {
        let count = advice.setAside.count + advice.unscored.count + review.session.declined.count
        if count > 0 || !review.session.cutOff.isEmpty {
            Rule()
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(review.session.declined, id: \.self) { option in
                        Rule()
                        SplitRow(alignment: .center) {
                            LabelRow(name: option.name, value: "", detail: tr("order.declined"))
                        } trailing: {
                            Button(tr("order.restore")) { review.restore(option) }.compactActionStyle()
                        }
                    }
                    ForEach(advice.setAside, id: \.self) { item in
                        Rule()
                        LabelRow(name: item.dish.name, value: "", detail: OrderText.reason(item.reason))
                            .accessibilityIdentifier("order.why." + item.dish.name)
                    }
                    ForEach(advice.unscored, id: \.self) { item in
                        Rule()
                        LabelRow(name: item.dish.name, value: app.display.sizeAndPrice(item.dish), detail: OrderText.reason(item.reason))
                    }
                    if !review.session.cutOff.isEmpty {
                        Rule()
                        FootNote(tr("order.cutOff", review.session.cutOff.count)).padding(.vertical, Space.m)
                    }
                }
            } label: {
                Text(tr("order.leftOut", count)).padding(.vertical, Space.s).accessibilityIdentifier("order.leftOut")
            }
            .labelDisclosure()
        }
    }

    private func take(_ dish: RankedDish) {
        opened = nil
        review.take(dish.dish, keepingOthers: isAdding, in: app)
        isAdding = false
    }

    private func decline(_ dish: RankedDish) {
        opened = nil
        review.decline(dish.dish.name)
    }
}

/// One dish with what is known, what is assumed, and what to ask about.
private struct DishOffer: View {
    @Environment(AppModel.self) private var app
    let dish: RankedDish
    /// In the thread the button has to be in sight, so the nutrients take one line.
    var isShort = false
    var reasons: [OrderTradeOff] = []
    var rival: RankedDish?
    /// The page of a dish has this button at the bottom.
    var take: (() -> Void)?
    let decline: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(dish.dish.name).font(.title2.weight(.bold)).accessibilityIdentifier("order.name")
                Text(app.display.sizeAndPrice(dish.dish)).foregroundStyle(.inkSoft).accessibilityIdentifier("order.price")
            }
            VStack(alignment: .leading, spacing: 0) {
                if let energy = dish.estimate.range(of: .energy) {
                    HeroNumber(text: app.display.energy(energy.usual, unit: false), unit: app.display.energyUnit)
                        .accessibilityIdentifier("order.energy")
                    Text(basis(energy)).font(.footnote).foregroundStyle(.inkSoft)
                    if let share = dish.shareOfRemaining {
                        Text(tr("order.shareOfRemaining", app.display.percent(share))).font(.footnote).foregroundStyle(.inkSoft)
                            .accessibilityIdentifier("order.share")
                    }
                }
                Rule(weight: .light).padding(.top, Space.s)
                if isShort {
                    Text(NutrientID.macros.map { app.display.name($0).lowercased() + "\u{00A0}" + usual($0) }
                        .joined(separator: ", ").capitalizedFirst)
                        .padding(.top, Space.m)
                } else {
                    ForEach(NutrientID.macros, id: \.self) { nutrient in
                        if nutrient != NutrientID.macros.first { Rule() }
                        LabelRow(
                            name: app.display.name(nutrient), value: usual(nutrient),
                            valueDetail: dish.estimate.range(of: nutrient).flatMap { spread($0, nutrient) }
                        )
                    }
                }
            }
            if !reasons.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(rival.map { tr("order.why", $0.dish.name) } ?? "").fontWeight(.semibold)
                    ForEach(Array(reasons.prefix(3)), id: \.self) { reason in
                        Text(OrderText.tradeOff(reason, currency: dish.dish.price?.currency, display: app.display))
                    }
                }
            }
            ForEach(dish.notices, id: \.self) { notice in
                Notice(OrderText.isCaution(notice) ? .caution : .info, OrderText.notice(notice))
            }
            if !assumptions.isEmpty { FootNote(tr("order.assumed", assumptions)) }
            if !isShort {
                if !dish.dish.addOns.isEmpty { extras }
                if let evidence = dish.dish.evidence.first?.text { FootNote(tr("order.evidence", evidence)) }
            }
            VStack(spacing: Space.s) {
                if let take { Button(tr("order.take"), action: take).primaryActionStyle().accessibilityIdentifier("order.take") }
                Button(tr("order.gone"), action: decline).secondaryActionStyle().accessibilityIdentifier("order.gone")
            }
        }
    }

    /// What the menu sells with the dish. Nobody has asked for it yet.
    private var extras: some View {
        LabelSection(tr("order.extras")) {
            ForEach(dish.dish.addOns, id: \.self) { extra in
                if extra != dish.dish.addOns.first { Rule() }
                LabelRow(name: extra.name, value: extra.price.map(app.display.price) ?? "")
            }
            FootNote(tr("order.extrasNote"))
        }
        .padding(.top, Space.m)
    }

    private func basis(_ energy: DishRange) -> String {
        let source = tr("order.basis.\(dish.estimate.basis.rawValue)")
        guard energy.high > energy.low else { return source }
        return source + ", " + tr("order.range", app.display.energy(energy.low, unit: false), app.display.energy(energy.high))
    }

    /// Tenths of a gram would promise more than an estimate knows.
    private func usual(_ nutrient: NutrientID) -> String {
        guard let range = dish.estimate.range(of: nutrient) else { return app.display.nutrient(nutrient, nil) }
        return app.display.nutrient(nutrient, range.high > range.low ? range.usual.rounded(places: 0) : range.usual)
    }

    private func spread(_ range: DishRange, _ nutrient: NutrientID) -> String? {
        guard range.high > range.low else { return nil }
        return tr("order.range", app.display.number(range.low, places: 0), app.display.nutrient(nutrient, range.high.rounded(places: 0)))
    }

    private var assumptions: String {
        let known = dish.estimate.assumptions.sorted { $0.rawValue < $1.rawValue }.prefix(4).map { app.display.assumption($0.rawValue) }
        let missing = dish.estimate.notCounted.isEmpty ? [] : [tr("order.notCounted", dish.estimate.notCounted.joined(separator: ", "))]
        return (known + missing).joined(separator: ", ")
    }
}

/// How the day would look. It is set apart from the diary's own numbers, because nothing of it has happened.
private struct Projection: View {
    @Environment(AppModel.self) private var app
    let dish: RankedDish
    @State private var goals: GoalBook?

    var body: some View {
        LabelSection(tr("order.projection")) {
            ForEach([NutrientID.energy] + NutrientID.macros, id: \.self) { nutrient in
                let target = goals?.dailyTarget(.nutrient(nutrient), on: app.selectedDay)
                if nutrient != .energy { Rule() }
                LabelRow(
                    name: app.display.name(nutrient),
                    value: app.display.total(nutrient, dish.projection.withDish[nutrient], unit: target == nil),
                    detail: tr("order.eaten", app.display.total(nutrient, dish.projection.eaten[nutrient])),
                    target: target.map { "/ " + app.display.goal(nutrient, $0) }
                )
                .accessibilityIdentifier("order.projection.\(nutrient.rawValue)")
            }
            FootNote(tr("order.projectionNote"))
        }
        .task(id: app.changeCount) { goals = try? await app.load { try GoalBook.load(from: $0) } }
    }
}

/// A dish the person decided on: a plan first, or eaten already.
private struct ChosenDish: View {
    @Environment(AppModel.self) private var app
    let review: MealReview
    let onSaved: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(review.composer.meal.displayName).font(.title2.weight(.bold))
            if !review.isSaved {
                FlowLayout(spacing: Space.s) {
                    Button(tr("order.later")) { review.setEaten(false, in: app) }
                        .buttonStyle(ChoiceButtonStyle(isChosen: review.composer.savesAsPlan))
                        .accessibilityAddTraits(review.composer.savesAsPlan ? .isSelected : [])
                        .accessibilityIdentifier("order.later")
                    Button(tr("order.eatenAlready")) { review.setEaten(true, in: app) }
                        .buttonStyle(ChoiceButtonStyle(isChosen: !review.composer.savesAsPlan))
                        .accessibilityAddTraits(review.composer.savesAsPlan ? [] : .isSelected)
                        .accessibilityIdentifier("order.eatenAlready")
                }
            }
            MealReviewBlock(review: review, onSaved: onSaved)
        }
    }
}

/// Words for what the ranking found.
enum OrderText {
    static func reason(_ reason: SetAsideReason) -> String {
        switch reason {
        case .soldOut: tr("order.soldOut")
        case .containsDairy(let words): words.isEmpty ? tr("order.dairy") : tr("order.dairyIn", list(words))
        case .excluded(let word): tr("order.excluded", word)
        case .drink: tr("order.drink")
        }
    }

    static func reason(_ reason: DishUnscored) -> String {
        switch reason {
        case .noKnownIngredients: tr("order.unscored.ingredients")
        case .unknownIngredients(let words): tr("order.unscored.unknown", list(words))
        case .severalDishes: tr("order.unscored.set")
        case .drink: tr("order.drink")
        case .weightNotStated: tr("order.unscored.weight")
        case .missingFoods: tr("order.unscored.ingredients")
        }
    }

    static func notice(_ notice: OrderNotice) -> String {
        switch notice {
        case .mayContainDairy(let words): words.isEmpty ? tr("order.notice.dairyUnknown") : tr("order.notice.dairy", list(words))
        case .dairyNotListed: tr("order.notice.dairyNotListed")
        case .dairyUnknown: tr("order.notice.dairyUnknown")
        case .statedLactoseFree: tr("order.notice.lactoseFree")
        case .statedDairyFree: tr("order.notice.dairyFree")
        case .mayContain(let word): tr("order.notice.contains", word)
        case .unrecognized(let words): tr("order.notice.unrecognized", list(words))
        }
    }

    static func isCaution(_ notice: OrderNotice) -> Bool {
        switch notice {
        case .mayContainDairy, .dairyUnknown, .mayContain, .unrecognized: true
        case .dairyNotListed, .statedLactoseFree, .statedDairyFree: false
        }
    }

    static func tradeOff(_ item: OrderTradeOff, currency: MenuCurrency?, display: Display) -> String {
        let side = item.isAdvantage ? "for" : "against"
        func numbers(_ text: (Rational) -> String) -> String { tr("order.tradeOff", text(item.value), text(item.other)) }
        let name = tr("order.\(side).\(item.dimension.rawValue)")
        // Which part of the dish it comes from. A dish known only as a whole is its own source.
        let source = item.source.flatMap { $0.portion.entered.unit == .gram ? tr("order.source", $0.food.name.lowercasedFirst) : nil }
            .map { ", " + $0 } ?? ""
        return switch item.dimension {
        case .suitability, .certainty: name
        case .energy: name + ": " + numbers { display.energy($0) } + source
        case .protein: name + ": " + numbers { display.nutrient(.protein, $0) } + source
        case .fat: name + ": " + numbers { display.nutrient(.fat, $0) }
        case .carbohydrate: name + ": " + numbers { display.nutrient(.carbohydrate, $0) }
        case .price: name + ": " + numbers { value in currency.map { display.price(MenuPrice(value, $0)) } ?? display.number(value, places: 0) }
        }
    }

    private static func list(_ words: [String]) -> String { words.prefix(3).joined(separator: ", ") }
}

extension Display {
    func price(_ price: MenuPrice) -> String {
        let symbols: [MenuCurrency: String] = [.uah: "₴", .pln: "zł", .eur: "€", .usd: "$", .gbp: "£"]
        let amount = number(price.amount, places: 2, trimmingZeros: true) + "\u{00A0}" + (symbols[price.currency] ?? price.currency.rawValue)
        let text = price.isMinimum ? tr("order.from", amount) : amount
        return price.per.map { text + " / " + measure($0.amount, $0.unit) } ?? text
    }

    /// "350 г, 239 ₴". A number without a unit could be either, so it is shown as unclear.
    func sizeAndPrice(_ dish: MenuDish) -> String {
        let size = dish.portion.map { portion in
            portion.parts.count > 1
                ? portion.parts.map { number($0, places: 0) }.joined(separator: " / ") + "\u{00A0}" + tr(portion.unit == .gram ? "measure.short.g" : "measure.short.ml")
                : measure(portion.total, portion.unit)
        }
        let unclear = dish.unclearNumbers.isEmpty ? nil
            : tr("order.unclearNumbers", dish.unclearNumbers.map { number($0, places: 0) }.joined(separator: ", "))
        return [size, dish.price.map(price), unclear].compactMap(\.self).joined(separator: ", ")
    }
}
