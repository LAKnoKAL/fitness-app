import Foundation

/// Shared text clean-up for Ukrainian, English and Polish input, typed or read from a picture.
public enum TextNormalizer {
    /// Lowercases and unifies apostrophes, spaces, dashes and mixed-script look-alikes.
    public static func normalize(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text.precomposedStringWithCanonicalMapping.lowercased() {
            switch character {
            case "\u{2019}", "\u{02BC}", "\u{2018}", "\u{0060}", "\u{00B4}": result.append("'")
            case "\u{00A0}", "\u{202F}", "\u{2009}", "\t": result.append(" ")
            case "\u{2013}", "\u{2014}", "\u{2212}", "\u{2010}", "\u{2011}": result.append("-")
            case "\u{00AD}", "\u{200B}": continue
            // Vitamin names are often printed as B₁₂.
            case "\u{2080}"..."\u{2089}": result.append(subscriptDigit(character))
            default: result.append(character)
            }
        }
        return result
    }

    /// Words and numbers. "5,2" and "1/2" stay whole; punctuation is dropped.
    public static func words(_ text: String) -> [String] {
        let characters = Array(normalize(text))
        var words: [String] = []
        var current = ""
        for (index, character) in characters.enumerated() {
            let previous = index > 0 ? characters[index - 1] : " "
            let next = index + 1 < characters.count ? characters[index + 1] : " "
            let joinsDigits = ".,/".contains(character) && previous.isNumber && next.isNumber
            let joinsLetters = "'-".contains(character) && previous.isLetter && next.isLetter
            if character.isLetter || character.isNumber || joinsDigits || joinsLetters {
                // "200г" becomes two words.
                if let last = current.last, last.isNumber != character.isNumber, last.isLetter || character.isLetter {
                    words.append(unifyScript(current))
                    current = ""
                }
                current.append(character)
            } else if !current.isEmpty {
                words.append(unifyScript(current))
                current = ""
            }
        }
        if !current.isEmpty { words.append(unifyScript(current)) }
        return words
    }

    private static func subscriptDigit(_ character: Character) -> Character {
        character.wholeNumberValue.map { Character(String($0)) } ?? character
    }

    private static let polishLetters: [Character: Character] = [
        "ą": "a", "ć": "c", "ę": "e", "ł": "l", "ń": "n", "ó": "o", "ś": "s", "ź": "z", "ż": "z",
    ]

    /// Drops Latin diacritics, so "łyżka", "lyzka" and a misread "łyzka" or "wẹglowodany" compare equal. Cyrillic keeps
    /// its "й" and "ї". Expects normalised text.
    static func foldLatin(_ word: String) -> String {
        guard word.unicodeScalars.contains(where: { isAccentedLatin($0) }) else { return word }
        return word.map { character in
            if let plain = polishLetters[character] { return String(plain) }
            let isAccented = character.unicodeScalars.contains(where: isAccentedLatin)
            return isAccented ? String(character).folding(options: .diacriticInsensitive, locale: nil) : String(character)
        }.joined()
    }

    private static func isAccentedLatin(_ scalar: Unicode.Scalar) -> Bool {
        (0x00C0...0x024F).contains(scalar.value) || (0x1E00...0x1EFF).contains(scalar.value)
    }

    private static let latinToCyrillic: [Character: Character] = [
        "a": "а", "e": "е", "o": "о", "p": "р", "c": "с", "x": "х", "i": "і", "y": "у", "k": "к", "m": "м", "t": "т",
        "h": "н", "b": "в",
    ]
    private static let cyrillicToLatin: [Character: Character] = [
        "а": "a", "е": "e", "о": "o", "р": "p", "с": "c", "х": "x", "і": "i", "у": "y", "к": "k", "м": "m", "т": "t",
    ]

