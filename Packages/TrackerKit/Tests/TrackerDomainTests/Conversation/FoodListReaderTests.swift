import Testing
@testable import TrackerDomain

/// What stands after a comma still belongs to the food before it.
@Suite struct FoodListReaderTests {
    private func read(_ text: String) -> [String] {
        FoodListReader.read(text).map { food in
            food.name + (food.quantity.map { " \(($0.value * $0.fraction).canonicalText) \($0.unit)" } ?? "")
                + (food.packageNet.map { ", pack \($0.value.canonicalText)" } ?? "")
                + (food.energy.map { ", \($0.kilocalories.canonicalText) kcal" } ?? "") + (food.isTotalAssumed ? "?" : "")
        }
    }

    @Test(arguments: [
        ("2 котлети по 80 г", ["котлети 160 gram"]),
        ("2 котлети, по 80 г", ["котлети 160 gram"]),
        ("3 сирники, кожен 60 г", ["сирники 180 gram"]),
        ("2 котлети, разом 160 г", ["котлети 160 gram"]),
        ("2 пачки рису, по 90 г", ["рису 2 package, pack 90"]),
        ("рис 150 г, 195 ккал", ["рис 150 gram, 195 kcal"]),
        ("сібас, 300 г", ["сібас 300 gram"]),
        ("банан, 2 шт", ["банан 2 piece"]),
    ])
    func theSecondClauseCompletesTheFirst(_ text: String, _ foods: [String]) { #expect(read(text) == foods) }

    @Test func forEachHoldsForSeveralFoods() {
        #expect(read("курка і рис, по 100 г") == ["курка 100 gram", "рис 100 gram"])
        #expect(read("банан 120 г, курка і рис, по 100 г") == ["банан 120 gram", "курка 100 gram", "рис 100 gram"])
        #expect(read("курка, рис 150 г") == ["курка", "рис 150 gram"], "Without «по» the amount is only the rice's")
    }

    @Test func piecesInAPackHoldForEveryCountedFood() {
        let foods = FoodListReader.read("2 млинці з маком, 2 з сиром, по 3 в упаковці").filter { !$0.name.isEmpty }
        #expect(foods.map(\.piecesPerPackage) == [3, 3] && foods.map { $0.quantity?.value } == [2, 2])
    }

    /// Halving or doubling is a large error, so the review says how the weight was read.
    @Test func aWeightAfterACountIsMarked() {
        #expect(read("2 котлети, 160 г") == ["котлети 160 gram?"])
        #expect(read("хліб 2 скибки, 60 г") == ["хліб 60 gram?"])
    }

    @Test func severalFoodsStaySeparate() {
        #expect(read("200 г риби, 2 скибки хліба і чай") == ["риби 200 gram", "хліба 2 slice", "чай"])
        #expect(read("сир 200 г, сметана 20 г") == ["сир 200 gram", "сметана 20 gram"])
    }
}
