import Foundation
import Testing
@testable import TrackerDomain

@Suite struct FoodServerReplyTests {
    private let day = LocalDate(iso: "2026-12-27")!

    @Test func theDraftIsCutOutWithItsExactNumbers() throws {
        let reply = Data(#"{"draft":{"price":0.1,"value":130.25},"extraction":{"model":"m"},"usage":{"cost_usd":"0.01"}}"#.utf8)
        let answer = try #require(FoodServerReply.answer(in: reply))
        #expect(String(decoding: answer.draft, as: UTF8.self) == #"{"price":0.1,"value":130.25}"#)
        #expect(answer.model == "m" && answer.extractionVersion == nil)
        let talkative = Data(#"{"draft":{},"extraction":{"model":"\#(String(repeating: "m", count: 200))","version":"food-draft-1.ab"}}"#.utf8)
        #expect(FoodServerReply.answer(in: talkative) == InterpretedAnswer(Data("{}".utf8), extractionVersion: "food-draft-1.ab"))
        #expect(FoodServerReply.answer(in: Data("<html>".utf8)) == nil)
        #expect(FoodServerReply.answer(in: Data(#"{"error":{"code":"timeout"}}"#.utf8)) == nil)
    }

    @Test func errorsKeepTheirCodeAndWait() {
        let failure = FoodServerReply.failure(
            in: Data(#"{"error":{"code":"rate_limited","reason":"too_many_requests","retry_after_seconds":12}}"#.utf8)
        )
        #expect(failure == .init(code: "rate_limited", reason: "too_many_requests", retryAfterSeconds: 12))
    }

    /// Such a number once ended the app while it counted the minutes.
    @Test func aWaitThatNobodyCanMeanIsDropped() {
        func wait(_ seconds: String) -> Int? {
            FoodServerReply.failure(in: Data(#"{"error":{"code":"rate_limited","retry_after_seconds":\#(seconds)}}"#.utf8))?.retryAfterSeconds
        }
        #expect(wait("9223372036854775807") == nil && wait("86401") == nil && wait("0") == nil && wait("-5") == nil)
        #expect(wait("86400") == 86400 && wait("1") == 1)
    }

    @Test func theLimitsOfTheServerCount() throws {
        func limits(_ text: String) throws -> FoodServerReply.Limits {
            try #require(FoodServerReply.capabilities(in: Data(#"{"food_drafts":{"available":false}\#(text)}"#.utf8), host: "food.example")).limits
        }
        let stated = try limits(#","limits":{"images":5,"image_bytes":500000,"answer_timeout_seconds":300}"#)
        #expect(stated.pictures == 5 && stated.pictureBytes == 500_000 && stated.answerSeconds == 300)
        // An older server says nothing, and a generous one does not change what the app sends at most.
        #expect(try limits("") == .init())
        #expect(try limits(#","limits":{"images":50,"image_bytes":20000000,"answer_timeout_seconds":null}"#) == .init())
    }

    @Test func aSessionNeedsATokenAndALifetime() {
        #expect(FoodServerReply.session(in: Data(#"{"token":"a.b","expires_in":900}"#.utf8))?.lifetimeSeconds == 900)
        #expect(FoodServerReply.session(in: Data(#"{"token":"","expires_in":900}"#.utf8)) == nil)
        #expect(FoodServerReply.session(in: Data(#"{"token":"a.b","expires_in":0}"#.utf8)) == nil)
    }

    @Test func pricesAndRetentionComeFromTheServer() throws {
        let reply = Data("""
        {"food_drafts":{"available":true,"provider":"openai","recipient":"OpenAI","is_sample_data":false,"model":"m-1",
        "supports_images":true,"extraction_version":"food-draft-1+rules.7",
        "price":{"currency":"USD","input_per_million_tokens":"0.10","output_per_million_tokens":"0.50","checked_on":"2026-12-27"},
        "spending":{"daily_limit_usd":"0.50","used_today_usd":"0.003","resets_at":"2026-12-28T00:00:00.000Z"},
        "retention":{"days":30}},"foods":{"available":true},"products":{"available":false}}
        """.utf8)
        let capabilities = try #require(FoodServerReply.capabilities(in: reply, host: "food.example"))
        let analysis = try #require(capabilities.analysis)
        #expect(analysis.recipient == .init(organization: "OpenAI", host: "food.example"))
        #expect(analysis.price == .init(input: "0.1", output: "0.5", currency: "USD", asOf: day))
        #expect(analysis.retentionDays == 30 && analysis.extractionVersion == "food-draft-1+rules.7")
        #expect(capabilities.spentToday == "0.003")
        #expect(capabilities.hasGenericFoods && !capabilities.hasProducts && !capabilities.isSampleData)

        let off = Data(#"{"food_drafts":{"available":false},"foods":{"available":false},"products":{"available":false}}"#.utf8)
        #expect(FoodServerReply.capabilities(in: off, host: "food.example")?.analysis == nil)
    }

    /// People care what this very photo costs, and nobody can picture a million tokens.
    @Test func theMostARequestCanCostIsTheSumOfItsParts() throws {
        func price(_ ceiling: String) -> ProviderDescriptor.TokenPrice? {
            FoodServerReply.capabilities(in: Data("""
            {"food_drafts":{"available":true,"recipient":"OpenAI","model":"m-1","price":{"currency":"USD",
            "input_per_million_tokens":"0.10","output_per_million_tokens":"0.50","checked_on":null\(ceiling)}}}
            """.utf8), host: "food.example")?.analysis?.price
        }
        let request = try FoodAnalysisRequest(mode: .menu, language: .ukrainian, note: "обід", inputs: [
            .init(id: "img-1", content: .picture(try #require(JPEGImage(SyntheticJPEG.file())))),
            .init(id: "img-2", content: .text(String(repeating: "а", count: 1000))),
        ])
        let known = try #require(price(
            #","at_most":{"request_usd":"0.01","picture_usd":"0.0005","text_usd":"0.0001","thousand_characters_usd":"0.0002"}"#
        ))
        // 1,004 characters are two started thousands.
        #expect(known.most(for: request) == "0.011")
        // An older server says nothing about it, and the app must not guess.
        #expect(try #require(price("")).most(for: request) == nil)
    }

    /// A server without a model passes nothing on, so nobody else may be named as the recipient.
    @Test func sampleDataNamesNoOneElse() throws {
        let reply = Data("""
        {"food_drafts":{"available":true,"provider":"mock","recipient":null,"is_sample_data":true,"model":"mock",
        "price":{"currency":"USD","input_per_million_tokens":"0","output_per_million_tokens":"0","checked_on":null}}}
        """.utf8)
        let capabilities = try #require(FoodServerReply.capabilities(in: reply, host: "food.example"))
        #expect(capabilities.isSampleData)
        #expect(capabilities.analysis?.recipient == .init(organization: "food.example", host: "food.example"))
        #expect(capabilities.analysis?.price == .init(input: 0, output: 0, currency: "USD", asOf: nil))
    }

    @Test func usdaFoodsKeepTheirIdentityAndMissingValuesStayUnknown() throws {
        let record = """
            {"id":"169704","source":"usda_fdc","description":"Rice, brown, cooked",
            "publication_date":"2019-04-01","carbohydrate_convention":"total","attribution":{"text":"USDA"},
            "facts":[{"basis_value":100,"basis_unit":"g","serving_g":null,"values":[
            {"nutrient":"energy","value":123,"unit":"kcal","qualifier":"equals","source_field":"Energy"},
            {"nutrient":"protein","value":2.74,"unit":"g","qualifier":"equals","source_field":"Protein"},
            {"nutrient":"carbohydrate","value":25.58,"unit":"g","qualifier":"equals","source_field":"Carbohydrate, by difference"},
            {"nutrient":"fiber","value":1.6,"unit":"g","qualifier":"equals","source_field":"Fiber, total dietary"},
            {"nutrient":"sodium","value":4,"unit":"mg","qualifier":"equals","source_field":"Sodium, Na"}]}]}
            """
        let reply = Data(#"{"query":"rice","hint":null,"foods":[\#(record),{"id":"1","description":"No facts","facts":[]}]}"#.utf8)
        let foods = try #require(FoodServerReply.genericFoods(in: reply, accessedOn: day))
        // The record on its own has the same layout.
        #expect(FoodServerReply.genericFood(in: Data(record.utf8), accessedOn: day)?.nutrients == foods.first?.nutrients)
        #expect(FoodServerReply.genericFood(in: Data("{}".utf8), accessedOn: day) == nil)
        #expect(foods.count == 1)
        let rice = try #require(foods.first)
        #expect(rice.nutrients[.energy]?.value == 123)
        #expect(rice.nutrients[.protein]?.value == "2.74")
        #expect(rice.nutrients[.salt]?.value == "0.01")
        #expect(rice.nutrients[.fat] == nil)
        #expect(rice.source == FoodSource(
            kind: .usda, identifier: "169704", version: "2019-04-01", accessedOn: day, attribution: "USDA"
        ))
        // USDA counts the fibre in, a Ukrainian label does not. Both figures are kept, and the day adds up one kind.
        #expect(rice.nutrients[.carbohydrate]?.value == "23.98" && rice.nutrients[.totalCarbohydrate]?.value == "25.58")
        #expect(rice.carbohydrateConvention == .available)
    }

    private func product(match: String = "yes", basis: String = "g", quantity: String = "500 g") -> Data {
        Data("""
        {"barcode":"4820000000017","source":"open_food_facts","name":"Fish","names":{"uk":"Риба"},"brand":"B",
        "quantity_text":"\(quantity)","carbohydrate_convention":"unknown","market":{"requested":"UA","match":"\(match)"},
        "last_modified":"2026-01-01T00:00:00.000Z","attribution":{"text":"Open Food Facts"},
        "facts":[{"basis_value":100,"basis_unit":"\(basis)","serving_g":null,"values":[
        {"nutrient":"energy","value":130,"unit":"kcal","qualifier":"equals","source_field":"energy-kcal"},
        {"nutrient":"energy","value":544,"unit":"kJ","qualifier":"equals","source_field":"energy-kj"}]}]}
        """.utf8)
    }

    private func read(_ reply: Data, barcode: String = "4820000000017") -> FoodServerReply.ProductResult {
        FoodServerReply.product(in: reply, barcode: barcode, market: "UA", language: .ukrainian, accessedOn: day)
    }

    @Test func aProductFromThisMarketIsUsed() throws {
        guard case .found(let food) = read(product()) else { return #expect(Bool(false)) }
        #expect(food.name == "Риба")
        #expect(food.packaging.netWeight == 500)
        #expect(food.nutrients[.energy]?.value == 130)
        #expect(food.source.market == "UA")
    }

    @Test func anotherMarketAnotherCodeOrAnUnclearBasisIsNotGuessed() {
        #expect(read(product(match: "no")) == .notUsable)
        #expect(read(product(basis: "unknown")) == .notUsable)
        #expect(read(product(), barcode: "4820000000024") == .malformed)
        if case .found(let food) = read(product(match: "unknown")) {
            #expect(food.source.market == nil)
        } else {
            Issue.record("a record without countries is still a lead")
        }
    }

    @Test(arguments: [("500 g", "500"), ("1,5 кг", "1500"), ("0.33 кг e", "330")])
    func plainWeightsAreRead(text: String, grams: String) {
        #expect(FoodServerReply.packaging(text).netWeight == Rational(canonical: grams))
    }

    @Test(arguments: ["6 x 80 g", "500 g (drained 300 g)", "large", "0 g"])
    func otherQuantitiesAreLeftAlone(text: String) {
        #expect(FoodServerReply.packaging(text) == .none)
    }
}
