/// Minimal arbitrary-precision integer that backs `Rational`.
///
/// Month reports add fractions with unrelated denominators (one per recipe yield), which overflows
/// any fixed-width integer. Values that fit in `Int` stay inline, so everyday sums do not allocate.
struct BigInt: Sendable, Hashable {
    private enum Storage: Sendable, Hashable {
        case small(Int)
        /// Little-endian base 2^32 magnitude, no trailing zero limbs. Only used when `Int` is too small.
        case large(negative: Bool, limbs: [UInt32])
    }

    private var storage: Storage

    static let zero = BigInt(0)
    static let one = BigInt(1)

    init(_ value: Int) {
        storage = .small(value)
    }

    private init(negative: Bool, magnitude: [UInt32]) {
        var limbs = magnitude
        while limbs.last == 0 { limbs.removeLast() }
        if limbs.count <= 2 {
            var value: UInt64 = 0
            for (index, limb) in limbs.enumerated() { value |= UInt64(limb) << (32 * UInt64(index)) }
            if !negative, value <= UInt64(Int.max) {
                storage = .small(Int(value))
                return
            }
            if negative, value <= UInt64(Int.max) + 1 {
                storage = .small(value == UInt64(Int.max) + 1 ? Int.min : -Int(value))
                return
            }
        }
        storage = .large(negative: negative, limbs: limbs)
    }

