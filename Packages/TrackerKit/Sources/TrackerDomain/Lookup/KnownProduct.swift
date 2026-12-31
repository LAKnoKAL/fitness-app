import Foundation

/// Barcode typed in, scanned, or found in a picture.
public enum PackageBarcode {
    /// The form all codes are compared and saved in. `nil` for a wrong length or check digit: a QR code may hold a ticket
    /// or an address, and one mistyped digit is another product.
    public static func normalized(_ text: String) -> String? { ProductCode.normalized(text) }
}

/// A product this phone already knows by its barcode.
public struct KnownProduct: Sendable, Hashable {
    public let food: FoodSnapshot
    public let link: ComponentLink?
    /// Set for the product by hand, or what was eaten of it the last two times.
    public let usualQuantity: EnteredQuantity?
    /// The country the values are from, when it is not the one asked for. The recipe there can differ.
    public let otherMarket: String?

    /// The library first, then what was eaten in the last months. `market` is where the person shops now.
    public static func find(
        _ text: String, market: String? = nil, before now: Date, in reader: RecordReading
    ) throws -> KnownProduct? {
        guard let barcode = PackageBarcode.normalized(text) else { return nil }
        func isElsewhere(_ food: FoodSnapshot) -> Bool { market != nil && food.source.market != nil && food.source.market != market }

        let window = now.addingTimeInterval(-180 * 86_400)..<now.addingTimeInterval(86_400)
        let eaten = try reader.fetch(MealEntry.self, RecordQuery(instants: window)).map(\.value)
            .filter { $0.state == .consumed }.sorted { $0.instant > $1.instant }.flatMap(\.components)
        let items = try reader.fetch(FoodItem.self, RecordQuery(statuses: [barcode])).map(\.value)
        if let item = items.first(where: { !isElsewhere($0.snapshot) }) ?? items.first {
            let link = ComponentLink.food(item.id)
            return KnownProduct(
                food: item.snapshot, link: link,
                usualQuantity: item.defaultQuantity ?? usualQuantity(in: eaten.filter { $0.link == link || $0.food.barcode == barcode }),
                otherMarket: isElsewhere(item.snapshot) ? item.snapshot.source.market : nil
            )
        }
        let same = eaten.filter { $0.food.barcode == barcode }
        return same.first.map {
            KnownProduct(
                food: $0.food, link: $0.link?.batchID == nil ? $0.link : nil, usualQuantity: usualQuantity(in: same),
                otherMarket: isElsewhere($0.food) ? $0.food.source.market : nil
            )
        }
    }

    /// The same scoop every morning. Another amount once is enough to ask again, and so is one judged from a picture.
    private static func usualQuantity(in eaten: [MealComponent]) -> EnteredQuantity? {
        let latest = eaten.prefix(2).filter {
            $0.portion.resolved != nil && $0.portion.deductions.isEmpty && $0.portion.evidence.source != .visualEstimate
        }.map(\.portion.entered)
        guard latest.count == 2, latest[0].value * latest[0].fraction == latest[1].value * latest[1].fraction,
              latest[0].unit == latest[1].unit, latest[0].fill == latest[1].fill else { return nil }
        return latest[0]
    }
}
