/// The label of a supplement, read from pictures. It fills in the ingredients of the product form, where they are
/// checked, and nothing else: a picture never decides on a product, an amount to take or a schedule.
public struct SupplementLabel: Sendable, Hashable {
    /// Likeliest name of the product, as printed.
    public let name: String?
    /// Capsules, tablets, softgels or drops, whichever the label names most often. `nil` when it names none.
    public let pill: DoseUnit?
    /// The form that goes with `pill`.
    public var form: DosageForm? { pill == .drop ? .drops : pill.flatMap { DosageForm(rawValue: $0.rawValue) } }
    private let reading: LabelReading

    /// `nil` when the pictures show no ingredients. Several pictures are taken for sides of one pack.
    public init?(_ images: [RecognizedImage]) {
        func read(_ images: [RecognizedImage]) -> LabelReading? {
            LabelParser.read(images, areSameProduct: true).first { !$0.panels.isEmpty || !$0.unreadable.isEmpty }
        }
        // On food "Склад" opens the list of ingredients, which has no amounts. Here it often stands above the table.
        let images = images.map { $0.rewording(Self.withoutPlural) }
        // One name of a vitamin elsewhere in the picture would be enough to read something without that table.
        func rank(_ reading: LabelReading) -> (Int, Int) {
            let facts = reading.panels.flatMap(\.facts).map(\.nutrient)
            return (Set(facts).subtracting(NutrientID.labelCore).count, reading.panels.count { $0.basis != nil })
        }
        let readings = [images, images.map { $0.rewording(Self.withoutHeading) }].compactMap(read)
        guard let reading = readings.max(by: { rank($0) < rank($1) }) else { return nil }
        self.reading = reading
        name = Self.name(printedIn: images, (reading.names + reading.brands).map(\.text))
        pill = Self.pill(namedIn: images)
    }

    /// Whether the pictures show pills and no food: a supplement with its ingredients, or a box of medicine, which has none
    /// to read. Coffee comes in capsules too, but names no strength and nothing about taking it.
    public static func showsPills(_ images: [RecognizedImage]) -> Bool {
        if let label = SupplementLabel(images) { return label.isSupplement }
        return pill(namedIn: images) != nil && images.flatMap(\.lines).contains { isDirection($0.text) || namesStrength($0.text) }
    }

    /// False for food. Coffee comes in capsules too, so there has to be more than calories and macros, and a label that
    /// states those as well has to count in pills.
    public var isSupplement: Bool {
        let nutrients = Set(reading.panels.flatMap(\.facts).map(\.nutrient))
        let foodLike = nutrients.intersection(NutrientID.labelCore)
        guard pill != nil, nutrients != foodLike else { return false }
        return foodLike.isEmpty || reading.panels.contains { $0.basis?.unit == .piece }
    }

    /// Ingredients of a product that is counted in `unit`.
    ///
    /// The serving stays zero, which the form asks about, unless the label counts in the same thing. A nutrient is listed
    /// without an amount when its value could not be read, differs between two pictures, or stands for another serving or
    /// an unknown one: left out, it would look as if the label did not name it.
    public func ingredients(countedIn unit: DoseUnit) -> IngredientPanel {
        func rank(_ panel: NutritionPanel) -> (Int, Int, Int) {
            (serving(panel.basis, in: unit).isPositive ? 1 : 0, Self.isPerHundred(panel.basis) ? 0 : 1, panel.facts.count)
        }
        let printed = reading.panels.max { rank($0) < rank($1) }
        var panel = IngredientPanel(servingUnits: serving(printed?.basis, in: unit), facts: printed?.facts ?? [])
        // Amounts per 100 g look like those of a tablet once they are in the form.
        if Self.isPerHundred(printed?.basis), !panel.servingUnits.isPositive { panel.lines = [] }
        for other in reading.panels {
            let hundred = !Self.isPerHundred(other.basis) ? "" : other.basis?.unit == .gram ? " / 100 g" : " / 100 ml"
            for fact in other.facts where !panel.lines.contains(where: { $0.nutrient == fact.nutrient }) {
                panel.lines.append(.unstated(fact.nutrient, visibleText: fact.visibleText.map { $0 + hundred }))
            }
        }
        let unread = reading.unreadable.map { (field: $0.field, text: $0.evidence.text) }
            + reading.conflicts.map { (field: $0.field, text: $0.claims.map(\.evidence.text).joined(separator: " / ")) }
        for (field, text) in unread {
            guard case .nutrient(let nutrient, let basis) = field, basis == nil || printed == nil || basis == printed?.basis,
                  !panel.lines.contains(where: { $0.nutrient == nutrient }) else { continue }
            panel.lines.append(.unstated(nutrient, visibleText: text))
        }
        for mention in reading.withoutValue where !panel.lines.contains(where: { $0.nutrient == mention.nutrient }) {
            panel.lines.append(.unstated(mention.nutrient, visibleText: mention.evidence.text))
        }
        return panel
    }

    private static let pieces: Set<DoseUnit> = [.tablet, .capsule, .softgel, .sachet]

    /// "1 таблетка (4 г)" is read as 4 g, and the weight of a tablet turns it back into one.
    private func serving(_ basis: Measure?, in unit: DoseUnit) -> Rational {
        guard let basis else { return 0 }
        switch (basis.unit, unit) {
        case (.piece, _) where Self.pieces.contains(unit) || unit == .other: return basis.amount
        case (.gram, _) where Self.pieces.contains(unit): return reading.packaging.pieceWeight.flatMap(basis.amount.divided) ?? 0
        case (.milliliter, .milliliter), (.scoop, .scoop): return basis.amount
        default: return 0
        }
    }