    /// Parses an optional sign followed by ASCII digits.
    init?(digits text: some StringProtocol) {
        var body = Substring(text)
        var negative = false
        if let first = body.first, first == "-" || first == "+" {
            negative = first == "-"
            body = body.dropFirst()
        }
        guard !body.isEmpty else { return nil }
        if body.utf8.count <= 18 {
            var value = 0
            for byte in body.utf8 {
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            self.init(negative ? -value : value)
            return
        }
        var limbs: [UInt32] = []
        for byte in body.utf8 {
            guard byte >= 48, byte <= 57 else { return nil }
            var carry = UInt64(byte - 48)
            for index in limbs.indices {
                let next = UInt64(limbs[index]) * 10 + carry
                limbs[index] = UInt32(truncatingIfNeeded: next)
                carry = next >> 32
            }
            if carry > 0 { limbs.append(UInt32(carry)) }
        }
        self.init(negative: negative, magnitude: limbs)
    }

    static func powerOfTen(_ exponent: Int) -> BigInt {
        precondition(exponent >= 0)
        var result = BigInt.one
        var remaining = exponent
        while remaining > 0 {
            let step = min(remaining, 18)
            var factor = 1
            for _ in 0..<step { factor *= 10 }
            result = result * BigInt(factor)
            remaining -= step
        }
        return result
    }

    var isZero: Bool { storage == .small(0) }

    var isNegative: Bool {
        switch storage {
        case .small(let value): value < 0
        case .large(let negative, _): negative
        }
    }

    var isOdd: Bool {
        switch storage {
        case .small(let value): value & 1 != 0
        case .large(_, let limbs): limbs[0] & 1 != 0
        }
    }

    var magnitude: BigInt { isNegative ? -self : self }

    /// Exact `Int` value when it fits.
    var intValue: Int? {
        if case .small(let value) = storage { return value }
        return nil
    }

    private var limbs: [UInt32] {
        switch storage {
        case .small(let value):
            let magnitude = value.magnitude
            if magnitude == 0 { return [] }
            let low = UInt32(truncatingIfNeeded: magnitude)
            let high = UInt32(truncatingIfNeeded: magnitude >> 32)
            return high == 0 ? [low] : [low, high]
        case .large(_, let limbs):
            return limbs
        }
    }

    // MARK: Arithmetic

    static prefix func - (value: BigInt) -> BigInt {
        if case .small(let small) = value.storage, small != Int.min { return BigInt(-small) }
        return BigInt(negative: !value.isNegative, magnitude: value.limbs)
    }

    static func + (lhs: BigInt, rhs: BigInt) -> BigInt {
        if case .small(let a) = lhs.storage, case .small(let b) = rhs.storage {
            let (sum, overflow) = a.addingReportingOverflow(b)
            if !overflow { return BigInt(sum) }
        }
        let a = lhs.limbs, b = rhs.limbs
        if lhs.isNegative == rhs.isNegative {
            return BigInt(negative: lhs.isNegative, magnitude: Limbs.add(a, b))
        }
        let order = Limbs.compare(a, b)
        if order == 0 { return .zero }
        return order > 0
            ? BigInt(negative: lhs.isNegative, magnitude: Limbs.subtract(a, b))
            : BigInt(negative: rhs.isNegative, magnitude: Limbs.subtract(b, a))
    }

    static func - (lhs: BigInt, rhs: BigInt) -> BigInt { lhs + (-rhs) }

    static func * (lhs: BigInt, rhs: BigInt) -> BigInt {
        if case .small(let a) = lhs.storage, case .small(let b) = rhs.storage {
            let (product, overflow) = a.multipliedReportingOverflow(by: b)
            if !overflow { return BigInt(product) }
        }
        if lhs.isZero || rhs.isZero { return .zero }
        return BigInt(negative: lhs.isNegative != rhs.isNegative, magnitude: Limbs.multiply(lhs.limbs, rhs.limbs))
    }

    /// Truncating division. The remainder has the sign of the dividend.
    func quotientAndRemainder(dividingBy divisor: BigInt) -> (quotient: BigInt, remainder: BigInt) {
        precondition(!divisor.isZero, "Division by zero")
        if case .small(let a) = storage, case .small(let b) = divisor.storage, !(a == Int.min && b == -1) {
            let (quotient, remainder) = a.quotientAndRemainder(dividingBy: b)
            return (BigInt(quotient), BigInt(remainder))
        }
        let (quotient, remainder) = Limbs.divide(limbs, by: divisor.limbs)
        return (
            BigInt(negative: isNegative != divisor.isNegative, magnitude: quotient),
            BigInt(negative: isNegative, magnitude: remainder)
        )
    }

    static func greatestCommonDivisor(_ lhs: BigInt, _ rhs: BigInt) -> BigInt {
        var a = lhs.magnitude, b = rhs.magnitude
        while !b.isZero {
            if case .small(let x) = a.storage, case .small(let y) = b.storage {
                var p = x, q = y
                while q != 0 { (p, q) = (q, p % q) }
                return BigInt(p)
            }
            (a, b) = (b, a.quotientAndRemainder(dividingBy: b).remainder)
        }
        return a
    }
}

extension BigInt: Comparable {
    static func < (lhs: BigInt, rhs: BigInt) -> Bool {
        if case .small(let a) = lhs.storage, case .small(let b) = rhs.storage { return a < b }
        if lhs.isNegative != rhs.isNegative { return lhs.isNegative }
        let order = Limbs.compare(lhs.limbs, rhs.limbs)
        return lhs.isNegative ? order > 0 : order < 0
    }
}

extension BigInt: CustomStringConvertible {
    var description: String {
        if case .small(let value) = storage { return String(value) }
        var chunks: [String] = []
        var remaining = limbs
        while !remaining.isEmpty {
            let (quotient, remainder) = Limbs.divide(remaining, by: [1_000_000_000])
            chunks.append(String(remainder.first ?? 0))
            remaining = quotient
        }
        var text = isNegative ? "-" : ""
        text += chunks.last ?? "0"
        for chunk in chunks.dropLast().reversed() {
            text += String(repeating: "0", count: 9 - chunk.count) + chunk
        }
        return text
    }
}

/// Schoolbook arithmetic on little-endian base 2^32 magnitudes.
private enum Limbs {
    static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        if a.count != b.count { return a.count < b.count ? -1 : 1 }
        for index in a.indices.reversed() where a[index] != b[index] {
            return a[index] < b[index] ? -1 : 1
        }
        return 0
    }

    static func add(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        let (long, short) = a.count >= b.count ? (a, b) : (b, a)
        var result = long
        var carry: UInt64 = 0
        for index in long.indices {
            let sum = UInt64(long[index]) + (index < short.count ? UInt64(short[index]) : 0) + carry
            result[index] = UInt32(truncatingIfNeeded: sum)
            carry = sum >> 32
        }
        if carry > 0 { result.append(UInt32(carry)) }
        return result
    }