    /// Text recognition mixes look-alike letters inside one word. The majority script wins.
    static func unifyScript(_ word: String) -> String {
        var cyrillic = 0, latin = 0
        for scalar in word.unicodeScalars {
            if (0x0400...0x04FF).contains(scalar.value) { cyrillic += 1 }
            if (0x61...0x7A).contains(scalar.value) { latin += 1 }
        }
        guard cyrillic > 0, latin > 0 else { return word }
        let table = cyrillic >= latin ? latinToCyrillic : cyrillicToLatin
        return String(word.map { table[$0] ?? $0 })
    }
}

/// Finds numbers in free text without losing precision.
public struct ScannedNumber: Sendable, Hashable {
    public let value: Rational
    /// Range in the character array of the normalised text.
    public let range: Range<Int>
}

public enum NumberScanner {
    private static let vulgar: [Character: Rational] = [
        "½": Rational(1, 2), "⅓": Rational(1, 3), "⅔": Rational(2, 3), "¼": Rational(1, 4), "¾": Rational(3, 4),
        "⅕": Rational(1, 5), "⅛": Rational(1, 8),
    ]

    /// Numbers in order. `text` should already be normalised.
    ///
    /// A comma or dot is always a decimal separator here, so "1,250" is 1.25: only a caller that knows the unit
    /// can tell a thousand from a weighed 1,250 kg. "1 250" is a thousand when the groups have three digits.
    public static func scan(_ text: String) -> [ScannedNumber] { scan(Array(text)) }

    static func scan(_ characters: [Character]) -> [ScannedNumber] {
        var found: [ScannedNumber] = []
        var index = 0
        while index < characters.count {
            if let value = vulgar[characters[index]] {
                // "1½" is one and a half.
                if let last = found.last, last.range.upperBound == index, last.value.isWhole {
                    found[found.count - 1] = ScannedNumber(value: last.value + value, range: last.range.lowerBound..<index + 1)
                } else {
                    found.append(ScannedNumber(value: value, range: index..<index + 1))
                }
                index += 1
                continue
            }
            guard isDigit(characters[index]) else {
                index += 1
                continue
            }
            let start = index
            var digits = ""
            while index < characters.count, isDigit(characters[index]) {
                digits.append(characters[index])
                index += 1
            }
            // Thousands written with spaces: 1 250. Only full groups of three, and only after 1-3 digits.
            if digits.count <= 3 {
                while index + 3 < characters.count, characters[index] == " ",
                      characters[(index + 1)...(index + 3)].allSatisfy(isDigit),
                      index + 4 >= characters.count || !isDigit(characters[index + 4]), !digits.hasPrefix("0") {
                    digits += String(characters[(index + 1)...(index + 3)])
                    index += 4
                }
            }
            var value = Rational(canonical: digits) ?? 0
            if index + 1 < characters.count, characters[index] == "/", isDigit(characters[index + 1]) {
                var cursor = index + 1
                var denominator = ""
                while cursor < characters.count, isDigit(characters[cursor]) {
                    denominator.append(characters[cursor])
                    cursor += 1
                }
                if let bottom = Rational(canonical: denominator), let quotient = value.divided(by: bottom) {
                    value = quotient
                    index = cursor
                }
            } else if index + 1 < characters.count, characters[index] == "," || characters[index] == ".",
                      isDigit(characters[index + 1]) {
                var cursor = index + 1
                var fraction = ""
                while cursor < characters.count, isDigit(characters[cursor]) {
                    fraction.append(characters[cursor])
                    cursor += 1
                }
                // 12.05.2026 is a date, not a number with a fraction.
                let separator = characters[index]
                let continues = cursor + 1 < characters.count && characters[cursor] == separator
                    && isDigit(characters[cursor + 1])
                let isContinuation = start >= 2 && characters[start - 1] == separator && isDigit(characters[start - 2])
                if !continues, !isContinuation, let decimal = Rational(canonical: digits + "." + fraction) {
                    value = decimal
                    index = cursor
                }
            }
            found.append(ScannedNumber(value: value, range: start..<index))
        }
        return found
    }

    private static func isDigit(_ character: Character) -> Bool { ("0"..."9").contains(character) }
}
