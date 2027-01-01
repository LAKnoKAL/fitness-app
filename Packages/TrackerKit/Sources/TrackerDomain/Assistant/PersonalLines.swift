import Foundation

/// Lines of a screenshot that are about the person or the phone and not about food: delivery address, phone number,
/// e-mail, the name next to them, the clock and battery at the top. They are left out before anything is sent, and the
/// person can still add or remove single lines.
public enum PersonalLines {
    public static func find(in lines: [String]) -> Set<Int> {
        var found = statusBar(of: lines).union(lines.indices.filter { isPersonal(lines[$0]) })
        /// "Іван Петренко". Elsewhere than next to a phone number or an address two words are more likely a dish, and so
        /// they are with "250 г" right below.
        func isPerson(_ index: Int) -> Bool {
            isName(lines[index]) && !(index + 1 < lines.count && startsWithAmount(lines[index + 1]))
        }
        for index in lines.indices where isPerson(index) {
            if index > 0 && isPhone(lines[index - 1]) || index + 1 < lines.count && isPhone(lines[index + 1]) { found.insert(index) }
        }
        for heading in lines.indices where isHeading(lines[heading]) {
            var next = heading + 1, hasPerson = false
            // "Адреса доставки" alone on its line: the address is what comes below, whatever the street is called.
            if announces(lines[heading]), next < lines.count, !hasAmount(lines[next]) {
                hasPerson = isName(lines[next])
                found.insert(next)
                next += 1
            }
            while next < lines.count, found.contains(next) || !hasPerson && isPerson(next) {
                hasPerson = hasPerson || isName(lines[next])
                found.insert(next)
                next += 1
            }
        }
        // "вул. Вигадана," and "12" below it.
        for index in lines.indices.dropLast() where found.contains(index) && lines[index].hasSuffix(",") {
            if startsWithNumber(lines[index + 1]), !hasAmount(lines[index + 1]) { found.insert(index + 1) }
        }
        return found
    }

    private static func isPersonal(_ line: String) -> Bool { isPhone(line) || isMail(line) || isAddress(line) || isHeading(line) }

