import Foundation
import Testing
@testable import TrackerDomain

/// What a sentence says was eaten: foods, amounts and energy, from the words to the numbers.
///
/// Each food is one line: the person's words, the amount in the unit of the nutrition facts, the energy. "?" is an
/// open question and never a guess, "~" an estimate from ingredients, whose numbers `DishFoodTests` check. A name in «» is the food
/// that was chosen, given where the choice matters.
@Suite struct SentenceTests {
    typealias Sentence = (text: String, foods: [String])

    private static let library = [
        Sample.milk, Sample.powder, Sample.food("Млинці з маком", [394, "6.3", "25.3", "35.3"]),
        Sample.food("Млинці з сиром", [257, "11.7", "13.4", "22.4"]), Sample.food("Рибний суп", [55, 4, 2, 5]),
        Sample.food("Хліб житній", [250, 8, 3, 48], packaging: Packaging(pieceWeight: 30)),
    ]

    private func context(_ foods: [FoodSnapshot] = [], habits: [FoodHabit] = []) -> ConversationContext {
        ConversationContext(
            now: at("2026-12-21", "14:00"), calendar: kyiv, language: .ukrainian, selectedDay: day("2026-12-21"),
            foods: foods.map { FoodItem(snapshot: $0) }, habits: habits
        )
    }

    private func resolve(_ text: String, in context: ConversationContext) -> [(food: NamedFood, component: MealComponent, item: ProposedItem)] {
        FoodListReader.read(text).filter { !$0.name.isEmpty }.map { food in
            let resolved = ItemResolver(context: context).resolve(food, id: UUID())
            return (food, resolved.component, resolved.item)
        }
    }

    private func read(_ text: String, library: [FoodSnapshot] = []) -> [String] {
        resolve(text, in: context(library)).map { food, component, _ in
            let amount = switch component.portion.problem {
            case nil: component.portion.resolved!.amount.text(places: 2, trimmingZeros: true) + " " + component.food.basis.unit.rawValue
            case .missing(.amount): "?"
            case .some(let problem): "? \(problem)".replacingOccurrences(of: "TrackerDomain.MissingFact.", with: "")
            }
            let energy = (component.contribution?[.energy]?.value.text(places: 0) ?? "?") + " kcal"
            return "\(food.name): \(amount), \(component.food.source.kind == .estimate ? "~" : energy)"
        }
    }

    private func chosen(_ text: String, library: [FoodSnapshot] = []) -> [String] {
        resolve(text, in: context(library)).map { "\($0.food.name) «\($0.component.food.name)»" }
    }

    // MARK: Stated energy

    /// diary-2, diary-53
    private static let energies: [Sentence] = [
        ("pizza 1,250 kcal", ["pizza: 1 serving, 1250 kcal"]), ("burger 1,100 calories", ["burger: 1 serving, 1100 kcal"]),
        ("dinner 1,000 kcal", ["dinner: 1 serving, 1000 kcal"]), ("піца 1.250 ккал", ["піца: 1 serving, 1250 kcal"]),
        ("обід 1.100 ккал", ["обід: 1 serving, 1100 kcal"]), ("піца 1 250 ккал", ["піца: 1 serving, 1250 kcal"]),
        ("піца 1250 ккал", ["піца: 1 serving, 1250 kcal"]), ("kebab 1.250 kcal", ["kebab: 1 serving, 1250 kcal"]),
        ("печиво 52,5 ккал", ["печиво: 1 serving, 53 kcal"]), ("цукерка 0,125 ккал", ["цукерка: 1 serving, 0 kcal"]),
        ("піца тисяча двісті ккал", ["піца: 1 serving, 1200 kcal"]), ("сендвіч 350 ккал", ["сендвіч: 1 serving, 350 kcal"]),
        ("сендвіч 350 кілокалорій", ["сендвіч: 1 serving, 350 kcal"]),
        ("pizza 900 kJ", ["pizza: 1 serving, 215 kcal"]), ("шоколад 100 г 2200 кДж", ["шоколад: 100 g, 526 kcal"]),
        ("шоколад 900 кДж", ["шоколад: 1 serving, 215 kcal"]), ("baton 1,046 kJ", ["baton: 1 serving, 250 kcal"]),
        ("шоколад 100 г 2240 кДж / 535 ккал", ["шоколад: 100 g, 535 kcal"]),
        ("йогурт 200 г 250 кДж на 100 г", ["йогурт: 200 g, 120 kcal"]),
        ("йогурт 200 г, 85 ккал на 100 г", ["йогурт: 200 g, 170 kcal"]),
        ("йогурт 200 г, на 100 г 85 ккал", ["йогурт: 200 g, 170 kcal"]),
        ("yogurt 200 g, 85 kcal per 100 g", ["yogurt: 200 g, 170 kcal"]),
        ("jogurt 200 g, 85 kcal w 100 g", ["jogurt: 200 g, 170 kcal"]),
    ]

