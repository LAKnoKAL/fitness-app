import Foundation
@testable import TrackerDomain

/// Builds a picture the way text recognition returns it: one box for every cell or line of text.
struct LabelSheet {
    static let characterWidth = 0.011
    static let height = 0.022
    static let pitch = 0.034

    private(set) var lines: [RecognizedLine] = []
    private var y = 0.04

    /// A table row. Every cell starts at the given horizontal position.
    mutating func row(_ cells: (x: Double, text: String)...) {
        for cell in cells { add(cell.text, x: cell.x, height: Self.height) }
        y += Self.pitch
    }

    /// Lines of ordinary text below each other.
    mutating func text(_ lines: String..., x: Double = 0.05, scale: Double = 1) {
        for line in lines {
            add(line, x: x, height: Self.height * scale)
            y += Self.pitch * scale
        }
    }

    /// Empty space between two paragraphs.
    mutating func gap() { y += Self.pitch }

    private mutating func add(_ text: String, x: Double, height: Double) {
        let width = Self.characterWidth * height / Self.height * Double(text.count)
        lines.append(RecognizedLine(
            text: text, confidence: 1, box: NormalizedRect(x: x, y: y, width: width, height: height)
        ))
    }

    /// `tilt` moves the right edge down, as in a picture taken at an angle. The box of a tilted line is taller than its letters.
    func image(_ id: String = "img-1", tilt: Double = 0, barcode: String? = nil) -> RecognizedImage {
        let tilted = lines.map { line -> RecognizedLine in
            var line = line
            line.box.y += tilt * line.box.midX - abs(tilt) * line.box.width / 2
            line.box.height += abs(tilt) * line.box.width
            return line
        }
        return RecognizedImage(
            id: id, lines: tilted, barcodes: barcode.map { [RecognizedBarcode(payload: $0, symbology: "EAN-13")] } ?? []
        )
    }
}
