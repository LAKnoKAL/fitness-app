import AppKit
import CoreImage
import TrackerDomain

/// Labels and menus drawn by the computer. They show whether a change broke something. They say nothing about real photos:
/// the type is clean, the light is even, and nobody's hand shakes.
enum Drawn {
    enum Condition: String, CaseIterable {
        case sharp, blurred, tilted
        /// The phone is held to the side, and the pack bends.
        case bent
    }

    /// Writes one folder per case, the way real cases are stored.
    static func write(to folder: URL) throws {
        for condition in Condition.allCases {
            for (language, words) in Words.all {
                for number in 0..<2 {
                    var random = Random(seed: UInt64(number * 31 + language.count * 7) + UInt64(language.utf8.first ?? 0))
                    for (kind, drawing) in [("label", label(words, &random)), ("menu", menu(words, &random))] {
                        var item = drawing.item
                        (item.language, item.condition) = (language, condition.rawValue)
                        let place = folder.appending(path: "\(kind)-\(language)-\(condition.rawValue)-\(number + 1)", directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                        try photo(of: drawing.page, condition, number).write(to: place.appending(path: "photo.jpg"))
                        try JSONEncoder().encode(item).write(to: place.appending(path: "case.json"))
                    }
                }
            }
        }
    }

    /// The same numbers every time, so that two runs can be compared.
    struct Random: RandomNumberGenerator {
        private var state: UInt64
        init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 77 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var bits = (state ^ (state >> 30)) &* 0xBF58_476D_1CE4_E5B9
            bits = (bits ^ (bits >> 27)) &* 0x94D0_49BB_1331_11EB
            return bits ^ (bits >> 31)
        }
    }

    // MARK: What is drawn

    private struct Words: Sendable {
        let rows: [(NutrientID, String)]
        let product, table, hundred, content, gram, kilocalories: String
        let dishes: [(name: String, details: String, hasDairy: Bool)]
        let soldOut, currency: String

        static let all: [(String, Words)] = [
            ("uk", Words(
                rows: [(.energy, "Енергетична цінність"), (.fat, "Жири"), (.saturatedFat, "з них насичені"), (.carbohydrate, "Вуглеводи"),
                       (.sugars, "з них цукри"), (.protein, "Білки"), (.salt, "Сіль")],
                product: "Вівсяне печиво", table: "Поживна цінність", hundred: "на 100 г", content: "Маса нетто", gram: "г", kilocalories: "ккал",
                dishes: [("Скляна курка", "Курка, соус, кунжут", false), ("Борщ український", "Буряк, капуста, сметана", true),
                         ("Сібас на грилі", "Сібас, лимон, зелень", false), ("Паста з грибами", "Паста, гриби, вершки", true),
                         ("Рис з овочами", "Рис, броколі, морква", false), ("Плов з бараниною", "Рис, баранина, морква", false)],
                soldOut: "Немає в наявності", currency: "₴"
            )),
            ("en", Words(
                rows: [(.energy, "Energy"), (.fat, "Fat"), (.saturatedFat, "of which saturates"), (.carbohydrate, "Carbohydrate"),
                       (.sugars, "of which sugars"), (.protein, "Protein"), (.salt, "Salt")],
                product: "Oat biscuits", table: "Nutrition information", hundred: "per 100 g", content: "Net weight", gram: "g", kilocalories: "kcal",
                dishes: [("Glazed chicken", "Chicken, sauce, sesame", false), ("Beetroot soup", "Beetroot, cabbage, sour cream", true),
                         ("Grilled sea bass", "Sea bass, lemon, herbs", false), ("Mushroom pasta", "Pasta, mushrooms, cream", true),
                         ("Rice with vegetables", "Rice, broccoli, carrot", false), ("Lamb pilaf", "Rice, lamb, carrot", false)],
                soldOut: "Sold out", currency: "£"
            )),
            ("pl", Words(
                rows: [(.energy, "Wartość energetyczna"), (.fat, "Tłuszcz"), (.saturatedFat, "w tym nasycone"), (.carbohydrate, "Węglowodany"),
                       (.sugars, "w tym cukry"), (.protein, "Białko"), (.salt, "Sól")],
                product: "Ciastka owsiane", table: "Wartość odżywcza", hundred: "w 100 g", content: "Masa netto", gram: "g", kilocalories: "kcal",
                dishes: [("Kurczak w sosie", "Kurczak, sos, sezam", false), ("Barszcz czerwony", "Buraki, kapusta, śmietana", true),
                         ("Okoń z grilla", "Okoń, cytryna, zioła", false), ("Makaron z grzybami", "Makaron, grzyby, śmietanka", true),
                         ("Ryż z warzywami", "Ryż, brokuły, marchew", false), ("Pilaw z jagnięciną", "Ryż, jagnięcina, marchew", false)],
                soldOut: "Niedostępne", currency: "zł"
            )),
        ]
    }

