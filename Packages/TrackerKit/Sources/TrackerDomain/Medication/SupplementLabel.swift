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
        guard let reading = read(images) ?? read(images.map { $0.rewording(Self.withoutHeading) }) else { return nil }
        self.reading = reading
        name = Self.name(printedIn: images, reading.names.map(\.text))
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
    /// The serving stays zero, which the form asks about, unless the label counts in the same thing. A nutrient whose
    /// value could not be read, or differs between two pictures, is listed without an amount: left out, it would look
    /// as if the label did not name it.
    public func ingredients(countedIn unit: DoseUnit) -> IngredientPanel {
        func rank(_ panel: NutritionPanel) -> (Int, Int) {
            (Self.serving(panel.basis, in: unit).isPositive ? 1 : 0, panel.facts.count)
        }
        let printed = reading.panels.max { rank($0) < rank($1) }
        var panel = IngredientPanel(servingUnits: Self.serving(printed?.basis, in: unit), facts: printed?.facts ?? [])
        let unread = reading.unreadable.map { (field: $0.field, text: $0.evidence.text) }
            + reading.conflicts.map { (field: $0.field, text: $0.claims.map(\.evidence.text).joined(separator: " / ")) }
        for (field, text) in unread {
            guard case .nutrient(let nutrient, let basis) = field, basis == nil || printed == nil || basis == printed?.basis,
                  !panel.lines.contains(where: { $0.nutrient == nutrient }) else { continue }
            panel.lines.append(.unstated(nutrient, visibleText: text))
        }
        return panel
    }

    private static func serving(_ basis: Measure?, in unit: DoseUnit) -> Rational {
        switch (basis?.unit, unit) {
        case (.piece, .tablet), (.piece, .capsule), (.piece, .softgel), (.piece, .sachet), (.piece, .other),
             (.milliliter, .milliliter), (.scoop, .scoop): basis?.amount ?? 0
        default: 0
        }
    }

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
    /// the table. In a photo the title is the larger print.
    private static func name(printedIn images: [RecognizedImage], _ names: [String]) -> String? {
        let lines = images.flatMap { image in
            let heights = image.lines.map(\.box.height).sorted()
            return image.lines.map { (text: $0.text, size: $0.box.height / heights[heights.count / 2]) }
        }
        let name = names.first { !isDirection($0) }
        let size = lines.filter { name?.contains($0.text) == true }.map(\.size).max() ?? 0
        let title = lines.filter { $0.size > max(size, 1.3) && namesNutrient($0.text) }.max { $0.size < $1.size }
        return title?.text ?? name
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

    private static func withoutHeading(_ words: [Substring]) -> [Substring] {
        let headings: Set = ["склад", "sklad", "skladniki", "ingredients", "інгредієнти", "состав"]
        return words.first.map { headings.contains(folded($0)) } == true ? Array(words.dropFirst()) : words
    }

    private static func folded(_ word: Substring) -> String {
        TextNormalizer.foldLatin(TextNormalizer.normalize(word.filter { $0.isLetter || $0.isNumber }))
    }
}

extension RecognizedImage {
    /// The same picture with other words in its lines. Lines that lose all of them are gone.
    fileprivate func rewording(_ change: ([Substring]) -> [Substring]) -> RecognizedImage {
        RecognizedImage(id: id, lines: lines.compactMap { line in
            let words = line.text.split(separator: " "), kept = change(words)
            guard kept.count < words.count else { return line }
            return kept.isEmpty ? nil : RecognizedLine(text: kept.joined(separator: " "), confidence: line.confidence, box: line.box)
        }, barcodes: barcodes)
    }
}