    /// Requires `a >= b`.
    static func subtract(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var result = a
        var borrow: Int64 = 0
        for index in a.indices {
            var difference = Int64(a[index]) - (index < b.count ? Int64(b[index]) : 0) - borrow
            borrow = difference < 0 ? 1 : 0
            if difference < 0 { difference += 1 << 32 }
            result[index] = UInt32(difference)
        }
        while result.last == 0 { result.removeLast() }
        return result
    }

    static func multiply(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var result = [UInt32](repeating: 0, count: a.count + b.count)
        for i in a.indices {
            var carry: UInt64 = 0
            for j in b.indices {
                let value = UInt64(a[i]) * UInt64(b[j]) + UInt64(result[i + j]) + carry
                result[i + j] = UInt32(truncatingIfNeeded: value)
                carry = value >> 32
            }
            result[i + b.count] = UInt32(carry)
        }
        while result.last == 0 { result.removeLast() }
        return result
    }

    /// Knuth algorithm D.
    static func divide(_ dividend: [UInt32], by divisor: [UInt32]) -> (quotient: [UInt32], remainder: [UInt32]) {
        if compare(dividend, divisor) < 0 { return ([], dividend) }
        if divisor.count == 1 {
            let d = UInt64(divisor[0])
            var quotient = dividend
            var remainder: UInt64 = 0
            for index in dividend.indices.reversed() {
                let current = (remainder << 32) | UInt64(dividend[index])
                quotient[index] = UInt32(current / d)
                remainder = current % d
            }
            while quotient.last == 0 { quotient.removeLast() }
            return (quotient, remainder == 0 ? [] : [UInt32(remainder)])
        }

        let shift = UInt32(divisor[divisor.count - 1].leadingZeroBitCount)
        let v = shiftLeft(divisor, shift)
        var u = shiftLeft(dividend, shift)
        if u.count == dividend.count { u.append(0) }
        let n = v.count
        let m = dividend.count - n
        let top = UInt64(v[n - 1]), next = UInt64(v[n - 2])
        var quotient = [UInt32](repeating: 0, count: m + 1)

        for j in stride(from: m, through: 0, by: -1) {
            let numerator = (UInt64(u[j + n]) << 32) | UInt64(u[j + n - 1])
            var estimate = numerator / top
            var rest = numerator % top
            while estimate >= 1 << 32 || estimate * next > ((rest << 32) | UInt64(u[j + n - 2])) {
                estimate -= 1
                rest += top
                if rest >= 1 << 32 { break }
            }
            var borrow: Int64 = 0
            var carry: UInt64 = 0
            for i in 0..<n {
                let product = estimate * UInt64(v[i]) + carry
                carry = product >> 32
                let difference = Int64(u[i + j]) - borrow - Int64(product & 0xFFFF_FFFF)
                u[i + j] = UInt32(truncatingIfNeeded: difference)
                borrow = difference < 0 ? 1 : 0
            }
            let last = Int64(u[j + n]) - borrow - Int64(carry)
            u[j + n] = UInt32(truncatingIfNeeded: last)
            if last < 0 {
                estimate -= 1
                var addCarry: UInt64 = 0
                for i in 0..<n {
                    let sum = UInt64(u[i + j]) + UInt64(v[i]) + addCarry
                    u[i + j] = UInt32(truncatingIfNeeded: sum)
                    addCarry = sum >> 32
                }
                u[j + n] = UInt32(truncatingIfNeeded: UInt64(u[j + n]) + addCarry)
            }
            quotient[j] = UInt32(truncatingIfNeeded: estimate)
        }
        while quotient.last == 0 { quotient.removeLast() }
        return (quotient, shiftRight(Array(u[0..<n]), shift))
    }

    private static func shiftLeft(_ a: [UInt32], _ shift: UInt32) -> [UInt32] {
        if shift == 0 { return a }
        var result = a
        var carry: UInt32 = 0
        for index in a.indices {
            result[index] = (a[index] << shift) | carry
            carry = a[index] >> (32 - shift)
        }
        if carry > 0 { result.append(carry) }
        return result
    }

    private static func shiftRight(_ a: [UInt32], _ shift: UInt32) -> [UInt32] {
        var result = a
        if shift > 0 {
            var carry: UInt32 = 0
            for index in a.indices.reversed() {
                result[index] = (a[index] >> shift) | carry
                carry = a[index] << (32 - shift)
            }
        }
        while result.last == 0 { result.removeLast() }
        return result
    }
}
