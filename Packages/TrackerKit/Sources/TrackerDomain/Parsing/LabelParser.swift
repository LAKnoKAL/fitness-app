/// Reads nutrition facts and packaging statements from recognised label text.
///
/// Everything it returns is evidence for a person to confirm. Values that look misread are reported and never
/// corrected, columns are never mixed, and a net weight is never an eaten amount.
public enum LabelParser {
    /// One reading per physical product. Pictures of the same pack are joined when a barcode, the printed text or a clear
    /// front and back say so. Pass `areSameProduct` when the person said it.
    public static func read(_ images: [RecognizedImage], areSameProduct: Bool = false) -> [LabelReading] {
        let pages = images.map(LabelPage.init)
        guard !areSameProduct || pages.count < 2 else { return [LabelMerger(pages, .statedByCaller).reading] }
        return LabelGrouping(pages).groups.map { group in LabelMerger(group.pages.map { pages[$0] }, group.evidence).reading }
    }
}

/// Puts the pictures of one product together and reports where they disagree.
struct LabelMerger {
    private(set) var reading: LabelReading
    private let pages: [LabelPage]

    init(_ pages: [LabelPage], _ grouping: LabelReading.Grouping) {
        self.pages = pages
        reading = LabelReading(
            imageIDs: pages.map(\.imageID), grouping: grouping, names: [], brands: [], barcodes: [], packaging: .none,
            calibrations: [], dairy: .unknown, dairyEvidence: nil, panels: [], unreadable: [], conflicts: [], evidence: [:]
        )
        mergeTitles()
        mergeBarcodes()
        mergePackaging()
        mergePanels()
        mergeDairy()
        for calibration in pages.flatMap(\.calibrations) where !reading.calibrations.contains(calibration) {
            reading.calibrations.append(calibration)
        }
    }

    private mutating func mergeTitles() {
        let titles = pages.flatMap(\.titles).sorted { a, b in
            a.isLegalName == b.isLegalName ? a.prominence > b.prominence : b.isLegalName
        }
        func candidates(_ isWanted: (LabelTitle) -> Bool) -> [LabelEvidence] {
            var found: [LabelTitle] = []
            for title in titles where isWanted(title) && !found.contains(where: { $0.stems == title.stems }) { found.append(title) }
            return found.prefix(5).map(\.evidence)
        }
        reading.brands = candidates(\.isBrand)
        // "Snickers" looks like a brand. When all other words are printed much smaller, it may as well be the name.
        let largest = titles.filter { !$0.isBrand }.map(\.prominence).max() ?? 0
        reading.names = candidates { !$0.isBrand || $0.prominence > largest * 1.5 }
    }

    private mutating func mergeBarcodes() {
        for code in pages.flatMap(\.barcodes) where !reading.barcodes.contains(code) { reading.barcodes.append(code) }
        guard reading.barcodes.count > 1 else { return }
        reading.conflicts.append(LabelConflict(field: .barcode, claims: pages.flatMap { page in
            page.barcodes.map { .init(evidence: LabelEvidence(imageID: page.imageID, text: $0)) }
        }))
    }

    // MARK: Packaging

    private mutating func mergePackaging() {
        reading.packaging.netWeight = settled(.netWeight)?.amount
        reading.packaging.netVolume = settled(.netVolume)?.amount
        reading.packaging.drainedWeight = settled(.drainedWeight)?.amount
        reading.packaging.pieces = settled(.pieces)?.amount
        reading.packaging.servings = settled(.servings)?.amount
        reading.packaging.servingSize = settled(.servingSize)
        reading.packaging.pieceWeight = settled(.pieceWeight)?.amount
    }

    /// The value every picture agrees on, or `nil` with a conflict when they do not.
    private mutating func settled(_ field: LabelField) -> Measure? {
        let all = pages.flatMap { $0.claims[field] ?? [] }
        let stated = all.filter { $0.bareHeight == nil }
        // Of the numbers that stand alone, the largest print is the net content.
        let tallest = all.compactMap(\.bareHeight).max() ?? 0
        let bare = all.filter { ($0.bareHeight ?? 0) > tallest * 0.9 }
        let isContent = field == .netWeight || field == .netVolume
        var claims = stated.isEmpty ? bare : isContent ? stated + bare : stated
        // "Porcja 2 kapsułki (1,5 g)": the weight says more.
        if field == .servingSize, claims.contains(where: \.value.unit.isWeightOrVolume) {
            claims.removeAll { !$0.value.unit.isWeightOrVolume }
        }
        guard let first = claims.first else { return nil }
        guard claims.allSatisfy({ Self.agree($0.value, first.value) }) else {
            var distinct: [LabelClaim] = []
            for claim in claims where !distinct.contains(where: { $0.value == claim.value }) { distinct.append(claim) }
            reading.conflicts.append(LabelConflict(
                field: field, claims: distinct.map { .init(value: $0.value.amount, evidence: $0.evidence) }
            ))
            return nil
        }
        // Ounces and grams of one pack differ by rounding. The shorter number is the declared one.
        let declared = claims.min { $0.value.amount.canonicalText.count < $1.value.amount.canonicalText.count } ?? first
        reading.evidence[field] = declared.evidence
        return declared.value
    }