    @Test(arguments: energies)
    func statedEnergy(_ text: String, _ foods: [String]) { #expect(read(text) == foods, "\(text)") }

    /// diary-17: the number belongs to what it was said for.
    private static let energyOfAPart: [Sentence] = [
        ("2 батончики по 220 ккал", ["батончики: 2 piece, 440 kcal"]), ("2 bars, 220 kcal each", ["bars: 2 piece, 440 kcal"]),
        ("2 bars 220 kcal each", ["bars: 2 piece, 440 kcal"]), ("2 батончики, по 220 ккал", ["батончики: 2 piece, 440 kcal"]),
        ("2 batony po 220 kcal", ["batony: 2 piece, 440 kcal"]), ("2 батончики, кожен 220 ккал", ["батончики: 2 piece, 440 kcal"]),
        ("2 батончики по 60 г, по 220 ккал", ["батончики: 120 g, 440 kcal"]),
        ("батончик 220 ккал х2", ["батончик: 2 piece, 440 kcal"]), ("2 x 220 kcal bar", ["bar: 2 piece, 440 kcal"]),
        ("2 батончики, 440 ккал", ["батончики: 2 piece, 440 kcal"]), ("батончики по 220 ккал", ["батончики: ?, ? kcal"]),
        ("печиво 3 шт, одне 45 ккал", ["печиво: 3 piece, 135 kcal"]), ("3 cookies, one 45 kcal", ["cookies: 3 piece, 135 kcal"]),
        ("2 порції супу по 350 ккал", ["супу: 2 serving, 700 kcal"]), ("350 ккал на порцію, борщ 2 порції", ["борщ: 2 serving, 700 kcal"]),
        ("борщ 2 порції, 350 ккал на порцію", ["борщ: 2 serving, 700 kcal"]),
        ("піца 800 ккал, з'їв половину", ["піца: 0.5 serving, 400 kcal"]), ("pizza 800 kcal, ate half", ["pizza: 0.5 serving, 400 kcal"]),
        ("pizza 800 kcal, zjadłem połowę", ["pizza: 0.5 serving, 400 kcal"]), ("піца 800 ккал з'їв половину", ["піца: 0.5 serving, 400 kcal"]),
        ("половина піци 400 ккал", ["піци: 0.5 serving, 400 kcal"]),
        ("шоколад 100 г 535 ккал, з'їв третину", ["шоколад: 33.33 g, 178 kcal"]),
        ("шоколад 535 ккал 100 г, з'їв третину", ["шоколад: 33.33 g, 178 kcal"]),
        ("шоколад 100 г, 535 ккал, з'їв 20 г", ["шоколад: 20 g, 107 kcal"]),
        ("піца 800 ккал, з'їв 2 шматки з 8", ["піца: 0.25 serving, 200 kcal"]),
        ("піца 800 ккал, 400 г", ["піца: 400 g, 800 kcal"]),
        // Nobody said what the whole pizza weighs, so 200 g of it is a question and not 800 kcal.
        ("піца 800 ккал, з'їв 200 г", ["піца: ? missing(servingSize), ? kcal"]),
        ("рис 150 г, 195 ккал", ["рис: 150 g, 195 kcal"]), ("вечеря 800 ккал, з'їв половину", ["вечеря: 0.5 serving, 400 kcal"]),
    ]

    @Test(arguments: energyOfAPart)
    func energyBelongsToWhatItWasSaidFor(_ text: String, _ foods: [String]) { #expect(read(text) == foods, "\(text)") }

    // MARK: Counts

    /// diary-17
    private static let counts: [Sentence] = [
        ("йогурт 150 г х2", ["йогурт: 300 g, 183 kcal"]), ("банан 120 г х 2", ["банан: 240 g, 214 kcal"]),
        ("яблуко 180 г * 2", ["яблуко: 360 g, 187 kcal"]), ("банан 120 г 2 шт", ["банан: 240 g, 214 kcal"]),
        ("банан 120 г, 2 шт", ["банан: 240 g, 214 kcal"]), ("banana 120 g x2", ["banana: 240 g, 214 kcal"]),
        ("banana 120 g, 2 pcs", ["banana: 240 g, 214 kcal"]), ("banan 120 g 2 szt.", ["banan: 240 g, 214 kcal"]),
        ("2 банани по 120 г", ["банани: 240 g, 214 kcal"]), ("2 котлети, одна 80 г", ["котлети: 160 g, 432 kcal"]),
        ("2 пива по 0,5", ["пива: 1004.28 g, 432 kcal"]), ("пиво 2 банки по 0,5", ["пиво: 1004.28 g, 432 kcal"]),
        ("beer 2x0.5", ["beer: 1004.28 g, 432 kcal"]),
        ("хліб 30 г 1 шт", ["хліб: 30 g, 80 kcal"]), ("скибка хліба 30 г", ["хліба: 30 g, 80 kcal"]),
        ("кава, 1 ложка цукру, 200 г", ["кава: 200 g, 2 kcal", "цукру: ? missing(spoonCalibration(TrackerDomain.MeasureUnit.tablespoon, TrackerDomain.SpoonCalibration.Fill.level)), ? kcal"]),
        ("кава, 2 ложки цукру 10 г, 200 г", ["кава: 200 g, 2 kcal", "цукру: 10 g, 39 kcal"]),
        ("курка 150 рис 200", ["курка: 150 g, 248 kcal", "рис: 200 g, 260 kcal"]),
        ("курка 150 г рис 200 г огірок 100 г", ["курка: 150 g, 248 kcal", "рис: 200 g, 260 kcal", "огірок: 100 g, 15 kcal"]),
        ("банан 120 г 2 шт яблуко 100 г", ["банан: 240 g, 214 kcal", "яблуко: 100 g, 52 kcal"]),
        ("150 г курки 200 г рису", ["курки: 150 g, 248 kcal", "рису: 200 g, 260 kcal"]),
    ]

    @Test(arguments: counts)
    func countsMultiply(_ text: String, _ foods: [String]) { #expect(read(text) == foods, "\(text)") }

    /// "Котлети 160 г, 2 шт" may weigh both or each. The total is taken, and the review says so.
    @Test(arguments: ["2 котлети, 160 г", "котлети 160 г, 2 шт", "котлети 160 г 2 шт", "cutlets 160 g, 2 pcs"])
    func aWeightOfSeveralPiecesIsMarkedAsTheTotal(_ text: String) throws {
        let food = try #require(FoodListReader.read(text).first)
        #expect(food.quantity?.value == 160 && food.isTotalAssumed, "\(text)")
    }

    @Test func aCoffeeKeepsItsMillilitres() {
        func amounts(_ text: String) -> [String] {
            FoodListReader.read(text).map { food in food.name + " " + (food.quantity.map { "\($0.value) \($0.unit)" } ?? "?") }
        }
        #expect(amounts("кава, 1 ложка цукру, 200 мл") == ["кава 200 milliliter", "цукру 1 tablespoon"])
        #expect(amounts("coffee, 2 cookies, 200 ml") == ["coffee 200 milliliter", "cookies 2 piece"])
    }

    /// "З" joins a dish, or starts a food with an amount of its own.
    private static let additions: [Sentence] = [
        ("2 скибки хліба з маслом 10 г", ["хліба: ? missing(pieceWeight), ? kcal", "маслом: 10 g, 72 kcal"]),
        ("2 slices of bread with butter 10 g", ["bread: ? missing(pieceWeight), ? kcal", "butter: 10 g, 72 kcal"]),
        ("2 kromki chleba z masłem 10 g", ["chleba: ? missing(pieceWeight), ? kcal", "masłem: 10 g, 72 kcal"]),
        ("сібас 200 г зі сметаною 20 г", ["сібас: 200 g, 248 kcal", "сметаною: 20 g, 40 kcal"]),
        ("курка 150 г з 100 г рису", ["курка: 150 g, 248 kcal", "рису: 100 g, 130 kcal"]),
        ("кава 200 г з молоком і цукром 5 г", ["кава з молоком: 200 g, ? kcal", "цукром: 5 g, 19 kcal"]),
        ("кава з молоком і печиво 20 г", ["кава з молоком: ?, ? kcal", "печиво: 20 g, ? kcal"]),
        // The amount is of the whole dish.
        ("вареники з картоплею 250 г", ["вареники з картоплею: 250 g, ~"]), ("200 г курки з рисом", ["курки з рисом: 200 g, ~"]),
        ("картопля з м'ясом та грибами 300 г", ["картопля з м'ясом та грибами: 300 g, ? kcal"]),
        ("салат з огірків і помідорів 250 г", ["салат з огірків і помідорів: 250 g, ~"]),
        ("sałatka z ogórków i pomidorów 250 g", ["sałatka z ogórków i pomidorów: 250 g, ~"]),
        ("sandwich with ham and cheese 150 g", ["sandwich with ham and cheese: 150 g, ~"]),
        ("млинці 150 г з маком", ["млинці з маком: 150 g, ? kcal"]), ("сібас 200 г з лимоном", ["сібас з лимоном: 200 g, 248 kcal"]),
        // What it was made of counts, unless the whole was weighed.
        ("яєчня з двох яєць", ["яєчня: ? missing(pieceWeight), ? kcal"]), ("яєчня з 3 яєць 150 г", ["яєчня: 150 g, 294 kcal"]),
        ("салат з 2 огірків і 1 помідора", ["огірків: ? missing(pieceWeight), ? kcal", "помідора: ? missing(pieceWeight), ? kcal"]),
        ("запіканка 150 г з 3 яєць", ["запіканка: 150 g, ? kcal"]),
    ]

    @Test(arguments: additions)
    func anAmountBelongsToTheDishOrToWhatWasAdded(_ text: String, _ foods: [String]) { #expect(read(text) == foods, "\(text)") }

    @Test func aSpoonOfSugarIsNotASpoonOfTea() {
        for text in ["чай з 2 ложками цукру", "чай з цукром 2 ложки", "tea with 2 spoons of sugar", "herbata z 2 łyżkami cukru"] {
            #expect(resolve(text, in: context()).map(\.component.food.name) == ["Чай чорний без цукру", "Цукор білий"], "\(chosen(text))")
            #expect(FoodListReader.read(text).map { $0.quantity?.unit } == [nil, .tablespoon], "\(text)")
        }
    }

    // MARK: Packs

    /// diary-4: two of three pieces in a pack of 300 g are 200 g, however it is said.
    @Test(arguments: [
        "2 млинці з маком, по 3 в упаковці по 300 г", "2 млинці з маком з упаковки 300 г, де 3 штуки",
        "2 млинці з маком, по 3 в упаковці, упаковка 300 г", "2 млинці з маком, упаковка 300 г, в упаковці 3 штуки",
        "2 млинці з маком, в упаковці 3 штуки, вага упаковки 300 г", "2 млинці з маком, упаковка 300 г, 3 штуки",
        "2 млинці з маком, по 3 в упаковці 300 г", "2 млинці з маком, упаковка важить 300 г, в ній 3 штуки",
        "2 млинці з маком з упаковки 300 г, в якій 3 шт", "2 млинці з маком, 3 шт в упаковці, упаковка 300 г",
        "2 млинці з маком, упаковка 300 г містить 3 штуки", "2 з 3 млинців з маком з упаковки 300 г",
    ])
    func twoOfAPackOfThree(_ text: String) {
        let foods = resolve(text, in: context(Self.library))
        #expect(foods.count == 1 && foods.first?.component.portion.resolved?.amount == 200, "\(text): \(read(text, library: Self.library))")
        #expect(foods.first?.component.contribution?[.energy]?.value == 788, "\(text)")
    }

    @Test(arguments: [
        "2 pancakes from a pack of 3, pack weighs 300 g", "2 pancakes, 3 in a pack, the pack is 300 g", "2 pancakes, 3 per pack of 300 g",
        "2 pancakes from a 300 g pack of 3", "2 naleśniki, po 3 w opakowaniu po 300 g", "2 naleśniki z opakowania 300 g, w którym są 3 sztuki",
    ])
    func twoOfAPackInEnglishAndPolish(_ text: String) {
        let pancakes = ["Pancakes", "Naleśniki"].map { Sample.food($0, [394, "6.3", "25.3", "35.3"]) }
        #expect(resolve(text, in: context(pancakes)).map { $0.component.portion.resolved?.amount } == [200], "\(text): \(read(text, library: pancakes))")
    }

    @Test func aPackHoldsForEveryFoodBeforeIt() {
        let foods = resolve("2 млинці з маком, 2 з сиром, по 3 в упаковці, упаковка 300 г", in: context(Self.library))
        #expect(foods.map { $0.component.portion.resolved?.amount } == [200, 200])
        #expect(foods.map(\.component.food.name) == ["Млинці з маком", "Млинці з сиром"])
    }

    // MARK: Not eaten

    /// diary-11
    private static let leftovers: [Sentence] = [
        ("курка 300 г, залишив 100 г", ["курка: 200 g, 330 kcal"]), ("курка 300 г, не доїв 50 г", ["курка: 250 g, 413 kcal"]),
        ("курка 300 г, половину залишив", ["курка: 150 g, 248 kcal"]), ("курка 300 г, залишила половину", ["курка: 150 g, 248 kcal"]),
        ("rice 300 g, 100 g left", ["rice: 200 g, 260 kcal"]), ("rice 300 g, left 100 g", ["rice: 200 g, 260 kcal"]),
        ("пообідав рисом 300 г, залишив 100 г", ["рисом: 200 g, 260 kcal"]),
        ("на вечерю рис 200 г, решту залишив", ["рис: 200 g, 260 kcal"]),
        ("for dinner sea bass 200 g, left 50 g", ["sea bass: 150 g, 186 kcal"]),
        ("курка 200 г, з них 50 г кістки", ["курка: 150 g, 248 kcal"]), ("курка 200 г, кістки 50 г", ["курка: 150 g, 248 kcal"]),
        ("chicken 200 g, of which 50 g bones", ["chicken: 150 g, 248 kcal"]), ("kurczak 200 g, z czego 50 g kości", ["kurczak: 150 g, 248 kcal"]),
        ("rice 300 g, threw away 100 g", ["rice: 200 g, 260 kcal"]), ("рис 300 г, 100 г викинув", ["рис: 200 g, 260 kcal"]),
        ("ryż 300 g, wyrzuciłem 100 g", ["ryż: 200 g, 260 kcal"]), ("ryż 300 g, zostawiłem 100 g", ["ryż: 200 g, 260 kcal"]),
        ("курка 300 г, з них 100 г не з'їв", ["курка: 200 g, 330 kcal"]), ("rice 300 g, didn't eat 100 g", ["rice: 200 g, 260 kcal"]),
        ("курка 300 г залишив 100 г", ["курка: 200 g, 330 kcal"]), ("банан 150 г, шкірка 40 г", ["банан: 110 g, 98 kcal"]),
        ("рис 300 г, третину не доїв", ["рис: 200 g, 260 kcal"]), ("рис 300 г, залишилось 50 г", ["рис: 250 g, 325 kcal"]),
        ("3 котлети по 80 г, одну залишив", ["котлети: 160 g, 432 kcal"]), ("цілий сібас 400 г, кістки 150 г", ["сібас: 250 g, 310 kcal"]),
        ("курка 300 г, з'їв 200 г", ["курка: 200 g, 330 kcal"]), ("курка 300 г, з'їв 200", ["курка: 200 g, 330 kcal"]),
        ("залишив 100 г з 300 г курки", ["курки: 200 g, 330 kcal"]),
        ("рис 300 г, курка 200 г, залишив 100 г рису", ["рис: 200 g, 260 kcal", "курка: 200 g, 330 kcal"]),
        ("стейк 250 г, залишив 50 г жиру", ["стейк: 200 g, 424 kcal"]), ("steak 250 g, left 50 g of fat", ["steak: 200 g, 424 kcal"]),
        ("кавун 500 г, кірка 150 г", ["кавун: 350 g, 105 kcal"]), ("курка з кістками 300 г, кістки 80 г", ["курка: 220 g, 363 kcal"]),
        // How much was left nobody said, so how much was eaten is a question.
        ("курка 300 г, не доїв", ["курка: ?, ? kcal"]), ("курка 300 г, трохи залишив", ["курка: ?, ? kcal"]),
        ("рис 200 г, з'їв не все", ["рис: ?, ? kcal"]), ("rice 200 g, didn't eat it all", ["rice: ?, ? kcal"]),
        ("steak 250 g, didn't finish it", ["steak: ?, ? kcal"]), ("ryż 200 g, nie zjadłem wszystkiego", ["ryż: ?, ? kcal"]),
        ("рис 300 г, курка 200 г, рис не доїв", ["рис: ?, ? kcal", "курка: 200 g, 330 kcal"]),
        // Everything is as much as there was.
        ("рис 200 г, з'їв все", ["рис: 200 g, 260 kcal"]), ("rice 200 g, ate everything", ["rice: 200 g, 260 kcal"]),
        // Food that was left over earlier is eaten now.
        ("leftover chicken 200 g", ["chicken: 200 g, 330 kcal"]), ("доїв залишки рису 200 г", ["рису: 200 g, 260 kcal"]),
    ]

    @Test(arguments: leftovers)
    func whatWasNotEatenIsTakenOff(_ text: String, _ foods: [String]) { #expect(read(text) == foods, "\(text)") }

    /// The served amount and the reason stay in the entry, so the detail view can explain the number.
    @Test(arguments: [
        ("курка 300 г, половину залишив", PortionDeduction.Reason.leftover, Rational(150)), ("курка 200 г, з них 50 г кістки", .inedible, 50),
        ("рис 300 г, 100 г викинув", .leftover, 100), ("яблуко 200 г, 50 г гниле", .spoiled, 50),
    ])
    func theReasonIsKept(_ text: String, _ reason: PortionDeduction.Reason, _ amount: Rational) throws {
        let portion = try #require(resolve(text, in: context()).first).component.portion
        #expect(portion.deductions == [PortionDeduction(reason: reason, quantity: EnteredQuantity(amount, .gram))])
        #expect(portion.entered.value == (text.contains("300") ? 300 : 200) && portion.entered.fraction == 1)
    }

    /// Head and bones are part of a whole fish, so its weight does not say how much was eaten.
    @Test(arguments: [
        "цілий сібас 400 г", "сібас цілий 400 г", "ціла скумбрія 300 г", "whole sea bass 400 g", "cały dorsz 500 g", "ціла курка 1,2 кг",
        "курка з кістками 300 г", "курка 300 г з кістками", "chicken on the bone 300 g", "kurczak z kośćmi 300 g", "яйце 60 г зі шкаралупою",
        "кавун з кіркою 500 г",
    ])
    func aWholeFishIsAQuestion(_ text: String) throws {
        let component = try #require(resolve(text, in: context()).first).component
        #expect(component.portion.problem == .missing(.amount) && component.contribution == nil, "\(text)")
        #expect(component.portion.evidence.note?.isEmpty == false, "The stated weight stays visible")
    }

    @Test func wholeThingsWithoutBonesAreWeighedAsTheyAre() {
        #expect(read("цілий банан 120 г") == ["банан: 120 g, 107 kcal"])
        #expect(read("сібас 200 г") == ["сібас: 200 g, 248 kcal"])
        #expect(read("whole milk 200 g") == ["whole milk: 200 g, 122 kcal"])
    }

    // MARK: Nutrients in the words

    /// diary-18
    @Test(arguments: [
        "сендвіч 350 ккал, білки 20 г, жири 12 г, вуглеводи 40 г", "сендвіч 350 ккал, білка 20 г, жирів 12 г, вуглеводів 40 г",
        "сендвіч 350 ккал 20 г білка 12 г жиру 40 г вуглеводів", "сендвіч: 350 ккал, білки: 20 г, жири: 12 г, вуглеводи: 40 г",
        "sandwich 350 kcal, protein 20 g, fat 12 g, carbs 40 g", "sandwich 350 kcal, 20 g protein, 12 g fat, 40 g carbohydrates",
        "sandwich 350 kcal, 20 g of protein, 12 g of fat and 40 g of carbs", "kanapka 350 kcal, białko 20 g, tłuszcz 12 g, węglowodany 40 g",
        "сендвіч 350 ккал, протеїн 20 г, жири 12 г, вуглеводи 40 г", "сендвіч 350 ккал, білки 20, жири 12, вуглеводи 40",
        "сендвіч 350 ккал, Б 20 г, Ж 12 г, В 40 г", "сендвіч 350 ккал Б 20 Ж 12 У 40", "сендвіч 350 ккал Б: 20 г Ж: 12 г В: 40 г",
        "сендвіч 350 ккал (б 20, ж 12, в 40)", "сендвіч, Б - 20 г, Ж - 12 г, В - 40 г, 350 ккал",
    ])
    func nutrientsAreFactsOfTheFood(_ text: String) throws {
        let foods = resolve(text, in: context(Self.library))
        let food = try #require(foods.first).component
        #expect(foods.count == 1, "\(text): \(read(text, library: Self.library))")
        #expect([NutrientID.energy, .protein, .fat, .carbohydrate].map { food.contribution?[$0]?.value } == [350, 20, 12, 40], "\(text)")
        #expect(food.food.energyOrigin == .stated)
    }

    /// photos-28: the short form of Ukrainian diaries. "В 56 г" alone could be anything.
    @Test func lettersForProteinFatAndCarbohydrate() throws {
        let rice = resolve("Рис 200 г, Б 5 г, Ж 1 г, В 56 г", in: context())
        #expect(rice.map(\.food.name) == ["Рис"])
        let eaten = try #require(rice.first?.component.contribution)
        #expect([NutrientID.protein, .fat, .carbohydrate].map { eaten[$0]?.value } == [5, 1, 56])

        func nutrients(_ text: String) -> [NutrientID] { QuantityParser.parse(text).nutrients.map(\.fact.nutrient) }
        #expect(nutrients("плов 900 ккал, Б 30 г Ж 40 г В 100 г") == [.energy, .protein, .fat, .carbohydrate])
        #expect(nutrients("сир 50 г, Б 25 г, Ж 27 г в 100 г") == [.protein, .fat], "The 100 g are what the values are for")
        #expect(nutrients("сир 50 г, 350 ккал в 100 г") == [.energy] && nutrients("вітамін Б 5 г у 100 г").isEmpty)
    }

    @Test func aStatedNutrientReplacesOneValueOfAKnownFood() throws {
        let foods = resolve("курка 200 г 60 г білка", in: context())
        #expect(foods.map(\.component.food.name) == ["Куряча грудка запечена, без шкіри"])
        #expect(foods[0].component.contribution?[.protein]?.value == 60 && foods[0].component.contribution?[.energy]?.value == 330)
        #expect(foods[0].component.food.id != ReferenceFoods["chicken_breast_roasted"]?.snapshot.id, "It is no longer the food from the table")
    }

    @Test func proteinPowderIsStillAFood() {
        #expect(read("сендвіч 350 ккал, протеїну 20 г", library: Self.library) == ["сендвіч: 1 serving, 350 kcal"])
        #expect(read("протеїн 40 г, молоко 500 мл", library: Self.library) == ["протеїн: 40 g, 150 kcal", "молоко: 500 ml, 180 kcal"])
        #expect(read("банан 120 г, протеїн 40 г", library: Self.library) == ["банан: 120 g, 107 kcal", "протеїн: 40 g, 150 kcal"])
        #expect(read("молоко 500 мл 180 ккал, протеїн 40 г 150 ккал", library: Self.library)
            == ["молоко: 500 ml, 180 kcal", "протеїн: 40 g, 150 kcal"])
    }

    /// Egg white and white rice only share their first letters.
    @Test func eggWhitesAreNotRice() {
        #expect(read("2 білки") == ["білки: 2 piece, ? kcal"] || read("2 білки") == ["білки: ? missing(pieceWeight), ? kcal"])
        #expect(chosen("яєчний білок 100 г") == ["яєчний білок «Яєчний білок»"])
    }

    @Test func threeNutrientsGiveTheEnergy() throws {
        let food = try #require(resolve("батончик, білки 20 г, жири 10 г, вуглеводи 30 г", in: context()).first).component
        #expect(food.contribution?[.energy]?.value == 290 && food.food.energyOrigin == .estimatedFromMacros)
    }

    @Test func nutrientsPer100GramsScaleWithTheAmount() throws {
        let food = try #require(resolve("сир 50 г, 350 ккал на 100 г, білки 25 г, жири 27 г", in: context()).first).component
        #expect([NutrientID.energy, .protein, .fat].map { food.contribution?[$0]?.value } == [175, "12.5", "13.5"])
    }

    // MARK: The food must fit the words

    /// diary-19, and `nil` for words that nothing on the phone fits.
    private static let choices: [(text: String, food: String?)] = [
        ("рис з сиром 200 г", nil), ("макарони з сиром 230 г", nil), ("курка з сиром 200 г", nil), ("яйця з сиром 150 г", nil),
        ("лосось з сиром 150 г", nil), ("цибуля з сиром 100 г", nil), ("rice with cheese 200 g", nil), ("ryż z serem 200 g", nil),
        ("сирий рис 60 г", "Рис білий довгозернистий, сухий"), ("сира морква 100 г", "Морква сира"), ("сирі яйця 100 г", "Яйце куряче сире"),
        ("сир 50 г", "Сир гауда"), ("50 г сиру", "Сир гауда"),
        ("тунець в олії 100 г", nil), ("tuna in oil 100 g", nil), ("tuńczyk w oleju 100 g", nil),
        ("тунець у власному соку 100 г", "Тунець у власному соку, без рідини"), ("банан у шоколаді 100 г", nil),
        ("banana in chocolate 100 g", nil), ("курка в клярі 200 г", nil), ("курка в томатному соусі 200 г", nil),
        ("чай з цукром 200 г", nil), ("кава з цукром 200 г", nil), ("tea with sugar 200 g", nil),
        ("чай без цукру 200 г", "Чай чорний без цукру"), ("кава без молока 200 г", "Кава чорна без цукру"),
        ("кола без цукру 330 г", nil), ("cola without sugar 330 g", nil), ("кола 330 г", "Кола з цукром"),
        ("шоколад без цукру 20 г", nil), ("йогурт без жиру 150 г", nil), ("вівсянка без цукру 250 г", "Вівсяна каша на воді"),
        ("куряче стегно зі шкірою 200 г", nil), ("картопля зі шкіркою 200 г", nil),
        ("випив 500 мл води", "Вода"), ("water 500 ml", "Вода"), ("woda 500 ml", "Вода"), ("склянка води 250 мл", "Вода"),
        ("мінеральна вода 500 мл", "Вода"), ("кокосова вода 500 мл", nil), ("вівсянка на воді 250 г", "Вівсяна каша на воді"),
        ("fish 200 g", nil), ("риба 200 г", nil), ("калина 50 г", nil), ("малина 50 г", "Малина"),
        ("мед у чай 10 г", "Мед"), ("молоко в каву 50 г", "Молоко 2% жиру"), ("honey in my tea 10 g", "Мед"),
        ("квасоля червона 200 г", "Квасоля червона варена"), ("молоко 2,5% 200 г", "Молоко 2% жиру"),
        ("молоко 3,2% 200 г", "Молоко незбиране 3,25%"), ("солодка картопля 200 г", nil),
        ("великий банан 150 г", "Банан"), ("філе сібаса 150 г", "Сибас запечений"), ("bananas 200 g", "Банан"), ("fresh salmon 150 g", "Лосось атлантичний запечений"),
        ("стейк 250 г medium", "Стейк яловичий сирлойн, на грилі"), ("чай з лимоном 200 г", "Чай чорний без цукру"),
        ("sałatka 300 g", nil), ("sałata 50 g", "Салат листовий"), ("хлібці 20 г", nil), ("кокосове молоко 200 г", nil),
        ("біле вино 150 г", nil), ("пообідав куркою 200 г", "Куряча грудка запечена, без шкіри"),
        ("поснідав гречкою 200 г", "Гречка варена"), ("з молоком 100 г", "Молоко 2% жиру"),
    ]

    @Test(arguments: choices)
    func aGenericFoodNeverContradictsTheWords(_ text: String, _ food: String?) {
        let found = resolve(text, in: context())
        #expect(found.count == 1 && (found.first?.item.origin == nil ? nil : found.first?.component.food.name) == food,
                "\(text): \(chosen(text))")
    }

    /// Nothing fits "тунець в олії", but the person sees what comes closest and can pick it.
    @Test func aSimilarFoodIsOnlyOffered() throws {
        let item = try #require(resolve("тунець в олії 100 г", in: context()).first).item
        #expect(item.origin == nil && item.alternatives.contains { $0.food.name.hasPrefix("Тунець") })
    }

    @Test func waterHasNoEnergyAndKeepsItsMillilitres() {
        #expect(read("випив 500 мл води") == ["води: 500 ml, 0 kcal"])
        #expect(read("вода 300 г") == ["вода: 300 ml, 0 kcal"])
    }

    /// diary-20
    private static let withouts: [Sentence] = [
        ("кава 200 г, без цукру", ["кава без цукру: 200 g, 2 kcal"]), ("гречка 200 г, але без масла", ["гречка без масла: 200 g, 184 kcal"]),
        ("кава 200 г без молока, без цукру", ["кава без молока без цукру: 200 g, 2 kcal"]),
        ("кава без молока і цукру 200 г", ["кава без молока і цукру: 200 g, 2 kcal"]),
        ("coffee 200 g, no sugar", ["coffee no sugar: 200 g, 2 kcal"]), ("coffee 200 g, without milk or sugar", ["coffee without milk or sugar: 200 g, 2 kcal"]),
        ("kawa 200 g, bez cukru", ["kawa bez cukru: 200 g, 2 kcal"]),
        ("гречка без масла і огірок 100 г", ["гречка без масла: ?, ? kcal", "огірок: 100 g, 15 kcal"]),
        ("рис 150 г без солі, курка 200 г", ["рис без солі: 150 g, 195 kcal", "курка: 200 g, 330 kcal"]),
    ]

    @Test(arguments: withouts)
    func withoutNeverAddsAFood(_ text: String, _ foods: [String]) { #expect(read(text) == foods, "\(text)") }

    // MARK: Own foods

    /// diary-21: the ending of a word must not decide between the person's milk and a generic one.
    @Test(arguments: [
        "молоко 500 мл", "500 мл молока", "випив 500 мл молока", "склянка молока 500 мл", "протеїн з молоком 500 мл", "вівсянка на молоці 500 мл",
    ])
    func ownMilkWinsInEveryCase(_ text: String) {
        let names = chosen(text, library: Self.library)
        if text.hasPrefix("протеїн") || text.hasPrefix("вівсянка") {
            #expect(!names.contains { $0.contains("2%") && !$0.contains("0,2%") }, "\(names)")
        } else {
            #expect(names.map { $0.hasSuffix("«Молоко безлактозне 0,2%»") } == [true], "\(names)")
        }
    }

    @Test(arguments: [
        ("Рисовий пудинг", "рисового пудингу 150 г"), ("Хліб житній", "2 скибки хліба"), ("Томатний сік", "200 мл томатного соку"),
        ("Сирники домашні", "3 сирники"), ("Млинці з маком", "2 млинця з маком"), ("Кабачкова ікра", "кабачкової ікри 50 г"),
        ("Огірок солоний", "100 г солоного огірка"), ("Яблуко печене", "печеного яблука 150 г"), ("Гречана каша", "гречаної каші 200 г"),
    ])
    func ownFoodsAreFoundInEveryCase(_ name: String, _ text: String) {
        #expect(chosen(text, library: [Sample.food(name, [100, 1, 1, 1])]).first?.hasSuffix("«\(name)»") == true, "\(chosen(text))")
    }

    /// "Сир" is not the pancakes with it, and "томат" is not the juice.
    @Test func anOwnFoodHasToBeAboutTheWord() {
        #expect(chosen("сир 50 г", library: Self.library) == ["сир «Сир гауда»"])
        #expect(chosen("томат 100 г", library: [Sample.food("Томатний сік", [18, 1, 0, 4])]) == ["томат «Помідор свіжий»"])
        #expect(chosen("рис 100 г", library: [Sample.food("Рисова каша", [90, 2, 1, 18])]) == ["рис «Рис білий довгозернистий, варений»"])
    }

    @Test func aLearnedFoodIsFoundInEveryCase() throws {
        let milk = MealComponent(food: Sample.milk, quantity: EnteredQuantity(200, .milliliter))
        let habit = try #require(FoodHabit(spelling: "молоко", component: milk, at: at("2026-12-20", "09:00")))
        for text in ["молоко 500 мл", "500 мл молока"] {
            #expect(resolve(text, in: context(habits: [habit])).map(\.component.food.name) == [Sample.milk.name], "\(text)")
        }
    }

    /// Coffee with milk was learned. Coffee without it is something else.
    @Test func aLearnedFoodKeepsItsWithout() throws {
        let latte = MealComponent(food: Sample.food("Лате", [45, 2, 2, 4]), quantity: EnteredQuantity(200, .gram))
        let habit = try #require(FoodHabit(spelling: "кава з молоком", component: latte, at: at("2026-12-20", "09:00")))
        #expect(resolve("кава з молоком 200 г", in: context(habits: [habit])).map(\.component.food.name) == ["Лате"])
        #expect(resolve("кава без молока 200 г", in: context(habits: [habit])).map(\.component.food.name) == ["Кава чорна без цукру"])
    }

    // MARK: Drinks

    /// diary-22: millilitres count where the same USDA record says what a fluid ounce weighs.
    @Test func beerIsCountedInMillilitres() {
        #expect(read("пиво 0,5") == ["пиво: 502.14 g, 216 kcal"] && read("пиво 500 мл") == ["пиво: 502.14 g, 216 kcal"])
    }

    @Test(arguments: [
        ("молоко 200 мл", "молоко: 207.96 g, 104 kcal"), ("кава 200 мл", "кава: 200.18 g, 2 kcal"), ("чай 250 мл", "чай: 250.22 g, 3 kcal"),
        ("кола 330 мл", "кола: 342.57 g, 144 kcal"), ("вершки 36% 50 мл", "вершки: 50.38 g, 171 kcal"),
        ("лимонний сік 30 мл", "лимонний сік: 30.94 g, 7 kcal"), ("мед 10 мл", "мед: 14.33 g, 44 kcal"),
        ("соняшникова олія 10 мл", "соняшникова олія: 9.21 g, 81 kcal"),
    ])
    func drinksAndOtherLiquidsAreCountedInMillilitres(text: String, expected: String) {
        #expect(read(text) == [expected])
    }

    /// diary-32: the weight of the tin and the weight without the liquid are one food.
    @Test func aTinWithItsDrainedWeightIsOneFood() {
        #expect(resolve("тунець 185 г банка, без рідини 130 г", in: context()).map(\.component.portion.resolved?.amount) == [130])
    }

    /// A level spoon holds 15 or 5 ml, and the density makes a weight of it. The result is an estimate, and a heap or a powder
    /// is still a question.
    @Test func aSpoonOfALiquidHasAWeight() throws {
        #expect(read("1 ст. л. меду") == ["меду: 21.49 g, 65 kcal"])
        #expect(read("2 ч. л. меду") == ["меду: 14.33 g, 44 kcal"])
        #expect(read("1 столова ложка соняшникової олії") == ["соняшникової олії: 13.82 g, 122 kcal"])
        #expect(resolve("1 ст. л. меду", in: context()).first?.component.portion.resolved?.isEstimate == true)
        #expect(resolve("1 ст. л. меду з гіркою", in: context()).map(\.component.portion.problem)
            == [.missing(.spoonCalibration(.tablespoon, .heaped))])
        #expect(resolve("1 ст. л. цукру", in: context()).map(\.component.portion.problem) == [.missing(.spoonCalibration(.tablespoon, .level))])
    }

    // MARK: Words around the food

    /// diary-25
    @Test(arguments: [
        "щойно з'їв вівсянку 250 г", "зараз їм вівсянку 250 г", "оце з'їв вівсянку 250 г", "на роботі з'їв вівсянку 250 г",
        "в кафе з'їв вівсянку 250 г", "вдома з'їв вівсянку 250 г", "купив вівсянку 250 г", "приготував вівсянку 250 г",
        "можеш записати вівсянку 250 г", "Привіт! Запиши вівсянку 250 г", "привіт запиши вівсянку 250 г", "I've just eaten oatmeal 250 g",
        "can you log 250 g of oatmeal", "Hi! Log 250 g of oatmeal", "właśnie zjadłem owsiankę 250 g", "вівсянка 250 г на роботі",
        "з'їв вівсянку в офісі 250 г", "в макдональдсі з'їв вівсянку 250 г", "я собі зварила вівсянку, 250 г", "ще трохи вівсянки, 250 г",
        "запиши, будь ласка, вівсянку 250 г", "додай у щоденник вівсянку 250 г", "could you please add oatmeal 250 g", "у мене була вівсянка 250 г",
        "I had oatmeal at work, 250 g", "teraz jem owsiankę 250 g", "w pracy zjadłem owsiankę 250 g", "вівсянка: 250 г", "сніданок: вівсянка 250 г",
        "смачна вівсянка 250 г", "I'm eating oatmeal, 250 g", "снідаю вівсянкою 250 г",
    ])
    func everydayWordsAreNotPartOfTheName(_ text: String) {
        let foods = resolve(text, in: context())
        #expect(foods.map(\.component.food.name) == ["Вівсяна каша на воді"], "\(text): \(chosen(text))")
        #expect(foods.first?.component.contribution?[.energy]?.value == "177.5", "\(text)")
    }

    @Test(arguments: ["п'ю каву", "зараз п'ю каву", "drinking coffee", "piję kawę", "трохи кави", "a bit of coffee"])
    func anAmountNobodySaidStaysOpen(_ text: String) {
        #expect(resolve(text, in: context()).map(\.component.food.name) == ["Кава чорна без цукру"], "\(text): \(chosen(text))")
        #expect(resolve(text, in: context()).map(\.component.portion.problem) == [.missing(.amount)])
    }

    /// Food nobody knows is saved under its name and not under the form it had in the sentence.
    @Test(arguments: [
        ("кефіру 250 г", "Кефір"), ("тарілка борщу 400 г", "Борщ"), ("випив 200 г компоту", "Компот"), ("тарілка грибного супу", "Грибний суп"),
        ("200 мл томатного соку", "Томатний сік"), ("склянка узвару", "Узвар"), ("порція плову", "Плов"), ("кусок холодцю", "Холодець"),
        ("200 г супу з грибами", "Суп з грибами"), ("2 шматки домашньої піци", "Домашня піца"), ("скибка рулки", "Рулка"),
        ("з'їв піцу 300 г", "Піцу"), ("борщ 300 г", "Борщ"), ("2 вареники", "Вареники"),
        ("kefir 250 g", "Kefir"),
    ])
    func anUnknownFoodGetsItsPlainName(_ text: String, _ name: String) {
        #expect(resolve(text, in: context()).map(\.component.food.name) == [name], "\(text)")
    }

    /// An estimated dish knows an ordinary portion. It stands for a portion and for a part of one, never for pieces, for a plate of
    /// unknown size or for a weight that was said and is unclear.
    @Test func anOrdinaryPortionStandsOnlyForAPortion() throws {
        for text in ["порція пельменів", "2 порції борщу", "половина піци", "пів піци", "half a pizza", "третину піци"] {
            let component = try #require(resolve(text, in: context()).first).component
            #expect(component.portion.resolved != nil && component.assumptions.contains("typical_portion"), "\(text)")
        }
        let questions: [(String, MissingFact)] = [
            ("10 пельменів", .pieceWeight), ("2 вареники", .pieceWeight), ("2 бургери", .pieceWeight), ("2 шматки піци", .pieceWeight),
            ("пачка пельменів", .packageNetContent), ("третину піци 600 г", .servingSize), ("тарілка борщу", .amount), ("борщ", .amount),
        ]
        for (text, fact) in questions {
            let component = try #require(resolve(text, in: context()).first).component
            #expect(component.portion.problem == .missing(fact) && !component.assumptions.contains("typical_portion"), "\(text)")
        }
    }

    private static let headings: [Sentence] = [
        ("бутерброд: хліб 30 г, сир 20 г", ["хліб: 30 g, 80 kcal", "сир: 20 g, 71 kcal"]),
        ("sandwich: bread 30 g, cheese 20 g", ["bread: 30 g, 80 kcal", "cheese: 20 g, 81 kcal"]),
        ("кава: 200 г", ["кава: 200 g, 2 kcal"]), ("обід: курка 150 г, рис 100 г", ["курка: 150 g, 248 kcal", "рис: 100 g, 130 kcal"]),
        // The parts are listed, so the whole is not counted on top of them.
        ("бутерброд 50 г: хліб 30 г, сир 20 г", ["хліб: 30 g, 80 kcal", "сир: 20 g, 71 kcal"]),
        // What is printed on the wrapper counts more than its parts.
        ("бутерброд 250 ккал: хліб 30 г, сир 20 г", ["бутерброд: 1 serving, 250 kcal"]),
    ]

    @Test(arguments: headings)
    func aHeadingIsNotAFood(_ text: String, _ foods: [String]) { #expect(read(text) == foods, "\(text)") }

    @Test(arguments: ["Привіт!", "Добрий день", "дякую, до побачення", "didn't have dinner", "to samo co wczoraj na kolację", "не снідав"])
    func smallTalkNamesNoFood(_ text: String) {
        #expect(FoodListReader.read(text).allSatisfy { $0.name.isEmpty || IntentWords.same.contains($0.name.lowercased()) }, "\(chosen(text))")
    }

    // MARK: What was assumed

    /// diary-35, diary-41: it has to be in the entry itself, because only that is saved.
    @Test(arguments: [
        ("курка 150", ["genericFood", "unit"]), ("2 котлети, 160 г", ["genericFood", "total"]), ("десь 200 г рису", ["approximate", "genericFood"]),
        ("рис близько 200 г", ["approximate", "genericFood"]), ("about 200 g of rice", ["approximate", "genericFood"]),
        ("rice, 200 g or so", ["approximate", "genericFood"]), ("ryż jakieś 200 g", ["approximate", "genericFood"]), ("рис 200 г", ["genericFood"]),
    ])
    func whatWasAssumedStaysWithTheFood(_ text: String, _ assumptions: [String]) throws {
        let component = try #require(resolve(text, in: context()).first).component
        #expect(component.assumptions == assumptions, "\(text)")
        #expect((component.portion.evidence.note != nil) == (assumptions != ["genericFood"]), "\(text)")
        #expect(component.portion.resolved?.isEstimate == assumptions.contains("approximate") && component.contributionRange == nil, "\(text)")
    }

    @Test func theUsualAmountIsMarkedAsAHabit() throws {
        let powder = MealComponent(food: Sample.powder, quantity: EnteredQuantity(40, .gram))
        let once = try #require(FoodHabit(spelling: "протеїн", component: powder, at: at("2026-12-19", "09:00")))
        let habit = once.confirming(powder, spelling: "протеїн", at: at("2026-12-20", "09:00"))
        let component = try #require(resolve("протеїн", in: context(habits: [habit])).first).component
        #expect(component.assumptions == ["usualAmount"] && component.portion.evidence.source == .habit)
        #expect(component.portion.resolved?.amount == 40)
    }
}
