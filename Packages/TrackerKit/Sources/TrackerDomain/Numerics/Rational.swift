import Foundation

/// Exact fraction used for every quantity, nutrient and goal in the app.
///
/// "Two of three pancakes" is exactly 2/3, so splitting a batch and adding the parts back always
/// returns the original number. Rounding happens once, when a value is shown.
public struct Rational: Sendable, Hashable {
    let numerator: BigInt
    let denominator: BigInt

    public static let zero = Rational(0)
    public static let one = Rational(1)

    init(reducing numerator: BigInt, over denominator: BigInt) {
        precondition(!denominator.isZero, "Zero denominator")
        let divisor = BigInt.greatestCommonDivisor(numerator, denominator)
        var n = numerator, d = denominator
        if divisor != .one, !divisor.isZero {
            n = n.quotientAndRemainder(dividingBy: divisor).quotient
            d = d.quotientAndRemainder(dividingBy: divisor).quotient
        }
        self.numerator = d.isNegative ? -n : n
        self.denominator = d.isNegative ? -d : d
    }

    public init(_ value: Int) {
        numerator = BigInt(value)
        denominator = .one
    }

    /// Precondition: `denominator != 0`.
    public init(_ numerator: Int, _ denominator: Int) {
        self.init(reducing: BigInt(numerator), over: BigInt(denominator))
    }

    /// Exact conversion. `Decimal` never loses the digits the user typed.
    public init(_ value: Decimal) {
        guard value.isFinite, let digits = BigInt(digits: value.significand.magnitude.description) else {
            preconditionFailure("Not a finite decimal")
        }
        let signed = value.isSignMinus ? -digits : digits
        if value.exponent >= 0 {
            self.init(reducing: signed * .powerOfTen(value.exponent), over: .one)
        } else {
            self.init(reducing: signed, over: .powerOfTen(-value.exponent))
        }
    }

    /// Parses the canonical forms written by `canonicalText`: `130`, `-5.2`, `2/3`. Dot separator only.
    /// Localised user input goes through the parsing module instead.
    public init?(canonical text: String) {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count == 2 {
            guard let n = BigInt(digits: parts[0]), let d = BigInt(digits: parts[1]), !d.isZero else { return nil }
            self.init(reducing: n, over: d)
            return
        }
        guard parts.count == 1 else { return nil }
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        switch pieces.count {
        case 1:
            guard let whole = BigInt(digits: pieces[0]) else { return nil }
            self.init(reducing: whole, over: .one)
        case 2:
            guard !pieces[1].isEmpty, pieces[1].utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            let sign = pieces[0].hasPrefix("-") ? "-" : ""
            let whole = pieces[0].drop { $0 == "-" || $0 == "+" }
            guard let digits = BigInt(digits: sign + whole + pieces[1]) else { return nil }
            self.init(reducing: digits, over: .powerOfTen(pieces[1].utf8.count))
        default:
            return nil
        }
    }

    // MARK: Inspection

    public var isZero: Bool { numerator.isZero }
    public var isNegative: Bool { numerator.isNegative }
    public var isPositive: Bool { !isZero && !isNegative }
    public var isWhole: Bool { denominator == .one }
    public var magnitude: Rational { isNegative ? -self : self }

    /// Exact integer value, when it is one and fits in `Int`.
    public var intValue: Int? { isWhole ? numerator.intValue : nil }

    /// For chart geometry only. Never feed the result back into a calculation.
    public var doubleValue: Double {
        if let n = numerator.intValue, let d = denominator.intValue { return Double(n) / Double(d) }
        return Double(text(places: 15)) ?? 0
    }

    // MARK: Safe division

    /// `nil` when the divisor is zero. Use this for anything that can come from user input.
    public func divided(by divisor: Rational) -> Rational? {
        divisor.isZero ? nil : self / divisor
    }

    // MARK: Rounding for display

    /// Half-up rounding (ties move away from zero), matching the acceptance fixtures.
    public func rounded(places: Int) -> Rational {
        precondition(places >= 0)
        let scale = BigInt.powerOfTen(places)
        return Rational(reducing: scaledHalfUp(scale), over: scale)
    }

