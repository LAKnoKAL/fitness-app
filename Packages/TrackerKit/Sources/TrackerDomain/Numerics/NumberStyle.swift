/// Turns exact values into localised text. Kept free of `NumberFormatter` so output is identical in
/// tests, reports, CSV previews and the UI.
public struct NumberStyle: Sendable, Hashable {
    public let decimalSeparator: String
    public let groupingSeparator: String

    public init(decimalSeparator: String, groupingSeparator: String) {
        self.decimalSeparator = decimalSeparator
        self.groupingSeparator = groupingSeparator
    }

    public static let ukrainian = NumberStyle(decimalSeparator: ",", groupingSeparator: "\u{00A0}")
    public static let english = NumberStyle(decimalSeparator: ".", groupingSeparator: ",")

    public init(languageCode: String) {
        self = languageCode.hasPrefix("en") ? .english : .ukrainian
    }

    /// Groups from five digits up in Ukrainian and four in English, and uses a real minus sign.
    public func string(
        _ value: Rational, places: Int = 0, trimmingZeros: Bool = false, alwaysShowSign: Bool = false
    ) -> String {
        let plain = value.text(places: places, trimmingZeros: trimmingZeros)
        let isNegative = plain.hasPrefix("-")
        let unsigned = isNegative ? plain.dropFirst() : plain[...]
        let parts = unsigned.split(separator: ".", maxSplits: 1)
        let whole = String(parts[0])
        let threshold = groupingSeparator == "," ? 4 : 5
        var grouped = ""
        for (offset, character) in whole.enumerated() {
            if offset > 0, whole.count >= threshold, (whole.count - offset) % 3 == 0 { grouped += groupingSeparator }
            grouped.append(character)
        }
        if parts.count == 2 { grouped += decimalSeparator + parts[1] }
        let isZero = !unsigned.contains { $0 != "0" && $0 != "." }
        if isNegative, !isZero { return "\u{2212}" + grouped }
        return alwaysShowSign && !isZero ? "+" + grouped : grouped
    }
}
