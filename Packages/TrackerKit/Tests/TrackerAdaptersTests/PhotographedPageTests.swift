import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
@testable import TrackerDomain
import UniformTypeIdentifiers
@testable import TrackerAdapters

/// A printed page on a table, seen by a phone. Drawn, so that no real photo is needed.
struct PhotographedPage {
    var lines: [Drawing.Line]
    /// Pixels of the page itself.
    var width = 1500.0, height = 1100.0

    /// - Parameters:
    ///   - side: Degrees the camera stands to the side of the page.
    ///   - share: Part of the frame the page takes.
    ///   - bend: How far the middle of a can hangs below its sides, as a share of the width.
    func photo(
        side: Double = 0, roll: Double = 0, bend: Double = 0, share: Double = 0.92, orientation: CGImagePropertyOrientation = .up,
        size: (width: Int, height: Int) = (1600, 1200)
    ) -> Data {
        let page = Drawing.pixels(width: Int(width), height: Int(height), lines)
        let frame = Self.context(size.width, size.height)
        frame.setFillColor(CGColor(gray: 0.72, alpha: 1))
        frame.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        frame.interpolationQuality = .high
        let w = Double(size.width), h = Double(size.height), fit = min(w / width, h / height) * share, angle = side * .pi / 180
        frame.translateBy(x: w / 2, y: h / 2)
        frame.rotate(by: roll * .pi / 180)
        // Strips three pixels wide, each at its own distance from the camera.
        for x in stride(from: 0.0, to: width, by: 3) {
            func seen(_ x: Double) -> (x: Double, scale: Double) {
                let across = (x - width / 2) * fit / w, scale = 1.33 / (1.33 + across * sin(angle))
                return (across * cos(angle) * scale * w, scale)
            }
            let left = seen(x), right = seen(x + 3), tall = height * fit * left.scale
            let off = (x - width / 2) / (width / 2), rise = bend * width * fit * (off * off - 0.5)
            guard let strip = page.cropping(to: CGRect(x: x, y: 0, width: 3, height: height)) else { continue }
            frame.draw(strip, in: CGRect(x: left.x, y: rise - tall / 2, width: right.x - left.x + 0.6, height: tall))
        }
        let upright = frame.makeImage()!
        return Drawing.encoded(orientation == .up ? upright : Self.turned(upright, orientation))
    }

    static func context(_ width: Int, _ height: Int) -> CGContext {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
    }

    /// The pixels as a phone stores them that did not notice how it was held.
    private static func turned(_ image: CGImage, _ orientation: CGImagePropertyOrientation) -> CGImage {
        let quarters: Double = switch orientation {
        case .right: 1
        case .down: 2
        case .left: 3
        default: 0
        }
        let isSideways = quarters == 1 || quarters == 3
        let width = isSideways ? image.height : image.width, height = isSideways ? image.width : image.height
        let context = context(width, height)
        context.translateBy(x: Double(width) / 2, y: Double(height) / 2)
        context.rotate(by: -quarters * .pi / 2)
        context.draw(image, in: CGRect(x: -Double(image.width) / 2, y: -Double(image.height) / 2, width: Double(image.width), height: Double(image.height)))
        return context.makeImage()!
    }
}

@Suite(.serialized) struct PhotographedPageTests {
    private static let dishes = [
        ("Скляна курка", "Курка, соус, кунжут", 350, 239), ("Плов з бараниною", "Рис, баранина, морква", 300, 189),
        ("Борщ український", "Буряк, капуста, картопля", 320, 145), ("Сібас на грилі", "Сібас, лимон, зелень", 350, 420),
        ("Салат грецький", "Томати, огірки, маслини", 250, 175),
    ]
    private static let table = [
        ("Енергія", "1650 кДж", "495 кДж"), ("", "394 ккал", "118 ккал"), ("Жири", "25,3 г", "7,6 г"), ("з них насичені", "12,4 г", "3,7 г"),
        ("Вуглеводи", "35,3 г", "10,6 г"), ("з них цукри", "21,0 г", "6,3 г"), ("Білки", "6,3 г", "1,9 г"), ("Сіль", "0,52 г", "0,16 г"),
    ]

