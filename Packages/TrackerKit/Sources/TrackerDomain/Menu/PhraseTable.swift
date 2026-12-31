/// Words in a row that tolerate inflection: "курк*" matches any ending, "рис" only that form, and
/// "соєв* соус*" two words in a row.
///
/// Exact forms matter for short stems. "сир" (cheese), "сироп" (syrup) and "сирий" (raw) share three
/// letters, so fuzzy matching would put cheese into places it is not.
struct WordPattern: Sendable {
    private struct Part: Sendable {
        let text: String
        let isPrefix: Bool
    }

    private let parts: [Part]
    var wordCount: Int { parts.count }
    let letterCount: Int
    let firstLetter: Character?

    init(_ pattern: String) {
        parts = pattern.split(separator: " ").map { part in
            part.hasSuffix("*") ? Part(text: String(part.dropLast()), isPrefix: true)
                : Part(text: String(part), isPrefix: false)
        }
        letterCount = parts.reduce(0) { $0 + $1.text.count }
        firstLetter = parts.first?.text.first
    }

    func matches(_ words: [String], at start: Int) -> Bool {
        guard start + parts.count <= words.count else { return false }
        return parts.indices.allSatisfy { offset in
            let word = words[start + offset], part = parts[offset]
            return part.isPrefix ? word.hasPrefix(part.text) : word == part.text
        }
    }
}

/// Finds phrases in text. The longest phrase wins and every word is used once, so "кокосове молоко"
/// is never also read as "молоко".
struct PhraseTable<Value: Sendable>: Sendable {
    struct Match: Sendable {
        let value: Value
        let words: Range<Int>
    }

    /// Longest first, by first letter. A menu has hundreds of words and the tables hundreds of phrases.
    private let entries: [Character: [(pattern: WordPattern, value: Value)]]

    /// Each row lists its patterns separated by commas.
    init(_ rows: [(patterns: String, value: Value)]) {
        let all: [(pattern: WordPattern, value: Value)] = rows.flatMap { row in
            row.patterns.split(separator: ",").map { (WordPattern(String($0)), row.value) }
        }
        entries = Dictionary(grouping: all) { $0.pattern.firstLetter ?? " " }.mapValues { group in
            group.sorted {
                ($0.pattern.wordCount, $0.pattern.letterCount) > ($1.pattern.wordCount, $1.pattern.letterCount)
            }
        }
    }

    func matches(in words: [String]) -> [Match] {
        var found: [Match] = []
        var index = 0
        while index < words.count {
            let candidates = words[index].first.flatMap { entries[$0] } ?? []
            if let entry = candidates.first(where: { $0.pattern.matches(words, at: index) }) {
                found.append(Match(value: entry.value, words: index..<index + entry.pattern.wordCount))
                index += entry.pattern.wordCount
            } else {
                index += 1
            }
        }
        return found
    }

    func contains(_ words: [String]) -> Bool { !matches(in: words).isEmpty }

    /// Words no phrase covers.
    func uncovered(_ words: [String]) -> [String] {
        let covered = matches(in: words).reduce(into: Set<Int>()) { $0.formUnion($1.words) }
        return words.indices.filter { !covered.contains($0) }.map { words[$0] }
    }

    /// True when the text is made of these phrases and nothing else.
    func coversAll(_ words: [String]) -> Bool { !words.isEmpty && uncovered(words).isEmpty }
}