    private static func isPerHundred(_ basis: Measure?) -> Bool { basis == .per100g || basis == .per100ml }

    // MARK: Words

    private static let pills: [(unit: DoseUnit, beginnings: [String])] = [
        (.capsule, ["капсул", "kapsul", "capsul"]), (.tablet, ["таблет", "tablet"]), (.softgel, ["softgel"]),
        (.drop, ["крапл", "крапел", "kropl", "kropel", "drops"]),
    ]

    private static func pill(namedIn images: [RecognizedImage]) -> DoseUnit? {
        let words = images.flatMap(\.lines).flatMap { TextNormalizer.words($0.text) }.map(TextNormalizer.foldLatin)
        let named = pills.map { pill in
            (unit: pill.unit, count: words.count { word in pill.beginnings.contains(where: word.hasPrefix) })
        }
        return named.max { $0.count < $1.count }.flatMap { $0.count > 0 ? $0.unit : nil }
    }

    /// A single vitamin is called what it holds, "Вітамін D3 2000 МО", and the reader of food labels takes that for a row of
    /// the table. It is a title when it stands above the table or, where the picture shows no heading of one, is printed much
    /// larger than the rest. The largest one counts, and of several like it the first.
    private static func name(printedIn images: [RecognizedImage], _ names: [String]) -> String? {
        let name = names.first { !isDirection($0) }
        var best: (text: String, size: Double)?
        for image in images {
            let heights = image.lines.map(\.box.height).sorted()
            let table = image.lines.filter { isHeading($0.text) }.map(\.box.y).min()
            for line in image.lines.sorted(by: { $0.box.y < $1.box.y }) {
                let size = line.box.height / heights[heights.count / 2]
                let isTitle = namesNutrient(line.text) && !isHeading(line.text) && (table.map { line.box.y < $0 } ?? (size > 1.6))
                guard isTitle || name?.contains(line.text) == true else { continue }
                // Letters with tails make a line look up to a quarter taller than it is.
                if best.map({ size > $0.size * 1.25 }) ?? true { best = (isTitle ? line.text : name ?? line.text, size) }
            }
        }
        return best?.text ?? name
    }

    /// Opens the table: "Склад на 2 капсули", "Supplement facts", "Вміст в 1 таблетці".
    private static func isHeading(_ text: String) -> Bool {
        let words = text.split(separator: " ").map(folded)
        let openings: Set = ["вміст", "порція", "порції", "порцію", "zawartosc", "porcja", "porcji", "facts", "serving"]
        return words.first.map(headings.contains) == true || !openings.isDisjoint(with: words)
    }

    private static func namesNutrient(_ text: String) -> Bool {
        let tokens = TokenizedText(text).tokens
        return tokens.indices.contains { LabelLexicon.name(tokens, at: $0)?.nutrient != nil }
    }

    /// "Приймати по 1 капсулі на день". Such a line looks like a title, and an amount to take must not become a name.
    private static func isDirection(_ text: String) -> Bool {
        let beginnings = ["прийма", "вжива", "дозуван", "застосув", "принима", "przyjmow", "stosow", "dawkow", "dosage", "directions"]
        return TextNormalizer.words(text).map(TextNormalizer.foldLatin).contains { word in
            word == "take" || beginnings.contains(where: word.hasPrefix)
        }
    }

    /// "200 мг", "2000 МО"
    private static func namesStrength(_ text: String) -> Bool {
        let tokens = TokenizedText(text).tokens
        return zip(tokens, tokens.dropFirst()).contains { number, unit in
            number.kind == .number && LabelLexicon.unit(unit.folded).map([.mg, .ug, .iu].contains) == true
        }
    }

    /// "Омега-3 у капсулах" names the product. It would be read as "in one capsule" and hide "на 2 капсули" below it.
    private static func withoutPlural(_ words: [Substring]) -> [Substring] {
        let plurals: Set = ["капсулах", "таблетках", "kapsulkach", "tabletkach", "capsules", "tablets", "softgels"]
        guard let index = words.indices.dropFirst().first(where: { index in
            plurals.contains(folded(words[index])) && ["у", "в", "w", "in"].contains(folded(words[index - 1]))
        }) else { return words }
        return Array(words[..<(index - 1)] + words[(index + 1)...])
    }

    private static let headings: Set = ["склад", "sklad", "skladniki", "ingredients", "інгредієнти", "состав"]

    private static func withoutHeading(_ words: [Substring]) -> [Substring] {
        words.first.map { headings.contains(folded($0)) } == true ? Array(words.dropFirst()) : words
    }

    private static func folded(_ word: Substring) -> String {
        TextNormalizer.foldLatin(TextNormalizer.normalize(word.filter { $0.isLetter || $0.isNumber }))
    }
}

extension RecognizedImage {
    /// The same picture with other words in its lines. Lines that lose all of them are gone.
    fileprivate func rewording(_ change: ([Substring]) -> [Substring]) -> RecognizedImage {
        var copy = self
        copy.lines = lines.compactMap { line in
            let words = line.text.split(separator: " "), kept = change(words)
            guard kept.count < words.count else { return line }
            var reworded = line
            reworded.text = kept.joined(separator: " ")
            return kept.isEmpty ? nil : reworded
        }
        return copy
    }
}
