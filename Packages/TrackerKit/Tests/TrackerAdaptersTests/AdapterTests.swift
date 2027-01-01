import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import TrackerDomain
import UniformTypeIdentifiers
@testable import TrackerAdapters

/// Draws synthetic packaging and menus, so recognition is tested on real pixels without anyone's photos.
enum Drawing {
    struct Line { let text: String, x: Double, y: Double, size: Double }

    static func picture(width: Int, height: Int, _ lines: [Line]) -> Data { encoded(pixels(width: width, height: height, lines)) }

    static func pixels(width: Int, height: Int, _ lines: [Line]) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for line in lines {
            let font = CTFontCreateWithName("Helvetica" as CFString, line.size, nil)
            let text = NSAttributedString(string: line.text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
            ])
            context.textPosition = CGPoint(x: line.x, y: Double(height) - line.y - line.size)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        return context.makeImage()!
    }

    static func encoded(_ image: CGImage) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}

@Suite struct VisionRecognizerTests {
    private let recognizer = VisionRecognizer()

    @Test func readsAUkrainianLabelFromPixels() async throws {
        let picture = Drawing.picture(width: 900, height: 640, [
            .init(text: "Поживна цінність на 100 г", x: 40, y: 40, size: 40),
            .init(text: "Енергетична цінність 544 кДж / 130 ккал", x: 40, y: 130, size: 34),
            .init(text: "Білки 5,2 г", x: 40, y: 200, size: 34),
            .init(text: "Жири 8,1 г", x: 40, y: 270, size: 34),
            .init(text: "Вуглеводи 8,3 г", x: 40, y: 340, size: 34),
            .init(text: "Маса нетто 500 г", x: 40, y: 440, size: 34),
        ])
        let result = try await recognizer.recognize(picture, id: "img-1")
        #expect(result.id == "img-1")
        let text = result.lines.map(\.text).joined(separator: "\n")
        for expected in ["130", "5,2", "8,1", "8,3", "500", "ккал"] { #expect(text.contains(expected), "\(expected) in \(text)") }
        // Reading order from top to bottom.
        #expect(result.lines.first?.text.contains("100") == true)
        #expect(result.lines.last?.text.contains("500") == true)
    }

    @Test func smallPrintOnALongScreenshotIsStillRead() async throws {
        let rows = (0..<40).map { row in
            Drawing.Line(text: "Страва номер \(row + 1)  \(200 + row) ₴", x: 40, y: 60 + Double(row) * 100, size: 26)
        }
        let result = try await recognizer.recognize(Drawing.picture(width: 780, height: 4100, rows), id: "img-1")
        let prices = Set((0..<40).filter { row in result.lines.contains { $0.text.contains(String(200 + row)) } })
        #expect(prices.count >= 39, "read \(prices.count) of 40 rows")
        // The overlap of two parts must not double a dish.
        #expect(result.lines.filter { $0.text.contains("Страва") }.count <= 41)
        for (above, below) in zip(result.lines, result.lines.dropFirst()) { #expect(above.box.y <= below.box.y) }
    }

    @Test func dataThatIsNotAPictureIsAnError() async {
        await #expect(throws: RecognitionError.self) { try await recognizer.recognize(Data("text".utf8), id: "img-1") }
    }

    @Test func ukrainianAndPolishAreSupportedHere() {
        let languages = recognizer.supportedLanguages()
        #expect(languages.contains("uk-UA"))
        #expect(languages.contains("pl-PL"))
    }
}
