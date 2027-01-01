import Foundation
import Testing
@testable import TrackerDomain

/// Looks at a straight page the way a phone does and returns what text recognition would: boxes in the photo and the slope of
/// every line, each a little off.
struct Camera: CustomTestStringConvertible {
    /// Degrees to the side, and degrees the phone is tilted.
    var side = 0.0, roll = 0.0
    /// How far the middle of a can hangs below its sides, as a share of the width.
    var bend = 0.0
    var turns = 0
    /// Height of the waves of a soft pack, as a share of the width, and where they begin. They run differently at the bottom.
    var wave = 0.0, phase = 0.0

    var testDescription: String { "side \(side)°, roll \(roll)°, bend \(bend), turned \(turns), wave \(wave) from \(phase)" }

    /// Photos are taken in 4:3.
    private static let height = 0.75

    private func seen(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        let distance = 1.33, angle = side * .pi / 180, tilt = roll * .pi / 180
        let across = x - 0.5, down = (y - 0.5) * Self.height + bend * (1 - 4 * across * across) + wave * sin(7.5 * x + phase + 2 * y)
        let scale = distance / (distance + across * sin(angle)), u = across * cos(angle) * scale, v = down * scale
        return (0.5 + u * cos(tilt) - v * sin(tilt), 0.5 + (u * sin(tilt) + v * cos(tilt)) / Self.height)
    }

    func picture(of page: RecognizedImage, seed: UInt64 = 1) -> RecognizedImage {
        var random = SeededRandom(seed)
        var picture = page
        for index in picture.lines.indices {
            let box = page.lines[index].box
            let corners = [(box.x, box.y), (box.maxX, box.y), (box.x, box.maxY), (box.maxX, box.maxY)].map { seen($0.0, $0.1) }
            let left = corners.map(\.x).min() ?? 0, right = corners.map(\.x).max() ?? 0
            let top = corners.map(\.y).min() ?? 0, bottom = corners.map(\.y).max() ?? 0
            let start = seen(box.x, box.midY), end = seen(box.maxX, box.midY)
            let rise = end.y - start.y + Double.random(in: -0.001...0.001, using: &random)
            let upright = NormalizedRect(x: left, y: top, width: right - left, height: bottom - top)
            picture.lines[index].box = upright.turned(right: -turns)
            picture.lines[index].slope = rise / (end.x - start.x)
        }
        picture.quarterTurns = turns == 0 ? nil : turns
        return picture
    }
}

@Suite struct PageSlantTests {
    static let cameras = [
        Camera(), Camera(roll: 1.5), Camera(roll: -1.5), Camera(roll: 6), Camera(roll: -6), Camera(side: 12), Camera(side: -12), Camera(side: 25),
        Camera(side: -25), Camera(side: 20, roll: 5), Camera(side: 20, roll: -5), Camera(bend: 0.04), Camera(roll: 3, bend: 0.05), Camera(side: 15, bend: -0.03),
        Camera(turns: 1), Camera(turns: 2), Camera(roll: 4, turns: 3), Camera(side: 20, turns: 1),
    ]

    @Test(arguments: cameras, MenuPage.Layout.allCases)
    func everyPriceStaysWithItsDish(camera: Camera, layout: MenuPage.Layout) {
        let samples = Array(MenuSample.dishes.prefix(5)), page = MenuSample.page(samples, layout)
        let dishes = MenuParser.parse([camera.picture(of: page.screenshots(1, height: page.cursor + 100)[0])]).dishes
        #expect(dishes.map(\.name) == samples.map(\.name))
        #expect(dishes.map(\.details) == samples.map(\.details))
        #expect(dishes.map { $0.price.map { $0.amount.canonicalText + " ₴" } } == samples.map(\.price))
        #expect(dishes.map { $0.availability == .soldOut } == samples.map { $0.soldOut != nil })
    }

    /// A printed list without any space between the dishes. A shift by one row would look just as tidy.
    @Test(arguments: cameras)
    func aDenseListHasNoWrongPrice(camera: Camera) {
        let lines = MenuSample.dishes.enumerated().flatMap { index, dish in
            let y = 0.1 + Double(index) * 0.045
            return [
                RecognizedLine(text: dish.name, box: NormalizedRect(x: 0.08, y: y, width: 0.012 * Double(dish.name.count), height: 0.026)),
                RecognizedLine(text: dish.price ?? "", box: NormalizedRect(x: 0.86, y: y, width: 0.07, height: 0.026)),
            ]
        }
        let dishes = MenuParser.parse([camera.picture(of: RecognizedImage(id: "a", lines: lines))]).dishes
        #expect(dishes.map(\.name) == MenuSample.dishes.map(\.name))
        #expect(dishes.map { $0.price.map { $0.amount.canonicalText + " ₴" } } == MenuSample.dishes.map(\.price))
    }

    @Test(arguments: cameras)
    func everyValueStaysWithItsNutrient(camera: Camera) throws {
        let reading = try #require(LabelParser.read([camera.picture(of: LabelPanelTests.polish.image())]).first)
        #expect(summary(of: reading) == LabelPanelTests.polishColumns)
        #expect(reading.unreadable.isEmpty && reading.conflicts.isEmpty)
    }

