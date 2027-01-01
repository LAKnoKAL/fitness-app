import Foundation

/// Reads what the person's own food server sends back. It is checked like anything else from outside.
/// Fields a newer server adds are ignored; a missing or odd one makes the reply unusable.
public enum FoodServerReply {
    public struct Failure: Sendable, Hashable {
        public let code: String
        public let reason: String?
        public let retryAfterSeconds: Int?
    }

    public struct Session: Sendable, Hashable {
        public let token: String
        public let lifetimeSeconds: Int
    }

    /// What the server can do and what it costs, shown before anything is sent.
    public struct Capabilities: Sendable, Hashable {
        /// `nil` when the server has no food analysis.
        public let analysis: ProviderDescriptor?
        /// The server answers with sample data instead of asking a model.
        public let isSampleData: Bool
        /// Money already spent today and the ceiling, in US dollars.
        public let spentToday: Rational?
        public let dailyLimit: Rational?
        public let hasGenericFoods: Bool
        public let hasProducts: Bool
        public let limits: Limits
    }

    /// What the server takes in one request. Whoever runs it can set these. One that does not say has the usual ones, and
    /// the app never sends more than its own limits allow.
    public struct Limits: Sendable, Hashable {
        public var pictures = FoodAnalysisRequest.Limits.inputs
        public var pictureBytes = FoodAnalysisRequest.Limits.pictureBytes
        /// How long the model may take. The way there and back comes on top.
        public var answerSeconds = 90

        public init() {}
    }

    // MARK: Decoding

    /// The analysis and who made it, still unchecked. `FoodAnalysisService` decodes and validates the draft.
    public static func answer(in reply: Data) -> InterpretedAnswer? {
        guard let body = object(reply), let draft = body["draft"]?.data else { return nil }
        /// Shown to the person and stored with entries, so nothing longer than a name gets in.
        func name(_ key: String) -> String? { body["extraction"]?[key]?.string.flatMap { (1...80).contains($0.count) ? $0 : nil } }
        return InterpretedAnswer(draft, model: name("model"), extractionVersion: name("version"))
    }

    public static func failure(in reply: Data) -> Failure? {
        guard let error = object(reply)?["error"], let code = error["code"]?.string else { return nil }
        return Failure(
            code: code, reason: error["reason"]?.string,
            // The longest wait there is ends at midnight. Anything else is no answer to "when".
            retryAfterSeconds: error["retry_after_seconds"]?.integer.flatMap { (1...86_400).contains($0) ? $0 : nil }
        )
    }

    public static func session(in reply: Data) -> Session? {
        guard let body = object(reply), let token = body["token"]?.string, !token.isEmpty,
              let seconds = body["expires_in"]?.integer, seconds > 0 else { return nil }
        return Session(token: token, lifetimeSeconds: seconds)
    }

    public static func capabilities(in reply: Data, host: String) -> Capabilities? {
        guard let body = object(reply), let drafts = body["food_drafts"] else { return nil }
        let isSample = drafts["is_sample_data"]?.bool ?? false
        var analysis: ProviderDescriptor?
        if drafts["available"]?.bool == true, let model = drafts["model"]?.string {
            let price = drafts["price"].flatMap { price -> ProviderDescriptor.TokenPrice? in
                guard let input = price["input_per_million_tokens"]?.amount,
                      let output = price["output_per_million_tokens"]?.amount,
                      let currency = price["currency"]?.string else { return nil }
                return .init(
                    input: input, output: output, currency: currency, asOf: price["checked_on"]?.string.flatMap(LocalDate.init(iso:)),
                    ceiling: price["at_most"].flatMap(ceiling)
                )
            }
            analysis = .openAIResponses(
                host: host, organization: drafts["recipient"]?.string ?? host, model: model, price: price,
                retentionDays: drafts["retention"]?["days"]?.integer,
                extractionVersion: drafts["extraction_version"]?.string ?? FoodExtraction.version,
                capabilities: drafts["supports_images"]?.bool == true ? [.text, .pictures] : [.text]
            )
        }
        return Capabilities(
            analysis: analysis, isSampleData: isSample, spentToday: drafts["spending"]?["used_today_usd"]?.amount,
            dailyLimit: drafts["spending"]?["daily_limit_usd"]?.amount,
            hasGenericFoods: body["foods"]?["available"]?.bool ?? false,
            hasProducts: body["products"]?["available"]?.bool ?? false, limits: limits(body["limits"])
        )
    }