    /// Plain ASCII digits with a dot. `NumberStyle` turns this into localised text.
    public func text(places: Int, trimmingZeros: Bool = false) -> String {
        precondition(places >= 0)
        let scaled = scaledHalfUp(.powerOfTen(places))
        var digits = scaled.magnitude.description
        if digits.count <= places { digits = String(repeating: "0", count: places + 1 - digits.count) + digits }
        var whole = String(digits.dropLast(places))
        var fraction = String(digits.suffix(places))
        if trimmingZeros { while fraction.last == "0" { fraction.removeLast() } }
        if !fraction.isEmpty { whole += "." + fraction }
        return scaled.isNegative ? "-" + whole : whole
    }

    private func scaledHalfUp(_ scale: BigInt) -> BigInt {
        let two = BigInt(2)
        let doubled = numerator.magnitude * scale * two + denominator
        let rounded = doubled.quotientAndRemainder(dividingBy: denominator * two).quotient
        return numerator.isNegative ? -rounded : rounded
    }

    // MARK: Canonical text

    /// Lossless storage form: a terminating decimal when one exists, otherwise `numerator/denominator`.
    public var canonicalText: String {
        if isWhole { return numerator.description }
        var rest = denominator
        var twos = 0, fives = 0
        while case let step = rest.quotientAndRemainder(dividingBy: BigInt(2)), step.remainder.isZero {
            rest = step.quotient
            twos += 1
        }
        while case let step = rest.quotientAndRemainder(dividingBy: BigInt(5)), step.remainder.isZero {
            rest = step.quotient
            fives += 1
        }
        guard rest == .one else { return "\(numerator)/\(denominator)" }
        return text(places: max(twos, fives))
    }
}

// MARK: - Arithmetic

extension Rational {
    public static prefix func - (value: Rational) -> Rational {
        Rational(unchecked: -value.numerator, value.denominator)
    }

    private init(unchecked numerator: BigInt, _ denominator: BigInt) {
        self.numerator = numerator
        self.denominator = denominator
    }

    public static func + (lhs: Rational, rhs: Rational) -> Rational {
        if lhs.denominator == rhs.denominator {
            return Rational(reducing: lhs.numerator + rhs.numerator, over: lhs.denominator)
        }
        return Rational(
            reducing: lhs.numerator * rhs.denominator + rhs.numerator * lhs.denominator,
            over: lhs.denominator * rhs.denominator
        )
    }

    public static func - (lhs: Rational, rhs: Rational) -> Rational { lhs + (-rhs) }

    public static func * (lhs: Rational, rhs: Rational) -> Rational {
        Rational(reducing: lhs.numerator * rhs.numerator, over: lhs.denominator * rhs.denominator)
    }

    /// Precondition: `rhs` is not zero. See `divided(by:)` for untrusted input.
    public static func / (lhs: Rational, rhs: Rational) -> Rational {
        Rational(reducing: lhs.numerator * rhs.denominator, over: lhs.denominator * rhs.numerator)
    }

    public static func += (lhs: inout Rational, rhs: Rational) { lhs = lhs + rhs }
    public static func -= (lhs: inout Rational, rhs: Rational) { lhs = lhs - rhs }
    public static func *= (lhs: inout Rational, rhs: Rational) { lhs = lhs * rhs }
}

extension Rational: Comparable {
    public static func < (lhs: Rational, rhs: Rational) -> Bool {
        lhs.numerator * rhs.denominator < rhs.numerator * lhs.denominator
    }
}

extension Rational: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self.init(value) }
}

/// Lets constants keep their written precision: `let kJPerKcal: Rational = "4.184"`.
extension Rational: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        guard let parsed = Rational(canonical: value) else { preconditionFailure("Invalid number literal \(value)") }
        self = parsed
    }
}

extension Rational: CustomStringConvertible {
    public var description: String { canonicalText }
}

extension Rational: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            guard let value = Rational(canonical: text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid number \(text)")
            }
            self = value
            return
        }
        let decimal = try container.decode(Decimal.self)
        guard decimal.isFinite else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Number is not finite")
        }
        self.init(decimal)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(canonicalText)
    }
}

extension Sequence where Element == Rational {
    public func sum() -> Rational { reduce(.zero, +) }
}
