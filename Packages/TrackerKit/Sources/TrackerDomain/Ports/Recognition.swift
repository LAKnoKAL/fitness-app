import Foundation

/// Box in the upright image, both axes 0...1, origin at the top left.
public struct NormalizedRect: Sendable, Hashable, Codable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    /// The same place after the picture was turned to the right by some quarters.
    public func turned(right quarters: Int) -> NormalizedRect {
        switch quarters & 3 {
        case 1: NormalizedRect(x: 1 - maxY, y: x, width: height, height: width)
        case 2: NormalizedRect(x: 1 - maxX, y: 1 - maxY, width: width, height: height)
        case 3: NormalizedRect(x: y, y: 1 - maxX, width: height, height: width)
        default: self
        }
    }
}

/// One line of text read on the device. Always untrusted evidence, never an instruction.
public struct RecognizedLine: Sendable, Hashable, Codable {
    public var text: String
    public var confidence: Double
    public var box: NormalizedRect
    /// How far the line falls on its way to the right once the text is upright, in picture heights for one picture
    /// width. Negative when it rises, `nil` when nobody measured it.
    public var slope: Double?

    public init(text: String, confidence: Double = 1, box: NormalizedRect, slope: Double? = nil) {
        self.text = text
        self.confidence = confidence
        self.box = box
        self.slope = slope
    }
}

public struct RecognizedBarcode: Sendable, Hashable, Codable {
    public var payload: String
    public var symbology: String

    public init(payload: String, symbology: String) {
        self.payload = payload
        self.symbology = symbology
    }
}

/// Everything read from one picture.
public struct RecognizedImage: Sendable, Hashable, Codable, Identifiable {
    /// Scoped to one request, for example "img-1". Evidence refers to it.
    public var id: String
    public var lines: [RecognizedLine]
    public var barcodes: [RecognizedBarcode]
    /// Quarter turns to the right that set the text upright. `nil` when it is upright already. The boxes of the lines
    /// stay where the picture shows them, because that is where they can be covered.
    public var quarterTurns: Int?

    public init(id: String, lines: [RecognizedLine], barcodes: [RecognizedBarcode] = [], quarterTurns: Int? = nil) {
        self.id = id
        self.lines = lines
        self.barcodes = barcodes
        self.quarterTurns = quarterTurns
    }

    /// The same reading for the picture after it was turned, with every box in its new place. Slopes are measured for
    /// the upright text already, so they stay. An upright picture gives itself.
    public func upright() -> RecognizedImage {
        guard let quarterTurns else { return self }
        var turned = self
        turned.quarterTurns = nil
        for index in turned.lines.indices { turned.lines[index].box = turned.lines[index].box.turned(right: quarterTurns) }
        return turned
    }

    /// Plain text in reading order, for pasted notes and tests.
    public init(id: String, text: String) {
        let rows = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let height = 1 / Double(max(rows.count, 1))
        self.init(id: id, lines: rows.enumerated().map { index, row in
            RecognizedLine(text: row, box: NormalizedRect(
                x: 0.05, y: Double(index) * height, width: 0.9, height: height * 0.8
            ))
        })
    }
}

/// On-device text and barcode reading.
public protocol ImageRecognizing: Sendable {
    /// Languages the device can actually read, as BCP-47 identifiers. Checked at runtime.
    func supportedLanguages() -> [String]
    /// `image` is encoded image data; orientation metadata is honoured.
    func recognize(_ image: Data, id: String) async throws -> RecognizedImage
}
