import Foundation

/// JSON exactly as written, for text that comes from outside.
///
/// Foundation's decoder is too forgiving for that: it keeps the first of two equal keys, accepts a
/// trailing comma and cuts numbers after 38 digits. An answer that does any of this is broken, and a
/// broken answer must not turn into a quantity.
enum StrictJSON: Sendable, Hashable {
    case null
    case bool(Bool)
    case number(Rational)
    case string(String)
    case array([StrictJSON])
    case object([String: StrictJSON])

    enum Failure: Error, Hashable {
        case syntax
        case repeatedKey(String)
        case numberOutOfRange
        case tooDeep
    }

    init(_ data: Data) throws {
        // Checked once here, so slicing the bytes between ASCII quotes below is always valid text.
        guard String(data: data, encoding: .utf8) != nil else { throw Failure.syntax }
        var parser = Parser(bytes: [UInt8](data))
        self = try parser.document()
    }

    private struct Parser {
        let bytes: [UInt8]
        var position = 0

        static let maxDepth = 32
        /// Longer or larger numbers cannot describe food, and huge exponents would be slow to expand.
        static let maxNumberLength = 100
        static let maxExponent = 30

        mutating func document() throws -> StrictJSON {
            let value = try value(depth: 0)
            skipSpace()
            guard position == bytes.count else { throw Failure.syntax }
            return value
        }

        private mutating func value(depth: Int) throws -> StrictJSON {
            guard depth < Self.maxDepth else { throw Failure.tooDeep }
            skipSpace()
            guard position < bytes.count else { throw Failure.syntax }
            switch bytes[position] {
            case UInt8(ascii: "{"): return try object(depth: depth)
            case UInt8(ascii: "["): return try array(depth: depth)
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): return try literal("true", .bool(true))
            case UInt8(ascii: "f"): return try literal("false", .bool(false))
            case UInt8(ascii: "n"): return try literal("null", .null)
            default: return .number(try number())
            }
        }

        private mutating func object(depth: Int) throws -> StrictJSON {
            position += 1
            var members: [String: StrictJSON] = [:]
            skipSpace()
            if take("}") { return .object(members) }
            repeat {
                skipSpace()
                let key = try string()
                skipSpace()
                guard take(":") else { throw Failure.syntax }
                let member = try value(depth: depth + 1)
                guard members.updateValue(member, forKey: key) == nil else { throw Failure.repeatedKey(key) }
                skipSpace()
            } while take(",")
            guard take("}") else { throw Failure.syntax }
            return .object(members)
        }

        private mutating func array(depth: Int) throws -> StrictJSON {
            position += 1
            var elements: [StrictJSON] = []
            skipSpace()
            if take("]") { return .array(elements) }
            repeat {
                elements.append(try value(depth: depth + 1))
                skipSpace()
            } while take(",")
            guard take("]") else { throw Failure.syntax }
            return .array(elements)
        }

        private mutating func literal(_ text: String, _ value: StrictJSON) throws -> StrictJSON {
            guard bytes[position...].starts(with: text.utf8) else { throw Failure.syntax }
            position += text.utf8.count
            return value
        }

        private mutating func number() throws -> Rational {
            let start = position
            _ = take("-")
            let leading = position
            let wholeDigits = skipDigits()
            guard wholeDigits > 0, wholeDigits == 1 || bytes[leading] != UInt8(ascii: "0") else { throw Failure.syntax }
            if take(".") {
                guard skipDigits() > 0 else { throw Failure.syntax }
            }
            let mantissa = String(decoding: bytes[start..<position], as: UTF8.self)
            var exponent = 0
            if take("e") || take("E") {
                let isNegative = take("-")
                if !isNegative { _ = take("+") }
                let digits = position
                guard skipDigits() > 0 else { throw Failure.syntax }
                guard let magnitude = Int(String(decoding: bytes[digits..<position], as: UTF8.self)),
                      magnitude <= Self.maxExponent else { throw Failure.numberOutOfRange }
                exponent = isNegative ? -magnitude : magnitude
            }
            guard position - start <= Self.maxNumberLength, let value = Rational(canonical: mantissa) else {
                throw Failure.numberOutOfRange
            }
            let scale = Rational(reducing: .powerOfTen(abs(exponent)), over: .one)
            return exponent < 0 ? value / scale : value * scale
        }