    private static func agree(_ a: Measure, _ b: Measure) -> Bool {
        a.unit == b.unit && (a.amount - b.amount).magnitude <= max(a.amount, b.amount) * "0.01"
    }

    // MARK: Nutrition facts

    /// A column "per serving" or "per pack" means more once the size is known.
    private func resolved(_ basis: Measure?) -> Measure? {
        guard let basis else { return nil }
        switch basis.unit {
        case .serving:
            return reading.packaging.servingSize.map { Measure($0.amount * basis.amount, $0.unit) } ?? basis
        case .package:
            if let weight = reading.packaging.netWeight { return Measure(weight * basis.amount, .gram) }
            return reading.packaging.netVolume.map { Measure($0 * basis.amount, .milliliter) } ?? basis
        default:
            return basis
        }
    }

    private mutating func mergePanels() {
        struct Column: Hashable { let basis: Measure?, state: PreparationState }
        var columns: [Column] = []
        var parts: [Column: [PrintedPanel]] = [:]
        for panel in pages.flatMap(\.panels) {
            let column = Column(basis: resolved(panel.basis), state: panel.state)
            if parts[column] == nil { columns.append(column) }
            parts[column, default: []].append(panel)
        }
        for column in columns {
            guard let sources = parts[column] else { continue }
            var imageIDs: [String] = []
            for source in sources where !imageIDs.contains(source.imageID) { imageIDs.append(source.imageID) }
            let facts = merged(sources, column.basis)
            guard !facts.isEmpty else { continue }
            reading.panels.append(NutritionPanel(
                basis: column.basis, state: column.state,
                carbohydrateConvention: sources.map(\.convention).first { $0 != .unknown } ?? .unknown,
                facts: facts, imageIDs: imageIDs
            ))
        }
        // A table without a heading adds nothing when the same nutrients are known with one.
        let known = Set(reading.panels.filter { $0.basis != nil }.flatMap(\.facts).map(\.nutrient))
        reading.panels.removeAll { panel in panel.basis == nil && panel.facts.allSatisfy { known.contains($0.nutrient) } }
        mergeUnreadable()
    }

    private mutating func merged(_ sources: [PrintedPanel], _ basis: Measure?) -> [LabelFact] {
        struct Key: Hashable { let nutrient: NutrientID, unit: NutrientUnit, form: NutrientForm? }
        var order: [Key] = []
        var claims: [Key: [(fact: LabelFact, imageID: String)]] = [:]
        for source in sources {
            for fact in source.facts.map(\.fact) {
                let key = Key(nutrient: fact.nutrient, unit: fact.unit, form: fact.form)
                if claims[key] == nil { order.append(key) }
                claims[key, default: []].append((fact, source.imageID))
            }
        }
        return order.compactMap { key in
            guard let stated = claims[key], let first = stated.first else { return nil }
            let agree = stated.allSatisfy { $0.fact.value == first.fact.value && $0.fact.qualifier == first.fact.qualifier }
            if agree { return first.fact }
            var distinct: [LabelConflict.Claim] = []
            for (fact, imageID) in stated where !distinct.contains(where: { $0.value == fact.value }) {
                let evidence = LabelEvidence(imageID: imageID, text: fact.visibleText ?? "")
                distinct.append(.init(value: fact.value, unit: fact.unit, evidence: evidence))
            }
            reading.conflicts.append(LabelConflict(field: .nutrient(key.nutrient, basis: basis), claims: distinct))
            return nil
        }
    }

    /// A value that one picture shows clearly does not have to be checked in another.
    private mutating func mergeUnreadable() {
        for var field in pages.flatMap(\.unreadable) {
            guard case .nutrient(let nutrient, let printed) = field.field else { continue }
            let basis = resolved(printed)
            field.field = .nutrient(nutrient, basis: basis)
            let columns = reading.panels.filter { basis == nil || $0.basis == basis }
            let isKnown = !columns.isEmpty && columns.allSatisfy { panel in
                panel.facts.contains { $0.nutrient == nutrient && (field.unit == nil || $0.unit == field.unit) }
            }
            let isListed = reading.unreadable.contains { $0.field == field.field && $0.unit == field.unit }
            if !isKnown, !isListed { reading.unreadable.append(field) }
        }
        let known = Set(reading.panels.flatMap(\.facts).map(\.nutrient))
        for mention in pages.flatMap(\.withoutValue) where !known.contains(mention.nutrient) && !reading.withoutValue.contains(where: { $0.nutrient == mention.nutrient }) {
            reading.withoutValue.append(mention)
        }
    }

    private mutating func mergeDairy() {
        let order: [DairyStatus] = [.lactoseFree, .explicit, .possible, .notListed]
        guard let page = order.compactMap({ status in pages.first { $0.dairy == status } }).first else { return }
        reading.dairy = page.dairy
        reading.dairyEvidence = page.dairyEvidence
    }
}
