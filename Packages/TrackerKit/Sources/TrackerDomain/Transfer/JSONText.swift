import Foundation

/// JSON handled as text. A payload is cut out of a file exactly as it was written, so numbers, key order
/// and escapes reach the store byte for byte. Only white space between tokens is ever added or removed.
struct JSONText {
    enum Failure: Error {
        /// The text stops in the middle of a value.
        case endsEarly
        case invalid
    }

    private let bytes: [UInt8]
    let root: Range<Int>

    /// Checks the whole text against the JSON grammar once.
    init(_ data: Data) throws(Failure) {
        bytes = [UInt8](data)
        // Some editors put a byte order mark in front.
        var cursor = Cursor(bytes: bytes, index: bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0)
        cursor.skipSpace()
        root = try cursor.skipValue(depth: 0)
        cursor.skipSpace()
        guard cursor.index == bytes.count, Self.isUnicode(bytes) else { throw .invalid }
    }

    private static func isUnicode(_ bytes: [UInt8]) -> Bool {
        var parser = Unicode.UTF8.ForwardParser()
        var iterator = bytes.makeIterator()
        while true {
            switch parser.parseScalar(from: &iterator) {
            case .valid: continue
            case .emptyInput: return true
            case .error: return false
            }
        }
    }

    /// Separates one member from the object at `range`: the others as a compact object, and its value.
    /// `nil` when it is not an object, repeats a key or lacks this one. Keys are compared as written,
    /// because this app never escapes them.
    func split(_ range: Range<Int>, at key: String) -> (rest: Data, value: Range<Int>)? {
        guard bytes[range.lowerBound] == .openBrace else { return nil }
        var keys: Set<Data> = []
        var rest = Data([.openBrace])
        var value: Range<Int>?
        for child in children(range) {
            guard let name = child.key, keys.insert(Data(bytes[name])).inserted else { return nil }
            if bytes[name].dropFirst().dropLast().elementsEqual(key.utf8) {
                value = child.value
            } else {
                if rest.count > 1 { rest.append(.comma) }
                rest.append(compact(name.lowerBound..<child.value.upperBound))
            }
        }
        rest.append(.closeBrace)
        return value.map { (rest, $0) }
    }

    /// Elements of the array at `range`, or `nil` when it is not an array.
    func elements(_ range: Range<Int>) -> [Range<Int>]? {
        bytes[range.lowerBound] == .openBracket ? children(range).map(\.value) : nil
    }

    /// The value without white space between its tokens.
    func compact(_ range: Range<Int>) -> Data {
        var result: [UInt8] = []
        result.reserveCapacity(range.count)
        var strings = StringTracker()
        for byte in bytes[range] {
            let isInString = strings.advance(byte)
            if isInString || !byte.isJSONSpace { result.append(byte) }
        }
        return Data(result)
    }

    private func children(_ range: Range<Int>) -> [Child] {
        var cursor = Cursor(bytes: bytes, index: range.lowerBound)
        var found: [Child] = []
        // Cannot fail: `init` has walked over the same bytes.
        try? cursor.walk(depth: 0) { found.append($0) }
        return found
    }
}

// MARK: - Writing

extension JSONText {
    /// One compact object with the members of all of them, in this order.
    static func merged(_ objects: Data...) -> Data {
        let members = objects.map { $0.dropFirst().dropLast() }.filter { !$0.isEmpty }
        return Data([.openBrace]) + Data(members.joined(separator: [.comma])) + Data([.closeBrace])
    }

    /// Object with one member whose value is already JSON.
    static func object(_ key: String, _ value: Data) -> Data {
        Data("{\"\(key)\":".utf8) + value + Data([.closeBrace])
    }

    static func array(_ values: [Data]) -> Data {
        Data([.openBracket]) + Data(values.joined(separator: [.comma])) + Data([.closeBracket])
    }

    /// The same compact JSON spread over indented lines, for people.
    static func indented(_ compact: Data) -> Data {
        var result: [UInt8] = []
        result.reserveCapacity(compact.count * 2)
        var strings = StringTracker()
        var depth = 0
        var justOpened = false
        func breakLine() {
            result.append(.newline)
            for _ in 0..<depth * 2 { result.append(.space) }
        }
        for byte in compact {
            let isInString = strings.advance(byte)
            let closes = !isInString && (byte == .closeBrace || byte == .closeBracket)
            if closes { depth -= 1 }
            // An empty `{}` or `[]` stays on one line.
            if closes != justOpened { breakLine() }
            justOpened = false
            result.append(byte)
            if isInString { continue }
            switch byte {
            case .openBrace, .openBracket:
                depth += 1
                justOpened = true
            case .comma: breakLine()
            case .colon: result.append(.space)
            default: break
            }
        }
        result.append(.newline)
        return Data(result)
    }
}

// MARK: - Scanning

private struct Child {
    /// Quotes included. `nil` for an array element.
    let key: Range<Int>?
    let value: Range<Int>
}

/// Tells the inside of strings from the structure around them.
private struct StringTracker {
    private var isInside = false
    private var isEscaped = false

