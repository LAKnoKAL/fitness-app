/// A word, number or symbol that remembers where it stood in the original text.
struct TextToken: Sendable, Hashable {
    enum Kind: Sendable, Hashable { case word, number, symbol }

    let kind: Kind
    /// Normalised: lowercase, one script per word. Numbers keep their digits and separators.
    let text: String
    /// `text` without Polish diacritics, for comparing with lexicons.
    let folded: String
    /// Set for numbers only.
    let value: Rational?
    /// Position in the normalised characters. Tokens without a gap between them touch.
    let span: Range<Int>
    let isCapitalized: Bool

    func isWord(_ words: Set<String>) -> Bool { kind == .word && (words.contains(text) || words.contains(folded)) }
    func isSymbol(_ symbols: Set<String>) -> Bool { kind == .symbol && symbols.contains(text) }
}

/// Text cut into tokens. "200г" is a number and a word, "B12" and "омега-3" are single words, because the
/// digits there belong to a name.
struct TokenizedText: Sendable {
    let source: String
    let tokens: [TextToken]
    /// Index in `source` of every normalised character.
    private let origin: [String.Index]

    init(_ source: String) {
        self.source = source
        var characters: [Character] = []
        var origin: [String.Index] = []
        for index in source.indices {
            for character in TextNormalizer.normalize(String(source[index])) {
                characters.append(character)
                origin.append(index)
            }
        }
        self.origin = origin

        let words = Self.wordSpans(in: characters)
        var withoutNames = characters
        for span in words where characters[span].contains(where: Self.isDigit) {
            for index in span { withoutNames[index] = "_" }
        }
        let numbers = NumberScanner.scan(withoutNames)

        var tokens: [TextToken] = []
        func append(_ kind: TextToken.Kind, _ span: Range<Int>, value: Rational? = nil) {
            let raw = String(characters[span])
            let text = kind == .word ? TextNormalizer.unifyScript(raw) : raw
            tokens.append(TextToken(
                kind: kind, text: text, folded: TextNormalizer.foldLatin(text), value: value, span: span,
                isCapitalized: source[origin[span.lowerBound]].isUppercase
            ))
        }
        var word = 0, number = 0, index = 0
        while index < characters.count {
            if word < words.count, words[word].lowerBound == index {
                append(.word, words[word])
                index = words[word].upperBound
                word += 1
            } else if number < numbers.count, numbers[number].range.lowerBound == index {
                append(.number, numbers[number].range, value: numbers[number].value)
                index = numbers[number].range.upperBound
                number += 1
            } else {
                if characters[index].isNewline || !characters[index].isWhitespace { append(.symbol, index..<index + 1) }
                index += 1
            }
        }
        self.tokens = tokens
    }

    /// Length of the normalised text that `TextToken.span` refers to.
    var length: Int { origin.count }

    /// The part of the original text the tokens were read from.
    func sourceRange(_ range: Range<Int>) -> Range<String.Index> {
        let first = tokens[range.lowerBound].span.lowerBound, last = tokens[range.upperBound - 1].span.upperBound - 1
        return origin[first]..<source.index(after: origin[last])
    }

    func sourceText(_ range: Range<Int>) -> String { String(source[sourceRange(range)]) }

    /// True when nothing, not even a space, separates the token from the one before it.
    func touchesPrevious(_ index: Int) -> Bool {
        index > 0 && index < tokens.count && tokens[index - 1].span.upperBound == tokens[index].span.lowerBound
    }

    // MARK: Words

    private static func isDigit(_ character: Character) -> Bool { ("0"..."9").contains(character) }

    /// Names whose hyphenated number is not an amount.
    private static let numberedNames: Set<String> = ["омега", "omega", "mk", "мк"]

    private static func wordSpans(in characters: [Character]) -> [Range<Int>] {
        var spans: [Range<Int>] = []
        var index = 0
        while index < characters.count {
            guard characters[index].isLetter else {
                index += 1
                continue
            }
            let start = index
            while index < characters.count {
                let joins = "'-".contains(characters[index]) && index + 1 < characters.count
                    && characters[index + 1].isLetter
                guard characters[index].isLetter || joins else { break }
                index += 1
            }
            index = numberedNameEnd(characters, word: start..<index) ?? index
            spans.append(start..<index)
        }
        return spans
    }

    /// End of a name such as B12, D3 or omega-3, or `nil` when the digits after the word are an ordinary number.
    private static func numberedNameEnd(_ characters: [Character], word: Range<Int>) -> Int? {
        let text = String(characters[word])
        // "x2" means "times two" and "о8" is "at eight" typed without a space.
        let isSingleLetter = word.count == 1 && !["x", "х", "o", "о"].contains(text)
        guard isSingleLetter || numberedNames.contains(text) else { return nil }
        if word.lowerBound > 0, isDigit(characters[word.lowerBound - 1]) { return nil }
        var index = word.upperBound
        if !isSingleLetter, index < characters.count, characters[index] == "-" { index += 1 }
        let digits = index
        while index < characters.count, isDigit(characters[index]) { index += 1 }
        guard index > digits, index - digits <= 3 else { return nil }
        if index < characters.count {
            if characters[index].isLetter { return nil }
            if ".,/".contains(characters[index]), index + 1 < characters.count, isDigit(characters[index + 1]) {
                return nil
            }
        }
        return index
    }
}
