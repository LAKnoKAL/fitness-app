import Foundation
import Testing
@testable import TrackerDomain

@Suite struct KnownProductTests {
    private let code = "4820000000017"

    private func product(_ name: String, _ kcal: Rational) -> FoodSnapshot {
        var food = Sample.food(name, [kcal, 5, 8, 8], packaging: Packaging(netWeight: 500))
        food.barcode = code
        return food
    }

    private func log(_ food: FoodSnapshot, _ iso: String, grams: Rational = 200, in bench: Workbench) throws {
        let component = MealComponent(food: food, quantity: EnteredQuantity(grams, .gram))
        try bench.commit(try bench.editor.add(Sample.meal([component], at: at(iso, "13:00")), as: .consumed))
    }

    @Test func theLibraryComesFirst() throws {
        let bench = Workbench()
        try log(product("Старі значення", 100), "2026-12-20", in: bench)
        try bench.engine.apply(try #require(try bench.editor.keep([product("Риба", 130)], operationID: UUID())))
        let known = try #require(try KnownProduct.find(code, before: bench.clock.now, in: bench.engine))
        #expect(known.food.name == "Риба")
        #expect(known.link != nil)
    }

    @Test func otherwiseTheLatestEntryIsUsed() throws {
        let bench = Workbench()
        try log(product("Давно", 100), "2026-12-01", grams: 150, in: bench)
        try log(product("Недавно", 120), "2026-12-19", in: bench)
        let known = try #require(try KnownProduct.find(code, before: bench.clock.now, in: bench.engine))
        #expect(known.food.name == "Недавно")
        #expect(known.usualQuantity == nil)
    }

    /// The same scoop of powder every morning. Another amount once, and the app asks again.
    @Test(arguments: [false, true]) func theSameAmountTwiceIsTheUsualOne(isSaved: Bool) throws {
        let bench = Workbench(), powder = product("Протеїн", 375)
        if isSaved { try bench.engine.apply(try #require(try bench.editor.keep([powder], operationID: UUID()))) }
        func usual() throws -> Rational? { try KnownProduct.find(code, before: bench.clock.now, in: bench.engine)?.usualQuantity?.value }
        try log(powder, "2026-12-17", grams: 40, in: bench)
        #expect(try usual() == nil, "Once is no habit")
        try log(powder, "2026-12-18", grams: 40, in: bench)
        #expect(try usual() == 40)
        try log(powder, "2026-12-19", grams: 25, in: bench)
        #expect(try usual() == nil)
    }

    /// Two photos that look like 250 g are no habit.
    @Test func whatPicturesLookLikeIsNoUsualAmount() throws {
        let bench = Workbench()
        for iso in ["2026-12-18", "2026-12-19"] {
            let seen = MealComponent(
                food: product("Риба", 130), quantity: EnteredQuantity(250, .gram), evidence: QuantityEvidence(.visualEstimate)
            )
            try bench.commit(try bench.editor.add(Sample.meal([seen], at: at(iso, "13:00")), as: .consumed))
        }
        let known = try #require(try KnownProduct.find(code, before: bench.clock.now, in: bench.engine))
        #expect(known.usualQuantity == nil)
    }

    /// One code, two countries, two recipes.
    @Test func valuesFromAnotherCountryAreMarked() throws {
        let bench = Workbench()
        var polish = product("Serek", 98)
        polish.source = FoodSource(kind: .label, market: "PL")
        try bench.engine.apply(try #require(try bench.editor.keep([polish], operationID: UUID())))
        func market(asking market: String?) throws -> String? {
            try KnownProduct.find(code, market: market, before: bench.clock.now, in: bench.engine)?.otherMarket
        }
        #expect(try market(asking: "UA") == "PL")
        #expect(try market(asking: "PL") == nil && market(asking: nil) == nil)
    }

    /// American packs print twelve digits for the same code that a European reader reports with a zero in front.
    @Test func twelveAndThirteenDigitsAreOneCode() throws {
        #expect(PackageBarcode.normalized("036000291452") == PackageBarcode.normalized("0036000291452"))
    }

    @Test(arguments: ["", "4820000000018", "12345", "https://example.com", "48200000000 7"])
    func somethingElseIsNoProduct(_ text: String) throws {
        #expect(PackageBarcode.normalized(text) == nil)
        #expect(try KnownProduct.find(text, before: .now, in: Workbench().engine) == nil)
    }

    @Test func anUnknownCodeFindsNothing() throws {
        #expect(try KnownProduct.find(code, before: .now, in: Workbench().engine) == nil)
    }
}