        private mutating func string() throws -> String {
            guard take("\"") else { throw Failure.syntax }
            var text = ""
            var chunk = position
            while position < bytes.count {
                switch bytes[position] {
                case UInt8(ascii: "\""):
                    text += String(decoding: bytes[chunk..<position], as: UTF8.self)
                    position += 1
                    return text
                case UInt8(ascii: "\\"):
                    text += String(decoding: bytes[chunk..<position], as: UTF8.self)
                    position += 1
                    text.unicodeScalars.append(try escape())
                    chunk = position
                case 0..<0x20:
                    throw Failure.syntax
                default:
                    position += 1
                }
            }
            throw Failure.syntax
        }

        private mutating func escape() throws -> Unicode.Scalar {
            guard position < bytes.count else { throw Failure.syntax }
            let code = bytes[position]
            position += 1
            switch code {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): return Unicode.Scalar(code)
            case UInt8(ascii: "b"): return "\u{08}"
            case UInt8(ascii: "f"): return "\u{0C}"
            case UInt8(ascii: "n"): return "\n"
            case UInt8(ascii: "r"): return "\r"
            case UInt8(ascii: "t"): return "\t"
            case UInt8(ascii: "u"): break
            default: throw Failure.syntax
            }
            let first = try hexUnit()
            var value = UInt32(first)
            if (0xD800..<0xDC00).contains(first) {
                guard take("\\"), take("u") else { throw Failure.syntax }
                let second = try hexUnit()
                guard (0xDC00..<0xE000).contains(second) else { throw Failure.syntax }
                value = 0x10000 + (UInt32(first) - 0xD800) << 10 + (UInt32(second) - 0xDC00)
            }
            guard let scalar = Unicode.Scalar(value) else { throw Failure.syntax }
            return scalar
        }

        private mutating func hexUnit() throws -> UInt16 {
            guard position + 4 <= bytes.count else { throw Failure.syntax }
            let digits = bytes[position..<position + 4]
            guard digits.allSatisfy({ Character(Unicode.Scalar($0)).isHexDigit }),
                  let unit = UInt16(String(decoding: digits, as: UTF8.self), radix: 16) else { throw Failure.syntax }
            position += 4
            return unit
        }

        private mutating func skipDigits() -> Int {
            let start = position
            while position < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[position]) {
                position += 1
            }
            return position - start
        }

        private mutating func skipSpace() {
            while position < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[position]) { position += 1 }
        }

        private mutating func take(_ character: Unicode.Scalar) -> Bool {
            guard position < bytes.count, bytes[position] == UInt8(ascii: character) else { return false }
            position += 1
            return true
        }
    }
}

// MARK: - Writing

extension StrictJSON {
    /// Sorted keys, so equal values give equal bytes.
    var data: Data { Data(text.utf8) }

    private var text: String {
        switch self {
        case .null: "null"
        case .bool(let value): value ? "true" : "false"
        case .number(let value):
            // JSON has no fractions, so 2/3 goes out rounded, the way a model would write it.
            value.canonicalText.contains("/") ? value.text(places: 6, trimmingZeros: true) : value.canonicalText
        case .string(let value): Self.quoted(value)
        case .array(let elements): "[" + elements.map(\.text).joined(separator: ",") + "]"
        case .object(let members):
            "{" + members.sorted { $0.key < $1.key }.map { Self.quoted($0.key) + ":" + $0.value.text }
                .joined(separator: ",") + "}"
        }
    }

    private static func quoted(_ value: String) -> String {
        var result = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\u{00}"..<"\u{20}":
                let hex = String(scalar.value, radix: 16)
                result += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }
}