    /// "+380 67 123 45 67", "(067) 123-45-67". A barcode has no plus and does not begin with a single zero.
    private static func isPhone(_ line: String) -> Bool {
        line.matches(of: /(?:^|[^\d])(\+|\(?0)[\d\s()\-]{8,}\d/).contains { match in
            let digits = match.0.filter(\.isNumber)
            return (10...13).contains(digits.count) && (match.1 == "+" || digits.count == 10)
        }
    }

    private static func isMail(_ line: String) -> Bool { line.contains(/[\p{L}\d._%+\-]+@[\p{L}\d.\-]+\.\p{L}{2,}/) }

    // MARK: Addresses

    /// A word for a street or a flat. The more often it stands on a menu too, the more has to be next to it: "flat" is
    /// also a coffee, "al" a way to serve pasta, and "бул" half the name of a drink.
    private static func isAddress(_ line: String) -> Bool {
        if line.contains(/(?:^|[^\p{L}])(?:вул|вулиц[яіюе]|вулицею|просп|проспект[іу]?|пр-т|бульв|пров|провулок|провулку|ulica|ulicy)(?!\p{L})/.ignoresCase())
            || line.contains(/(?:^|[^\p{L}])[Uu]l\.\s*\p{Lu}/) { return true }
        if line.contains(/(?:^|[^\p{L}])(?:бульвар[іу]?|шосе|набережн(?:а|ій)|узв(?:із|озі))(?!\p{L})/.ignoresCase()) {
            return !line.contains(where: \.isNumber) || hasHouseNumber(line)
        }
        guard line.contains(where: \.isNumber) else { return false }
        if line.contains(/(?:^|[^\p{L}])(?:квартир[аі]|кв|під['’ʼ]їзд|буд|будинок|apt|apartment|mieszkanie|flat\s*\d+|floor\s*\d+|поверх:?\s*\d+)(?!\p{L})/.ignoresCase())
            || line.contains(/\d(?:-?[йи]|st|nd|rd|th)?\s+(?:поверх|floor)(?!\p{L})/.ignoresCase()) { return true }
        guard hasHouseNumber(line) else { return false }
        return line.contains(/(?:^|[^\p{L}])(?:площ[аі]|майдан[іу]?|але[яї]|проїзд[іу]?|street|avenue|aleja)(?!\p{L})/.ignoresCase())
            || line.contains(/(?:^|[^\p{L}])(?:[Пп]л|[Бб]ул|[Aa]l)\.\s*\p{Lu}/)
            // "12 Sample Road", "Sample Rd, 12".
            || line.contains(/^\s*\d+\p{L}?\s+(?:\p{L}+\s+){1,3}(?:road|rd|st|ave)\.?\s*(?:,|$)/.ignoresCase())
            || line.contains(/\p{L}\s+(?:road|rd|st|ave)\.?,?\s+\d+\p{L}?\s*(?:,|$)/.ignoresCase())
    }

    /// "Отримувач", "Адреса: Вигадана 5". "Доставка за 30 хв" names nobody.
    private static func isHeading(_ line: String) -> Bool {
        line.contains(
            /^\s*(?:отримувач|одержувач|клієнт|доставити(?!\s+(?:на|до|за)\s+\d)|доставка (?:на|до|за)(?!\s+\d)|адреса|recipient|customer|deliver to|delivery address|address|odbiorca|adres|dostawa do)(?!\p{L})/
                .ignoresCase()
        )
    }

    /// Nothing but the heading, so the answer to it stands below.
    private static func announces(_ line: String) -> Bool {
        line.contains(
            /^\s*(?:отримувач|одержувач|клієнт|доставити(?: до| на| за адресою)?|доставка (?:на|до|за адресою)|адреса(?: доставки)?|recipient|customer|deliver to|(?:delivery )?address|odbiorca|adres(?: dostawy)?|dostawa do)\s*:?\s*$/
                .ignoresCase()
        )
    }

    // MARK: Numbers

    /// Numbers with what stands right after each of them.
    private static func numbers(in line: String) -> [(digits: Int, isAmount: Bool, isFirst: Bool)] {
        line.matches(of: /\d+(?:[.,]\d+)?/).map { match in
            let after = line[match.range.upperBound...], before = line[..<match.range.lowerBound]
            let isAmount = before.last.map { "₴€$".contains($0) } == true || after.prefixMatch(
                of: /\s*(?:[₴€$%]|(?:г|гр|кг|мг|мкг|мл|л|см|шт|порц\p{L}*|грн|ккал|кдж|хв|g|gr|kg|mg|ml|cl|l|cm|oz|pcs|kcal|kj|min|uah|zł)(?!\p{L}))/
                    .ignoresCase()
            ) != nil
            return (match.0.filter(\.isNumber).count, isAmount, before.allSatisfy(\.isWhitespace))
        }
    }

    /// "250 г", "75 ₴", "15%".
    private static func hasAmount(_ line: String) -> Bool { numbers(in: line).contains(where: \.isAmount) }
    private static func startsWithAmount(_ line: String) -> Bool { numbers(in: line).first.map { $0.isFirst && $0.isAmount } ?? false }
    private static func startsWithNumber(_ line: String) -> Bool { numbers(in: line).first?.isFirst ?? false }
    /// A number that is neither a weight, a price nor a barcode.
    private static func hasHouseNumber(_ line: String) -> Bool { numbers(in: line).contains { !$0.isAmount && $0.digits <= 5 } }

    // MARK: Status bar

    /// "9:41", "LTE" and "Wi-Fi" are the bar. "87%" and "5G" only next to them: alone they are the fat in sour cream and
    /// the protein in a yoghurt.
    private static func statusBar(of lines: [String]) -> Set<Int> {
        let possible = Set(lines.indices.filter {
            lines[$0].contains(/^\s*(?:\d{1,2}:\d{2}|\d{1,3}\s?%|LTE|[345]G\+?|Wi-?Fi)(?:\s+(?:\d{1,2}:\d{2}|\d{1,3}\s?%?|LTE|[345]G\+?|Wi-?Fi))*\s*$/)
        })
        var bar = possible.filter { lines[$0].contains(/\d:\d{2}|LTE|Wi-?Fi/) }
        for index in lines.indices where possible.contains(index) && bar.contains(index - 1) { bar.insert(index) }
        for index in lines.indices.reversed() where possible.contains(index) && bar.contains(index + 1) { bar.insert(index) }
        return bar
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