    static let creased = (0..<8).map { Camera(roll: Double($0 % 3 - 1) * 2, wave: 0.01, phase: Double($0) * 0.8) }

    /// A soft pack may leave a question open. It never gives a value to the next row.
    @Test(arguments: creased)
    func aCreasedPageAsksInsteadOfGuessing(camera: Camera) throws {
        let page = LabelPanelTests.polish.image(), straight = try #require(LabelParser.read([page]).first)
        let reading = try #require(LabelParser.read([camera.picture(of: page)]).first)
        for panel in reading.panels {
            let printed = try #require(straight.panels.first { $0.basis == panel.basis })
            for fact in panel.facts { #expect(printed.facts.contains { $0.nutrient == fact.nutrient && $0.value == fact.value }, "\(fact.nutrient)") }
        }
        let samples = Array(MenuSample.dishes.prefix(5)), menu = MenuSample.page(samples, .priceOnTheRight)
        for dish in MenuParser.parse([camera.picture(of: menu.screenshots(1, height: menu.cursor + 100)[0])]).dishes {
            guard let price = dish.price, let sample = samples.first(where: { $0.name == dish.name }) else { continue }
            #expect(price.amount.canonicalText + " ₴" == sample.price, "\(dish.name)")
        }
    }

    /// The boxes a person can tap to cover are the ones in the photo, sideways or not.
    @Test func turningBackGivesTheSamePicture() {
        let page = LabelPanelTests.polish.image()
        for turns in 1...3 {
            var turned = page
            for index in turned.lines.indices { turned.lines[index].box = turned.lines[index].box.turned(right: -turns) }
            turned.quarterTurns = turns
            let upright = turned.upright()
            #expect(upright.quarterTurns == nil && upright.lines.map(\.text) == page.lines.map(\.text))
            for (one, other) in zip(upright.lines, page.lines) {
                #expect(abs(one.box.x - other.box.x) + abs(one.box.y - other.box.y) + abs(one.box.width - other.box.width) < 1e-9)
            }
        }
        #expect(page.upright() == page)
    }

    @Test func readingsFromBeforeSlopesWereMeasuredStillOpen() throws {
        let old = #"{"id":"img-1","lines":[{"text":"Борщ","confidence":1,"box":{"x":0.1,"y":0.1,"width":0.2,"height":0.02}}],"barcodes":[]}"#
        let image = try JSONDecoder().decode(RecognizedImage.self, from: Data(old.utf8))
        #expect(image.lines[0].slope == nil && image.quarterTurns == nil && image.upright() == image)
    }

    // MARK: Values between two rows

    /// Halfway between "Жири" and "Вуглеводи" nobody can tell whose value it is.
    @Test func aValueBetweenTwoRowsIsAskedFor() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Поживна цінність"), (0.6, "на 100 г"))
        sheet.row((0.05, "Енергетична цінність"), (0.6, "130 ккал"))
        for (name, value) in [("Білки", "5,2 г"), ("Жири", "8,1 г"), ("Вуглеводи", "8,3 г"), ("Сіль", "1,1 г")] { sheet.row((0.05, name), (0.6, value)) }
        var image = sheet.image()
        for index in image.lines.indices where ["8,1 г", "8,3 г"].contains(image.lines[index].text) { image.lines[index].box.y += LabelSheet.pitch * 0.5 }
        let reading = try #require(LabelParser.read([image]).first)
        #expect(summary(of: reading) == ["100 g: energy 130 kcal, protein 5.2 g, salt 1.1 g"])
        #expect(flags(of: reading) == ["fat per 100 missingValue", "carbohydrate per 100 missingValue"])
        // A little off is still clear.
        for index in image.lines.indices where ["8,1 г", "8,3 г"].contains(image.lines[index].text) { image.lines[index].box.y -= LabelSheet.pitch * 0.3 }
        #expect(summary(of: try #require(LabelParser.read([image]).first)) == ["100 g: energy 130 kcal, protein 5.2 g, fat 8.1 g, carbohydrate 8.3 g, salt 1.1 g"])
    }

    @Test func aPriceBetweenTwoRowsOfAListIsUnclear() {
        func menu(_ shift: Double) -> [MenuDish] {
            let lines = MenuSample.dishes.prefix(6).enumerated().flatMap { index, dish in
                let y = 0.1 + Double(index) * 0.045
                return [
                    RecognizedLine(text: dish.name, box: NormalizedRect(x: 0.08, y: y, width: 0.012 * Double(dish.name.count), height: 0.026)),
                    RecognizedLine(text: dish.price ?? "", box: NormalizedRect(x: 0.86, y: y + shift, width: 0.07, height: 0.026)),
                ]
            }
            return MenuParser.parse([RecognizedImage(id: "a", lines: lines)]).dishes
        }
        let between = menu(0.0225)
        #expect(between.map(\.name) == MenuSample.dishes.prefix(6).map(\.name))
        // Below the last name there is only one to choose.
        #expect(between.map(\.unclearNumbers) == [[239], [345], [420], [145], [245], []] && between.dropLast().allSatisfy { $0.price == nil })
        #expect(menu(0.006).map { $0.price?.amount } == [239, 345, 420, 145, 245, 95])
    }
}
