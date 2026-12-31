import Foundation

/// Lines of a screenshot that are about the person or the phone and not about food: delivery address, phone number,
/// e-mail, the name next to them, the clock and battery at the top. They are left out before anything is sent, and the
/// person can still add or remove single lines.
public enum PersonalLines {
    public static func find(in lines: [String]) -> Set<Int> {
        var found = Set(lines.indices.filter { isPersonal(lines[$0]) || isStatusBar(lines[$0]) })
        for index in lines.indices where !found.contains(index) && isName(lines[index]) {
            let before = index > 0 ? lines[index - 1] : "", after = index + 1 < lines.count ? lines[index + 1] : ""
            // "Іван Петренко" above a phone number or below "Отримувач". Elsewhere two words are more likely a dish.
            if isPhone(before) || isPhone(after) || names(aPerson: before) { found.insert(index) }
        }
        return found
    }

    private static func isPersonal(_ line: String) -> Bool { isPhone(line) || isMail(line) || isAddress(line) || names(aPerson: line) }

    /// "+380 67 123 45 67", "(067) 123-45-67". A barcode has no plus and does not begin with a single zero.
    private static func isPhone(_ line: String) -> Bool {
        line.matches(of: /(?:^|[^\d])(\+|\(?0)[\d\s()\-]{8,}\d/).contains { match in
            let digits = match.0.filter(\.isNumber)
            return (10...13).contains(digits.count) && (match.1 == "+" || digits.count == 10)
        }
    }

    private static func isMail(_ line: String) -> Bool { line.contains(/[\p{L}\d._%+\-]+@[\p{L}\d.\-]+\.\p{L}{2,}/) }

    /// A word for a street or a flat together with a number.
    private static func isAddress(_ line: String) -> Bool {
        guard line.contains(where: \.isNumber) else { return false }
        return line.contains(
            /(?:^|[^\p{L}])(?:вул|вулиця|вулиці|просп|проспект|проспекті|пр-т|бульв|бульвар|бул|пров|провулок|шосе|набережна|квартира|кв|під['’ʼ]їзд|поверх|буд|будинок|street|st|avenue|ave|road|rd|flat|apt|apartment|floor|ul|ulica|aleja|al|mieszkanie)(?!\p{L})/
                .ignoresCase()
        )
    }

    private static func names(aPerson line: String) -> Bool {
        line.contains(
            /^\s*(?:отримувач|одержувач|клієнт|доставити|доставка (?:на|до|за)|адреса|recipient|customer|deliver to|delivery address|address|odbiorca|adres|dostawa do)(?!\p{L})/
                .ignoresCase()
        )
    }

    /// "9:41", "87%", "LTE", "5G".
    private static func isStatusBar(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).contains(/^(?:\d{1,2}:\d{2}|\d{1,3}\s?%|LTE|[345]G\+?|Wi-?Fi)(?:\s+(?:\d{1,3}\s?%?|LTE|[345]G\+?))*$/)
    }

    /// Two or three capitalised words and nothing else.
    private static func isName(_ line: String) -> Bool {
        let words = line.split(separator: " ")
        return (2...3).contains(words.count) && words.allSatisfy { $0.first?.isUppercase == true && $0.allSatisfy { $0.isLetter || "'’ʼ-.".contains($0) } }
    }
}

extension FoodAnalysisRequest.Input {
    /// The lines that were not left out, or `nil` when none is left.
    public init?(_ recognized: RecognizedImage, without leftOut: Set<Int>) {
        let kept = recognized.lines.indices.filter { !leftOut.contains($0) }.map { recognized.lines[$0].text }
        guard kept.contains(where: { line in line.contains { !$0.isWhitespace } }) else { return nil }
        self.init(id: recognized.id, content: .text(kept.joined(separator: "\n")))
    }
}
