import Foundation

/// Text that may name the product, with the reason to believe it.
struct LabelTitle: Sendable, Hashable {
    let evidence: LabelEvidence
    /// Height of the letters compared with the ordinary text in the picture.
    let prominence: Double
    /// Printed right before the ingredients, where the legal name stands.
    let isLegalName: Bool
    /// Words with a meaning, as stems.
    let stems: [String]
    /// Contains the word for an ordinary food.
    let namesFood: Bool
    let isBrand: Bool

    var isLarge: Bool { prominence > 1.3 }
}

/// Collects candidates for the product name and the brand. The person picks or edits: nothing on a label says which
/// line is the name.
struct LabelTitleReader {
    private(set) var titles: [LabelTitle] = []

    init(_ scanner: LabelScanner, usedLines: Set<Int>) {
        let layout = scanner.layout, passages = scanner.passages
        let heights = layout.lines.map(\.box.height).sorted()
        let ordinary = heights.isEmpty ? 1 : heights[heights.count / 2]
        let isLoose = { (line: Int) in
            !usedLines.contains(line) && layout.lines[line].tokens.indices.allSatisfy { passages.topic(line, $0) == .none }
        }

        for block in layout.blocks {
            var group: [Int] = []
            for line in block + [-1] {
                let fits = line >= 0 && isLoose(line) && Self.isText(layout.lines[line])
                if fits, let last = group.last, group.count < 3,
                   abs(layout.lines[line].box.height / layout.lines[last].box.height - 1) < 0.15 {
                    group.append(line)
                    continue
                }
                if !group.isEmpty {
                    let height = group.map { layout.lines[$0].box.height }.max() ?? ordinary
                    let text = group.map { layout.lines[$0].text.source }.joined(separator: " ")
                    add(text, layout.imageID, prominence: height / ordinary, isLegalName: false)
                }
                group = fits ? [line] : []
            }
        }
        for (passage, next) in zip(passages.all, passages.all.dropFirst())
        where passage.topic == .none && next.topic == .ingredients && passage.block == next.block {
            if passage.parts.count <= 3, usedLines.isDisjoint(with: passage.parts.map(\.line)) {
                add(scanner.text(of: passage), layout.imageID, prominence: 1, isLegalName: true)
            }
        }
        for line in layout.lines { addTrademark(line, layout.imageID) }
        titles.sort { ($0.prominence, $0.stems.count) > ($1.prominence, $1.stems.count) }
    }

    /// ТМ «Назва»
    private mutating func addTrademark(_ line: LabelLine, _ imageID: String) {
        guard let mark = line.tokens.firstIndex(where: { $0.isWord(["тм"]) }) else { return }
        let rest = line.tokens.indices.dropFirst(mark + 1).drop { line.tokens[$0].kind == .symbol }
        let words = rest.prefix { line.tokens[$0].kind == .word }
        guard let first = words.first else { return }
        // Without quotation marks nothing tells where the name ends.
        let last = line.tokens[first - 1].kind == .symbol ? words.last ?? first : first
        let text = line.text.sourceText(first..<last + 1)
        titles.append(LabelTitle(
            evidence: LabelEvidence(imageID: imageID, text: text), prominence: 1, isLegalName: false,
            stems: Self.stems(TextNormalizer.words(text)), namesFood: false, isBrand: true
        ))
    }

    private mutating func add(_ text: String, _ imageID: String, prominence: Double, isLegalName: Bool) {
        let edges = CharacterSet.punctuationCharacters.subtracting(["\"", "»", "«", ")", "%"]).union(.whitespacesAndNewlines)
        let trimmed = text.trimmingCharacters(in: edges)
        let words = TextNormalizer.words(trimmed)
        let stems = Self.stems(words)
        // "Kcal" and "serving" are leftovers of a table.
        let isName = words.contains { word in
            let tokens = TokenizedText(word).tokens
            return word.count >= 3 && LabelLexicon.unit(word) == nil && LabelLexicon.measure(tokens, at: 0) == nil
        }
        guard !stems.isEmpty, isName, words.count <= 12 else { return }
        titles.removeAll { $0.evidence.text == trimmed && !$0.isLegalName }
        let namesFood = Self.namesFood(words, stems)
        // A short line without any food in it is more likely a brand.
        let isMarked = trimmed.contains("®") || trimmed.contains("™") || words.first == "тм"
        let isShort = stems.count <= 2 && words.count == stems.count
        titles.append(LabelTitle(
            evidence: LabelEvidence(imageID: imageID, text: trimmed), prominence: prominence, isLegalName: isLegalName,
            stems: stems, namesFood: namesFood, isBrand: !isLegalName && (isMarked || (isShort && !namesFood))
        ))
    }

    /// Letters rather than digits, dates and addresses.
    private static func isText(_ line: LabelLine) -> Bool {
        let source = line.text.source.lowercased()
        guard !["www.", "http", "@", ".com", ".pl", ".ua"].contains(where: source.contains) else { return false }
        let letters = source.filter(\.isLetter).count
        return letters >= 3 && letters > source.filter(\.isNumber).count * 2
    }

    /// Stems of the words that say something about the product.
    static func stems(_ words: [String]) -> [String] {
        words.filter { word in
            word.count >= 3 && word.contains(where: \.isLetter) && !FoodWords.function.contains(TextNormalizer.foldLatin(word))
        }.map(NameMatcher.stem)
    }

    // MARK: Brand or name

    private static let foodStems = Set(ReferenceFoods.all.flatMap(\.searchNames).flatMap { stems(TextNormalizer.words($0)) })

    private static func namesFood(_ words: [String], _ stems: [String]) -> Bool {
        !foodStems.isDisjoint(with: stems) || words.contains { word in
            let folded = TextNormalizer.foldLatin(word), tokens = TokenizedText(word).tokens
            return LabelDairyReader.isMilk(folded) || ["prote", "проте", "білк"].contains(where: folded.hasPrefix)
                || LabelLexicon.name(tokens, at: 0) != nil || LabelLexicon.measure(tokens, at: 0) != nil
        }
    }
}
