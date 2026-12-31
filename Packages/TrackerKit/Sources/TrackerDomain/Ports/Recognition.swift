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
}

/// One line of text read on the device. Always untrusted evidence, never an instruction.
public struct RecognizedLine: Sendable, Hashable, Codable {
    public var text: String
    public var confidence: Double
    public var box: NormalizedRect

    public init(text: String, confidence: Double = 1, box: NormalizedRect) {
        self.text = text
        self.confidence = confidence
        self.box = box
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

    public init(id: String, lines: [RecognizedLine], barcodes: [RecognizedBarcode] = []) {
        self.id = id
        self.lines = lines
        self.barcodes = barcodes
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
