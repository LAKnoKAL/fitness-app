/// A number typed from a package. "5,000 IU" is five thousand there and "0,125 mg" an eighth.
public enum TypedAmount: Sendable, Hashable {
    case value(Rational)
    /// "1,000 mg" may be a thousand or one, and a guess would be wrong by the factor 1000.
    case unclear(thousands: Rational, decimal: Rational)

    /// `nil` when the text is anything else than one number.
    public init?(_ text: String, unit: NutrientUnit? = nil) {
        let written = TextNormalizer.normalize(text).filter { $0 != " " }
        let numbers = NumberScanner.scan(written)
        guard numbers.count == 1, numbers[0].range == 0..<written.count else { return nil }
        let value = numbers[0].value, parts = written.split(whereSeparator: { ".,".contains($0) })
        guard parts.count == 2, (1...3).contains(parts[0].count), parts[1].count == 3, !parts[0].hasPrefix("0"),
              let thousands = Rational(canonical: parts.joined()) else {
            self = .value(value)
            return
        }
        if let unit, unit == .iu || unit.isEnergy {
            // Never printed with three decimals.
            self = .value(thousands)
        } else {
            // Nobody prints a zero at the end of a fraction: 3,125 is a decimal, 1,250 hardly.
            self = parts[1].hasSuffix("0") ? .unclear(thousands: thousands, decimal: value) : .value(value)
        }
    }

    /// `nil` while the number is unclear.
    public var value: Rational? { if case .value(let value) = self { value } else { nil } }
}