    private static func limits(_ stated: StrictJSON?) -> Limits {
        var limits = Limits()
        if let pictures = stated?["images"]?.integer, pictures > 0 { limits.pictures = min(limits.pictures, pictures) }
        if let bytes = stated?["image_bytes"]?.integer, bytes > 0 { limits.pictureBytes = min(limits.pictureBytes, bytes) }
        if let seconds = stated?["answer_timeout_seconds"]?.integer, (1...3600).contains(seconds) { limits.answerSeconds = seconds }
        return limits
    }

    private static func ceiling(_ parts: StrictJSON) -> ProviderDescriptor.TokenPrice.Ceiling? {
        guard let request = parts["request_usd"]?.amount, let picture = parts["picture_usd"]?.amount,
              let text = parts["text_usd"]?.amount, let characters = parts["thousand_characters_usd"]?.amount else { return nil }
        return .init(request: request, picture: picture, text: text, thousandCharacters: characters)
    }

    /// Foods from USDA FoodData Central. `nil` when the reply is not a food list.
    public static func genericFoods(in reply: Data, accessedOn: LocalDate) -> [FoodSnapshot]? {
        guard let foods = object(reply)?["foods"]?.array else { return nil }
        return foods.compactMap { genericFood($0, accessedOn: accessedOn) }
    }

    /// One food with everything the catalogue says about it.
    public static func genericFood(in reply: Data, accessedOn: LocalDate) -> FoodSnapshot? {
        object(reply).flatMap { genericFood($0, accessedOn: accessedOn) }
    }

    private static func genericFood(_ food: StrictJSON, accessedOn: LocalDate) -> FoodSnapshot? {
        guard let id = food["id"]?.string, let name = food["description"]?.string else { return nil }
        return snapshot(
            food, name: name, brand: nil, barcode: nil, packaging: .none,
            source: FoodSource(
                kind: .usda, identifier: id, version: food["publication_date"]?.string, accessedOn: accessedOn,
                attribution: food["attribution"]?["text"]?.string
            )
        )
    }

    public enum ProductResult: Sendable, Hashable {
        case found(FoodSnapshot)
        /// The record is for another country, or does not say what its numbers refer to. The label in hand is next.
        case notUsable
        case malformed
    }

    /// One product from Open Food Facts, only if it is sold in `market` or the record does not say where.
    public static func product(
        in reply: Data, barcode: String, market: String, language: AppLanguage, accessedOn: LocalDate
    ) -> ProductResult {
        guard let body = object(reply), body["barcode"]?.string == barcode,
              let match = body["market"]?["match"]?.string else { return .malformed }
        guard match != "no" else { return .notUsable }
        guard let name = body["names"]?[language.rawValue]?.string ?? body["name"]?.string,
              let food = snapshot(
                  body, name: name, brand: body["brand"]?.string, barcode: barcode,
                  packaging: packaging(body["quantity_text"]?.string),
                  source: FoodSource(
                      kind: .openFoodFacts, identifier: barcode, market: match == "yes" ? market : nil,
                      version: body["last_modified"]?.string, accessedOn: accessedOn,
                      attribution: body["attribution"]?["text"]?.string
                  )
              ) else { return .notUsable }
        return .found(food)
    }

    // MARK: Foods

