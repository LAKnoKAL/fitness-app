/// Everything read from one picture, before pictures are put together.
struct LabelPage: Sendable {
    let imageID: String
    let barcodes: [String]
    let panels: [PrintedPanel]
    let unreadable: [UnreadableField]
    let withoutValue: [NutrientMention]
    let claims: [LabelField: [LabelClaim]]
    let calibrations: [SpoonCalibration]
    let dairy: DairyStatus
    let dairyEvidence: LabelEvidence?
    let titles: [LabelTitle]
    /// Stems of every word in the picture.
    let stems: Set<String>

    init(_ image: RecognizedImage) {
        let layout = LabelLayout(image)
        let scanner = LabelScanner(layout: layout, passages: LabelPassages(layout))
        let reader = LabelPanelReader(scanner)
        let checks = reader.panels.map(LabelPanelCheck.init)
        let statements = LabelStatementReader(scanner, reader)
        let dairy = LabelDairyReader(layout, scanner.passages, factLines: reader.usedLines)
        imageID = image.id
        barcodes = image.barcodes.compactMap { ProductCode.normalized($0.payload) }
        let columns = LabelColumnCheck(checks.map(\.panel))
        panels = columns.panels.filter { !$0.facts.isEmpty }
        unreadable = reader.unreadable + checks.flatMap(\.unreadable) + columns.unreadable
        withoutValue = reader.withoutValue
        claims = statements.claims
        calibrations = statements.calibrations
        self.dairy = dairy.status
        dairyEvidence = dairy.evidence
        titles = LabelTitleReader(scanner, usedLines: reader.usedLines.union(statements.usedLines)).titles
        stems = Set(LabelTitleReader.stems(image.lines.flatMap { TextNormalizer.words($0.text) }))
    }

    var hasFacts: Bool { !panels.isEmpty }
    /// What the front calls the product. A brand alone does not tell two products apart.
    var name: LabelTitle? { titles.first { !$0.isBrand } }
}

/// EAN and UPC codes. A QR code or a misread code is not a product.
enum ProductCode {
    static func normalized(_ payload: String) -> String? {
        let digits = payload.filter(\.isASCII).compactMap(\.wholeNumberValue)
        guard digits.count == payload.count, [8, 12, 13, 14].contains(digits.count) else { return nil }
        // The check digit makes the weighted sum a multiple of ten. Weights alternate 3, 1 from the right.
        let sum = digits.dropLast().reversed().enumerated().reduce(0) { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 3 : 1) }
        guard let last = digits.last, (sum + last).isMultiple(of: 10) else { return nil }
        // UPC-A is EAN-13 without the leading zero.
        return digits.count == 12 ? "0" + payload : payload
    }
}

/// Decides which pictures show the same physical product.
struct LabelGrouping {
    typealias Group = (pages: [Int], evidence: LabelReading.Grouping)

    private let pages: [LabelPage]
    private(set) var groups: [Group]

    init(_ pages: [LabelPage]) {
        self.pages = pages
        groups = pages.indices.map { ([$0], .single) }
        joinByBarcode()
        joinByText()
        joinFrontsAndBacks()
    }

    private mutating func unite(_ a: Int, _ b: Int, _ evidence: LabelReading.Grouping) {
        guard let first = groups.firstIndex(where: { $0.pages.contains(a) }),
              let second = groups.firstIndex(where: { $0.pages.contains(b) }), first != second else { return }
        let kept = min(first, second), removed = max(first, second)
        groups[kept].pages = (groups[kept].pages + groups[removed].pages).sorted()
        // The weakest link decides how sure the whole group is.
        let reasons = [groups[kept].evidence, groups[removed].evidence, evidence]
        groups[kept].evidence = [.complementary, .sharedText, .barcode].first(where: reasons.contains) ?? evidence
        groups.remove(at: removed)
    }

    private mutating func joinByBarcode() {
        for a in pages.indices {
            let codes = Set(pages[a].barcodes)
            for b in pages.indices.dropFirst(a + 1) where !codes.isDisjoint(with: pages[b].barcodes) { unite(a, b, .barcode) }
        }
    }

