import Foundation

/// What the text in some pictures looks like. It only suggests a mode: the person sees the suggestion and can pick
/// another one.
public enum PictureContent: Sendable, Hashable {
    case label
    /// Several dishes with prices.
    case menu
    /// No label and no menu, most likely a plate.
    case other

    public init(_ images: [RecognizedImage]) {
        // First, because delivery apps print calories and protein next to each price.
        if MenuParser.parse(images).dishes.filter({ $0.price != nil }).count >= 3 {
            self = .menu
            return
        }
        let isLabel = LabelParser.read(images).contains { reading in
            !reading.barcodes.isEmpty || reading.panels.contains { panel in
                Set(panel.facts.map(\.nutrient)).intersection([.energy] + NutrientID.macros).count >= 2
            }
        }
        self = isLabel ? .label : .other
    }

    public var suggestedMode: AssistantMode {
        switch self {
        case .label: .label
        case .menu: .menu
        case .other: .log
        }
    }
}

extension ConversationContext {
    public struct EarlierEntry: Sendable, Hashable, Identifiable {
        public let meal: Versioned<MealEntry>
        public let component: MealComponent
        public var id: UUID { component.id }

        public static func == (a: EarlierEntry, b: EarlierEntry) -> Bool { a.component == b.component && a.meal == b.meal }
        public func hash(into hasher: inout Hasher) { hasher.combine(component.id) }
    }

    /// Recent entries of the same food with other values, best match first. A label photographed after the meal
    /// usually belongs to one of them.
    public func entries(like food: FoodSnapshot, days: Int = 2) -> [EarlierEntry] {
        var found: [(entry: EarlierEntry, score: Double)] = []
        for meal in meals where meal.value.state == .consumed || meal.value.state == .planned {
            guard abs(day(of: meal.value).days(until: selectedDay)) <= days else { continue }
            for component in meal.value.components where component.link?.batchID == nil {
                let isSameProduct = food.barcode != nil && component.food.barcode == food.barcode
                let score = isSameProduct ? 1 : food.name.isEmpty ? 0 : max(
                    NameMatcher.score(component.food.name, against: food.name), NameMatcher.score(food.name, against: component.food.name)
                )
                let isCurrent = component.food.basis == food.basis && component.food.nutrients == food.nutrients
                if score >= FoodFinder.threshold, !isCurrent {
                    found.append((EarlierEntry(meal: meal, component: component), score))
                }
            }
        }
        return found.sorted { $0.score > $1.score }.map(\.entry)
    }
}