    private static let menu: PhotographedPage = {
        var lines: [Drawing.Line] = []
        for (index, dish) in dishes.enumerated() {
            let top = 90 + Double(index) * 200
            lines += [
                .init(text: dish.0, x: 120, y: top, size: 40), .init(text: dish.1, x: 120, y: top + 54, size: 32),
                .init(text: "\(dish.2) г", x: 120, y: top + 100, size: 34), .init(text: "\(dish.3) ₴", x: 1150, y: top, size: 40),
            ]
        }
        return PhotographedPage(lines: lines)
    }()

    private static let label: PhotographedPage = {
        var lines: [Drawing.Line] = [
            .init(text: "Млинці з маком", x: 120, y: 90, size: 54), .init(text: "Поживна цінність", x: 120, y: 200, size: 38),
            .init(text: "на 100 г", x: 850, y: 200, size: 38), .init(text: "на порцію 30 г", x: 1130, y: 200, size: 38),
        ]
        for (index, row) in table.enumerated() {
            let top = 280 + Double(index) * 58
            lines += [.init(text: row.0, x: 120, y: top, size: 36), .init(text: row.1, x: 850, y: top, size: 36), .init(text: row.2, x: 1190, y: top, size: 36)]
        }
        return PhotographedPage(lines: lines.filter { !$0.text.isEmpty })
    }()

    private func read(_ photo: Data) async throws -> RecognizedImage { try await VisionRecognizer().recognize(photo, id: "img-1") }

    private func prices(_ image: RecognizedImage) -> [String: Rational] {
        Dictionary(MenuParser.parse([image]).dishes.compactMap { dish in dish.price.map { (dish.name, $0.amount) } }, uniquingKeysWith: { first, _ in first })
    }

    private func facts(_ image: RecognizedImage) -> [[Rational]] {
        let panels = LabelParser.read([image]).first?.panels ?? []
        return panels.map { panel in panel.facts.compactMap(\.value) }
    }

    private static let expectedPrices = Dictionary(uniqueKeysWithValues: dishes.map { ($0.0, Rational($0.3)) })
    private static let expectedFacts: [[Rational]] = [[1650, 394, "25.3", "12.4", "35.3", 21, "6.3", "0.52"], [495, 118, "7.6", "3.7", "10.6", "6.3", "1.9", "0.16"]]

    /// The page is never quite level, and the phone never straight above it.
    @Test(arguments: [(0.0, 1.5, 0.0), (0, 6, 0), (0, -6, 0), (25, 0, 0), (-25, 3, 0), (0, 2, 0.05)])
    func pricesStayWithTheirDishes(side: Double, roll: Double, bend: Double) async throws {
        #expect(prices(try await read(Self.menu.photo(side: side, roll: roll, bend: bend))) == Self.expectedPrices)
    }

    @Test(arguments: [(0.0, -4.0, 0.0), (16, 0, 0), (25, 0, 0), (-25, 0, 0), (0, 0, 0.07)])
    func valuesStayWithTheirNutrients(side: Double, roll: Double, bend: Double) async throws {
        #expect(facts(try await read(Self.label.photo(side: side, roll: roll, bend: bend))) == Self.expectedFacts)
    }

    /// The tail of a "g" hangs below the line in every value. It is no slope.
    @Test func lettersWithTailsDoNotTiltThePage() async throws {
        let rows = [("Energy", "207 kcal"), ("Fat", "11.5 g"), ("of which saturates", "4.6 g"), ("Carbohydrate", "23.9 g"), ("of which sugars", "7.2 g"),
                    ("Protein", "1.9 g"), ("Salt", "1.5 g")]
        var lines = [Drawing.Line(text: "Nutrition information", x: 100, y: 100, size: 36), .init(text: "per 100 g", x: 800, y: 100, size: 36)]
        for (index, row) in rows.enumerated() {
            let y = 180 + Double(index) * 58
            lines += [.init(text: row.0, x: 100, y: y, size: 36), .init(text: row.1, x: 800, y: y, size: 36)]
        }
        #expect(facts(try await read(Drawing.picture(width: 1500, height: 700, lines))) == [[207, "11.5", "4.6", "23.9", "7.2", "1.9", "1.5"]])
    }