    /// True when `byte` belongs to a string, its quotes included.
    mutating func advance(_ byte: UInt8) -> Bool {
        if !isInside {
            isInside = byte == .quote
            return isInside
        }
        if isEscaped {
            isEscaped = false
        } else if byte == .backslash {
            isEscaped = true
        } else if byte == .quote {
            isInside = false
        }
        return true
    }
}

private struct Cursor {
    /// Far deeper than any record. Keeps a crafted file from exhausting the stack.
    private static let maximumDepth = 64
    /// Exact numbers are stored as strings and take quadratic time to read. Real ones have a few dozen digits.
    private static let maximumDigits = 1000

    let bytes: [UInt8]
    var index: Int

    mutating func skipSpace() {
        while index < bytes.count, bytes[index].isJSONSpace { index += 1 }
    }

    mutating func skipValue(depth: Int) throws(JSONText.Failure) -> Range<Int> {
        let start = index
        switch try peek() {
        case .openBrace, .openBracket:
            guard depth < Self.maximumDepth else { throw .invalid }
            try walk(depth: depth) { _ in }
        case .quote: _ = try skipString()
        case UInt8(ascii: "t"): try skip("true")
        case UInt8(ascii: "f"): try skip("false")
        case UInt8(ascii: "n"): try skip("null")
        default: try skipNumber()
        }
        return start..<index
    }

    /// Reads one object or array and hands over each child.
    mutating func walk(depth: Int, _ visit: (Child) -> Void) throws(JSONText.Failure) {
        let isObject = bytes[index] == .openBrace
        let close: UInt8 = isObject ? .closeBrace : .closeBracket
        index += 1
        skipSpace()
        if try peek() == close {
            index += 1
            return
        }
        while true {
            skipSpace()
            var key: Range<Int>?
            if isObject {
                guard try peek() == .quote else { throw .invalid }
                key = try skipString()
                skipSpace()
                guard try peek() == .colon else { throw .invalid }
                index += 1
                skipSpace()
            }
            visit(Child(key: key, value: try skipValue(depth: depth + 1)))
            skipSpace()
            let next = try peek()
            guard next == close || next == .comma else { throw .invalid }
            index += 1
            if next == close { return }
        }
    }

    private func peek() throws(JSONText.Failure) -> UInt8 {
        guard index < bytes.count else { throw .endsEarly }
        return bytes[index]
    }

    private mutating func skipString() throws(JSONText.Failure) -> Range<Int> {
        let start = index
        var isNumeric = true
        index += 1
        while true {
            let byte = try peek()
            switch byte {
            case .quote:
                index += 1
                if isNumeric, index - start > Self.maximumDigits { throw .invalid }
                return start..<index
            case .backslash:
                isNumeric = false
                index += 1
                let escape = try peek()
                if escape == UInt8(ascii: "u") {
                    for _ in 0..<4 {
                        index += 1
                        guard try peek().isHexDigit else { throw .invalid }
                    }
                } else if !"\"\\/bfnrt".utf8.contains(escape) {
                    throw .invalid
                }
            case 0..<0x20:
                throw .invalid
            default:
                isNumeric = isNumeric && (byte.isDigit || byte == .minus || byte == .dot || byte == .slash)
            }
            index += 1
        }
    }

    private mutating func skipNumber() throws(JSONText.Failure) {
        if bytes[index] == .minus { index += 1 }
        if try peek() == UInt8(ascii: "0") { index += 1 } else { try skipDigits() }
        if index < bytes.count, bytes[index] == .dot {
            index += 1
            try skipDigits()
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
            index += 1
            let sign = try peek()
            if sign == .minus || sign == UInt8(ascii: "+") { index += 1 }
            try skipDigits()
        }
    }

    private mutating func skipDigits() throws(JSONText.Failure) {
        guard try peek().isDigit else { throw .invalid }
        while index < bytes.count, bytes[index].isDigit { index += 1 }
    }

    private mutating func skip(_ word: String) throws(JSONText.Failure) {
        for expected in word.utf8 {
            guard try peek() == expected else { throw .invalid }
            index += 1
        }
    }
}

extension UInt8 {
    fileprivate static let quote = UInt8(ascii: "\"")
    fileprivate static let backslash = UInt8(ascii: "\\")
    fileprivate static let slash = UInt8(ascii: "/")
    fileprivate static let openBrace = UInt8(ascii: "{")
    fileprivate static let closeBrace = UInt8(ascii: "}")
    fileprivate static let openBracket = UInt8(ascii: "[")
    fileprivate static let closeBracket = UInt8(ascii: "]")
    fileprivate static let comma = UInt8(ascii: ",")
    fileprivate static let colon = UInt8(ascii: ":")
    fileprivate static let minus = UInt8(ascii: "-")
    fileprivate static let dot = UInt8(ascii: ".")
    fileprivate static let space = UInt8(ascii: " ")
    fileprivate static let newline = UInt8(ascii: "\n")

    fileprivate var isJSONSpace: Bool { self == .space || self == .newline || self == 0x0D || self == 0x09 }
    fileprivate var isDigit: Bool { self >= 0x30 && self <= 0x39 }
    fileprivate var isHexDigit: Bool {
        isDigit || (self >= 0x41 && self <= 0x46) || (self >= 0x61 && self <= 0x66)
    }
}