    private struct Page {
        struct Text { let text: String, x: CGFloat, top: CGFloat, size: CGFloat, isBold: Bool }
        static let width: CGFloat = 1500
        var texts: [Text] = [], height: CGFloat = 100
        mutating func add(_ text: String, x: CGFloat, top: CGFloat, size: CGFloat, isBold: Bool = false) {
            texts.append(Text(text: text, x: x, top: top, size: size, isBold: isBold))
            height = max(height, top + size * 3)
        }
    }

    private static func label(_ words: Words, _ random: inout Random) -> (page: Page, item: Case) {
        func tenths(_ range: ClosedRange<Int>) -> Rational { Rational(Int.random(in: range, using: &random), 10) }
        let fat = tenths(21...260), carbohydrate = tenths(180...520), protein = tenths(18...240)
        let values: [NutrientID: Rational] = [
            .energy: (fat * 9 + carbohydrate * 4 + protein * 4).rounded(places: 0), .fat: fat, .saturatedFat: (fat * "0.4").rounded(places: 1),
            .carbohydrate: carbohydrate, .sugars: (carbohydrate * "0.3").rounded(places: 1), .protein: protein, .salt: tenths(2...18),
        ]
        let size = CGFloat(Int.random(in: 34...42, using: &random)), pitch = size * 1.6, column: CGFloat = 800
        let weight = Int.random(in: 4...20, using: &random) * 50
        var page = Page(), top: CGFloat = 250
        page.add(words.product, x: 100, top: 60, size: size * 1.6, isBold: true)
        page.add(words.table, x: 100, top: 170, size: size, isBold: true)
        page.add(words.hundred, x: column, top: 170, size: size, isBold: true)
        for (nutrient, name) in words.rows {
            guard let value = values[nutrient] else { continue }
            page.add(name, x: 100, top: top, size: size)
            page.add(value.text(places: nutrient == .energy ? 0 : 1) + " " + (nutrient == .energy ? words.kilocalories : words.gram), x: column, top: top, size: size)
            top += pitch
        }
        page.add("\(words.content) \(weight) \(words.gram)", x: 100, top: top + pitch / 2, size: size)
        var truth = Case.Label(name: .printed(words.product), basis: .printed("100 g"), netContent: .printed("\(weight) g"))
        truth.values = Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, .some($0.value)) })
        // Not on the pack. A value here would be invented.
        truth.values[NutrientID.fiber.rawValue] = .some(nil)
        return (page, Case(kind: .label, photos: ["photo.jpg"], language: "", condition: "", source: "drawn", label: truth))
    }

    private static func menu(_ words: Words, _ random: inout Random) -> (page: Page, item: Case) {
        let size = CGFloat(Int.random(in: 36...42, using: &random)), gone = Int.random(in: 0..<words.dishes.count, using: &random)
        var page = Page(), top: CGFloat = 80, truth: [Case.Dish] = []
        for (index, dish) in words.dishes.enumerated() {
            let price = Int.random(in: 12...48, using: &random) * (words.currency == "₴" ? 10 : 1), weight = Int.random(in: 20...60, using: &random) * 10 + 5
            page.add(dish.name, x: 100, top: top, size: size, isBold: true)
            page.add("\(price) \(words.currency)", x: 1200, top: top, size: size, isBold: true)
            page.add(dish.details, x: 100, top: top + size * 1.5, size: size * 0.85)
            page.add("\(weight) \(words.gram)", x: 100, top: top + size * 2.8, size: size * 0.85)
            if index == gone { page.add(words.soldOut, x: 420, top: top + size * 2.8, size: size * 0.85) }
            truth.append(Case.Dish(
                name: dish.name, price: .printed(Rational(price)), weight: .printed(Rational(weight)), isSoldOut: index == gone, hasDairy: dish.hasDairy
            ))
            top += size * 5.4
        }
        return (page, Case(kind: .menu, photos: ["photo.jpg"], language: "", condition: "", source: "drawn", menu: truth))
    }

    // MARK: The photo

    private static let context = CIContext()

    private static func photo(of page: Page, _ condition: Condition, _ number: Int) throws -> Data {
        let sign: CGFloat = number.isMultiple(of: 2) ? 1 : -1
        var image = drawing(of: page)
        if condition == .bent { image = bent(image, by: 0.02 * sign) }
        let area = image.extent, table = area.insetBy(dx: -120, dy: -120)
        switch condition {
        case .sharp, .blurred: break
        case .tilted: image = image.transformed(by: CGAffineTransform(rotationAngle: sign * 4 * .pi / 180))
        case .bent:
            // The far side of the page looks smaller.
            let shrink = area.height * 0.06, near = sign > 0 ? shrink : 0, far = sign > 0 ? 0 : shrink
            image = image.applyingFilter("CIPerspectiveTransform", parameters: [
                "inputTopLeft": CIVector(x: area.minX, y: area.maxY - near), "inputTopRight": CIVector(x: area.maxX, y: area.maxY - far),
                "inputBottomLeft": CIVector(x: area.minX, y: area.minY + near), "inputBottomRight": CIVector(x: area.maxX, y: area.minY + far),
            ])
        }
        image = image.composited(over: CIImage(color: CIColor(red: 0.7, green: 0.66, blue: 0.6)).cropped(to: table)).cropped(to: table)
        if condition == .blurred { image = image.clampedToExtent().applyingGaussianBlur(sigma: 2.2).cropped(to: table) }
        guard let picture = context.createCGImage(image, from: table),
              let data = NSBitmapImageRep(cgImage: picture).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    private static func drawing(of page: Page) -> CIImage {
        let image = NSImage(size: NSSize(width: Page.width, height: page.height), flipped: true) { area in
            NSColor.white.setFill()
            area.fill()
            for item in page.texts {
                let font = NSFont.systemFont(ofSize: item.size, weight: item.isBold ? .semibold : .regular)
                (item.text as NSString).draw(at: NSPoint(x: item.x, y: item.top), withAttributes: [.font: font, .foregroundColor: NSColor.black])
            }
            return true
        }
        let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(Page.width), pixelsHigh: Int(page.height), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: representation)
        image.draw(in: NSRect(x: 0, y: 0, width: Page.width, height: page.height))
        NSGraphicsContext.restoreGraphicsState()
        return CIImage(cgImage: representation.cgImage!)
    }

    /// Strips of the picture are moved up and down, the way a soft pack rises and falls.
    private static func bent(_ image: CIImage, by share: CGFloat) -> CIImage {
        let area = image.extent, step: CGFloat = 4
        return stride(from: area.minX, to: area.maxX, by: step).reduce(CIImage(color: .white).cropped(to: area)) { page, x in
            let rise = share * area.width * sin((x - area.minX) / area.width * .pi)
            return image.cropped(to: CGRect(x: x, y: area.minY, width: step, height: area.height))
                .transformed(by: CGAffineTransform(translationX: 0, y: rise)).composited(over: page)
        }.cropped(to: area)
    }
}