    /// On a page that is flat already, straightening must not change anything.
    @Test func aNameOnTwoLinesStaysOneName() async throws {
        let front = Drawing.picture(width: 900, height: 1200, [
            .init(text: "Риба в томатному", x: 60, y: 220, size: 78), .init(text: "соусі", x: 60, y: 313, size: 78),
            .init(text: "з овочами", x: 60, y: 480, size: 52), .init(text: "Маса нетто 500 г", x: 60, y: 1060, size: 46),
        ])
        #expect(LabelParser.read([try await read(front)]).first?.names.first?.text == "Риба в томатному соусі")
    }

    /// Price and size under the description, as delivery apps show them.
    @Test func aFlatScreenshotLeavesNoPriceOpen() async throws {
        let lines = Self.dishes.enumerated().flatMap { index, dish -> [Drawing.Line] in
            let top = 34 + Double(index) * 300
            return [
                .init(text: dish.0, x: 40, y: top, size: 44), .init(text: dish.1, x: 40, y: top + 66, size: 32), .init(text: "зелень", x: 40, y: top + 104, size: 32),
                .init(text: "\(dish.2) г", x: 40, y: top + 172, size: 34), .init(text: "\(dish.3) ₴", x: 220, y: top + 170, size: 38),
            ]
        }
        #expect(prices(try await read(Drawing.picture(width: 1000, height: 1500, lines))) == Self.expectedPrices)
    }

    /// Taken from above, the phone often does not know how it was held.
    @Test(arguments: [CGImagePropertyOrientation.right, .down, .left])
    func aTurnedPhotoIsReadLikeAnUprightOne(orientation: CGImagePropertyOrientation) async throws {
        let image = try await read(Self.label.photo(orientation: orientation))
        #expect(facts(image) == Self.expectedFacts)
        // The boxes are where the picture shows the text, so covering a line covers that line.
        let name = try #require(image.lines.first { $0.text == "Млинці з маком" })
        let place = image.upright().lines.first { $0.text == name.text }?.box
        #expect(image.quarterTurns == [.right: 3, .down: 2, .left: 1][orientation])
        #expect(orientation == .down ? name.box.midY > 0.7 && name.box.midX > 0.5 : name.box.height > name.box.width)
        #expect(place.map { $0.y < 0.25 && $0.x < 0.3 } == true)
    }

    /// The pack takes a third of the frame, and nobody tells the person to come closer.
    @Test func smallPrintInTheMiddleOfAPhotoIsRead() async throws {
        #expect(facts(try await read(Self.label.photo(share: 0.42, size: (2400, 1800)))) == Self.expectedFacts)
        #expect(prices(try await read(Self.menu.photo(roll: 2, share: 0.42, size: (2400, 1800)))) == Self.expectedPrices)
    }

    /// "2,5 г" right next to "12,5 г" is a value of its own.
    @Test func similarValuesCloseTogetherAreBothKept() async throws {
        let rows = [("Поживна цінність", "100 г", "30 г"), ("Енергія, ккал", "375", "113"), ("Білки", "72 г", "22 г"), ("Жири", "12,5 г", "2,5 г")]
        let lines = rows.enumerated().flatMap { index, row in
            [row.0, row.1, row.2].enumerated().map { column, text in
                Drawing.Line(text: text, x: 500 + [0.0, 430, 580][column], y: 300 + Double(index) * 65, size: 40)
            }
        }
        let image = try await read(Drawing.picture(width: 2000, height: 900, lines))
        #expect(image.lines.map(\.text).filter { $0.hasSuffix("2,5 г") }.sorted() == ["12,5 г", "2,5 г"])
    }
}