    // MARK: The same words or facts

    private mutating func joinByText() {
        for a in pages.indices {
            for b in pages.indices.dropFirst(a + 1) where haveSameFacts(a, b) && !contradict([a], [b]) {
                unite(a, b, .sharedText)
            }
        }
        for front in pages.indices where !pages[front].hasFacts {
            guard let name = pages[front].name, name.stems.count > 1 else { continue }
            let matching = groups.filter { group in
                !group.pages.contains(front) && !contradict([front], group.pages)
                    && group.pages.contains { page in pages[page].hasFacts && contains(name.stems, in: pages[page]) }
            }
            // Two flavours can share every word of the name. Then it is a question.
            if matching.count == 1 { unite(front, matching[0].pages[0], .sharedText) }
        }
    }

    private func contains(_ stems: [String], in page: LabelPage) -> Bool {
        stems.allSatisfy { stem in page.stems.contains(stem) || page.stems.contains { NameMatcher.similarity(stem, $0) >= 0.85 } }
    }

    private func haveSameFacts(_ a: Int, _ b: Int) -> Bool {
        pages[a].panels.contains { first in
            pages[b].panels.contains { second in
                guard first.basis != nil, first.basis == second.basis, first.state == second.state else { return false }
                var equal = 0
                for fact in first.facts.map(\.fact) {
                    guard let other = second.facts.first(where: { $0.states(fact.nutrient, fact.unit) }) else { continue }
                    if other.fact.value != fact.value { return false }
                    equal += 1
                }
                return equal >= 4
            }
        }
    }

    // MARK: One front and one back

    private mutating func joinFrontsAndBacks() {
        if groups.count == 2 {
            if isFrontAndBack(groups[0].pages, groups[1].pages) { unite(groups[0].pages[0], groups[1].pages[0], .complementary) }
            return
        }
        // Several packs are recognised only when the pictures come in strict pairs.
        guard groups.count == pages.count, groups.count.isMultiple(of: 2), !groups.isEmpty else { return }
        let pairs = stride(from: 0, to: pages.count, by: 2).map { ($0, $0 + 1) }
        guard pairs.allSatisfy({ isFrontAndBack([$0.0], [$0.1]) }) else { return }
        for (first, second) in pairs { unite(first, second, .complementary) }
    }

    private func isFrontAndBack(_ a: [Int], _ b: [Int]) -> Bool {
        let hasFacts = { (group: [Int]) in group.contains { pages[$0].hasFacts } }
        return hasFacts(a) != hasFacts(b) && !contradict(a, b) && !haveDifferentNames(a, b)
    }

    private func contradict(_ a: [Int], _ b: [Int]) -> Bool {
        let codes = { (group: [Int]) in Set(group.flatMap { pages[$0].barcodes }) }
        if !codes(a).isEmpty, !codes(b).isEmpty, codes(a).isDisjoint(with: codes(b)) { return true }
        return [LabelField.netWeight, .netVolume].contains { field in
            let content = { (group: [Int]) in Set(group.flatMap { pages[$0].claims[field] ?? [] }.map(\.value)) }
            return !content(a).isEmpty && !content(b).isEmpty && content(a).isDisjoint(with: content(b))
        }
    }

    /// The facts belong to another product when their picture names a food and never mentions the one on the front. In another
    /// alphabet that proves nothing.
    private func haveDifferentNames(_ a: [Int], _ b: [Int]) -> Bool {
        let (front, back) = a.contains { pages[$0].hasFacts } ? (b, a) : (a, b)
        let wanted = front.compactMap { pages[$0].name }.flatMap(\.stems)
        let named = back.flatMap { pages[$0].titles }.filter { $0.isLegalName || $0.isLarge || $0.namesFood }.flatMap(\.stems)
        let mentioned = back.flatMap { pages[$0].stems }
        let isCyrillic = { (stem: String) in stem.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) } }
        guard let first = wanted.first, named.contains(where: { isCyrillic($0) == isCyrillic(first) }) else { return false }
        return !wanted.contains { stem in mentioned.contains { NameMatcher.similarity(stem, $0) >= 0.85 } }
    }
}