    private static func snapshot(
        _ food: StrictJSON, name: String, brand: String?, barcode: String?, packaging: Packaging, source: FoodSource
    ) -> FoodSnapshot? {
        guard let column = food["facts"]?.array?.first, let amount = column["basis_value"]?.amount, amount.isPositive,
              let unit = column["basis_unit"]?.string.flatMap(MeasureUnit.init(serverUnit:)) else { return nil }
        let facts = (column["values"]?.array ?? []).compactMap { value -> LabelFact? in
            guard let name = value["nutrient"]?.string, let number = value["value"]?.amount, !number.isNegative,
                  let unit = value["unit"]?.string.flatMap(NutrientUnit.init(rawValue:)) else { return nil }
            let qualifier = value["qualifier"]?.string.flatMap(NutrientAmount.Qualifier.init(serverName:)) ?? .equals
            return LabelFact(NutrientID(rawValue: name), number, unit, qualifier: qualifier)
        }
        guard !facts.isEmpty else { return nil }
        let convention = food["carbohydrate_convention"]?.string.flatMap(CarbohydrateConvention.init) ?? .unknown
        let basis = Measure(amount, unit)
        let label = LabelNormalizer.normalize(facts, basis: basis, convention: convention)
        var packaging = packaging
        if let grams = column["serving_g"]?.amount, grams.isPositive { packaging.servingSize = Measure(grams, .gram) }
        return FoodSnapshot(
            name: String(name.prefix(200)), brand: brand, barcode: barcode, basis: basis, nutrients: label.nutrients,
            packaging: packaging, carbohydrateConvention: label.convention, energyOrigin: label.energyOrigin, source: source,
            originalFacts: facts
        )
    }

    /// Only a plain "500 g" or "1 л". "6 x 80 g" and "500 g (drained 300 g)" are left for the person to read.
    static func packaging(_ text: String?) -> Packaging {
        guard let match = text?.lowercased().wholeMatch(of: /\s*(\d+(?:[.,]\d+)?)\s*(g|г|kg|кг|ml|мл|cl|l|л)\s*[e℮]?\s*/),
              let number = Rational(canonical: String(match.output.1).replacingOccurrences(of: ",", with: ".")), number.isPositive
        else { return .none }
        return switch match.output.2 {
        case "g", "г": Packaging(netWeight: number)
        case "kg", "кг": Packaging(netWeight: number * 1000)
        case "cl": Packaging(netVolume: number * 10)
        case "l", "л": Packaging(netVolume: number * 1000)
        default: Packaging(netVolume: number)
        }
    }

    private static func object(_ data: Data) -> StrictJSON? {
        guard let json = try? StrictJSON(data), case .object = json else { return nil }
        return json
    }
}

// MARK: - Reading fields

extension StrictJSON {
    fileprivate subscript(_ key: String) -> StrictJSON? {
        guard case .object(let members) = self, let value = members[key], value != .null else { return nil }
        return value
    }

    fileprivate var string: String? { if case .string(let text) = self { text } else { nil } }
    fileprivate var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    fileprivate var array: [StrictJSON]? { if case .array(let elements) = self { elements } else { nil } }

    /// Money and prices arrive as text, so that no number format can round them.
    fileprivate var amount: Rational? {
        switch self {
        case .number(let value): value
        case .string(let text): Rational(canonical: text)
        default: nil
        }
    }

    fileprivate var integer: Int? {
        guard case .number(let value) = self, let number = Int(value.canonicalText) else { return nil }
        return number
    }
}

extension MeasureUnit {
    fileprivate init?(serverUnit: String) {
        switch serverUnit {
        case "g": self = .gram
        case "ml": self = .milliliter
        case "serving": self = .serving
        case "piece": self = .piece
        case "package": self = .package
        // "unknown": 100 g and 100 ml of a drink differ, and nobody said which one it is.
        default: return nil
        }
    }
}

extension NutrientAmount.Qualifier {
    fileprivate init?(serverName: String) {
        switch serverName {
        case "equals": self = .equals
        case "less_than": self = .lessThan
        case "approximate": self = .approximate
        default: return nil
        }
    }
}
