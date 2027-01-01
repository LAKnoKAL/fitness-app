import Foundation

/// A reviewed entry with everything that is saved together with it, and undone together with it: what the person's
/// words meant, products read from a label, what was answered about a saved product, and the draft it came from.
public struct EntryConfirmation: Sendable, Hashable {
    public var meal: MealEntry
    public var isPlan: Bool
    /// Repeating it changes nothing. An entry from a draft uses the draft's own operation instead.
    public var operationID: UUID
    public var action: OperationAction?
    /// What the person wrote for each food, by component.
    public var phrases: [UUID: String]
    /// Products to keep in the library. One that is there already is brought up to date instead of doubled, and
    /// `ChangePreview.products` says which of the two happens.
    public var products: [FoodSnapshot]
    public var draftID: UUID?

    public init(
        meal: MealEntry, isPlan: Bool, operationID: UUID, action: OperationAction? = nil, phrases: [UUID: String] = [:],
        products: [FoodSnapshot] = [], draftID: UUID? = nil
    ) {
        self.meal = meal
        self.isPlan = isPlan
        self.operationID = operationID
        self.action = action
        self.phrases = phrases
        self.products = products
        self.draftID = draftID
    }

    /// Throws `DiaryError.nothingToChange` when this entry is already in the diary, whatever operation put it there.
    public func preview(with editor: DiaryEditor) throws -> ChangePreview {
        let reader = editor.reader
        guard try reader.find(MealEntry.self, meal.id) == nil else { throw DiaryError.nothingToChange }
        let draft = try draftID.flatMap { try reader.find(AssistantDraft.self, $0) }.flatMap { $0.value.isOpen ? $0 : nil }

        var meal = meal
        let library = try LibraryUpdate(products, eaten: meal.components.map { ($0, nil) }, reader: reader)
        for index in meal.components.indices {
            let foodID = meal.components[index].food.id
            guard let product = library.changes.first(where: { $0.foodIDs.contains(foodID) }) else { continue }
            meal.components[index].link = .food(product.id)
        }
        let change = try editor.add(
            meal, as: isPlan ? .planned : .consumed, operationID: draft?.applyOperationID ?? operationID, action: action
        )
        .learning(meal.components.compactMap { component in
            phrases[component.id].map { ConfirmedPhrase(text: $0, component: component) }
        }, at: editor.clock.now, reader: reader)
        .keeping(library)
        guard let draft else { return change }
        var applied = change
        applied.transaction = try draft.applying(change)
        return applied
    }
}

/// What a label, or an answer such as the weight of a spoon, does to the library.
public struct ProductChange: Sendable, Equatable, Identifiable {
    /// The saved product. `nil` when the label becomes a new one.
    public let before: FoodItem?
    public let after: FoodItem
    /// Foods of the entry that are this product. Two photos of one pack share it.
    public let foodIDs: Set<UUID>

    public var id: UUID { after.id }
    /// False when the library already says everything the label says.
    public var changesLibrary: Bool { before != after }
}

/// Products on their way into the library. Each label meets the library as the one before it left it: two photos of one
/// pack make one change, and two flavours that share a name become two products.
struct LibraryUpdate {
    private struct Product {
        let known: Versioned<FoodItem>?
        var item: FoodItem
        var foodIDs: Set<UUID> = []
    }

    private let products: [Product]

    /// `eaten` are the foods of an entry, with the composition each had before it was edited.
    init(
        _ labels: [FoodSnapshot], eaten: [(component: MealComponent, before: FoodSnapshot?)] = [], reader: RecordReading
    ) throws {
        // Always in the same order, so that saving chooses the product the preview showed.
        var library = labels.isEmpty ? [] : try reader.fetch(FoodItem.self, .all)
            .sorted { ($0.updatedAt, $0.id.uuidString) > ($1.updatedAt, $1.id.uuidString) }
            .map { Product(known: $0, item: $0.value) }
        for label in labels {
            let code = label.barcode ?? label.id.uuidString, usual = StableID.make("label-product", code)
            // One code can stand for two recipes in two countries, and each of them is a product.
            let sameCode = library.indices.filter { index in
                let item = library[index].item, countries = Set([item.snapshot.source.market, label.source.market].compactMap(\.self))
                return countries.count < 2 && (item.id == usual || (item.snapshot.barcode != nil && item.snapshot.barcode == label.barcode))
            }
            let sameCountry = sameCode.first { library[$0].item.snapshot.source.market == label.source.market }
            if let index = sameCountry ?? sameCode.first ?? library.firstIndex(where: { $0.item.snapshot.isSameProduct(as: label) }) {
                library[index].item.snapshot = library[index].item.snapshot.updated(with: label)
                library[index].foodIDs.insert(label.id)
            } else {
                let isTaken = library.contains { $0.item.id == usual }
                let id = isTaken ? StableID.make("label-product", code, label.source.market ?? "") : usual
                library.append(Product(known: nil, item: FoodItem(id: id, snapshot: label), foodIDs: [label.id]))
            }
        }
        for (component, before) in eaten {
            guard let id = component.link?.foodID else { continue }
            if !library.contains(where: { $0.item.id == id }), let known = try reader.find(FoodItem.self, id) {
                library.append(Product(known: known, item: known.value))
            }
            guard let index = library.firstIndex(where: { $0.item.id == id }) else { continue }
            let taught = library[index].item.snapshot.taught(by: component.food, insteadOf: before)
            if taught != library[index].item.snapshot {
                library[index].item.snapshot = taught
                library[index].foodIDs.insert(component.food.id)
            }
        }
        products = library.filter { !$0.foodIDs.isEmpty }
    }

    var changes: [ProductChange] {
        products.map { ProductChange(before: $0.known?.value, after: $0.item, foodIDs: $0.foodIDs) }
    }

    func append(to transaction: inout DiaryTransaction) throws {
        for product in products {
            if let known = product.known {
                if known.value != product.item { try transaction.update(product.item, expecting: known.revision) }
            } else {
                try transaction.create(product.item)
            }
        }
    }
}

extension FoodSnapshot {
    /// Whether a label is of this product although no barcode says so. The name alone proves nothing: two flavours can
    /// share it. The values have to agree, and the brand has to be the same one, unless the label says nothing that
    /// is not saved already.
    fileprivate func isSameProduct(as label: FoodSnapshot) -> Bool {
        /// `nil` when one of the two is not known.
        func areEqual(_ mine: String?, _ theirs: String?) -> Bool? {
            guard let mine, let theirs, !mine.isEmpty, !theirs.isEmpty else { return nil }
            return TextNormalizer.normalize(mine) == TextNormalizer.normalize(theirs)
        }
        guard areEqual(name, label.name) == true, areEqual(barcode, label.barcode) != false,
              areEqual(brand, label.brand) != false, nutrients[.energy] != nil, label.nutrients[.energy] != nil,
              hasSameValues(as: label), packaging.isSameSize(as: label.packaging) else { return false }
        return areEqual(brand, label.brand) == true || updated(with: label) == self
    }

    /// This product after its label was read again. The label in hand is newer, so its values count. The product keeps
    /// its name and whatever the label does not state: a glass or a spoon the person measured is printed nowhere.
    fileprivate func updated(with label: FoodSnapshot) -> FoodSnapshot {
        var food = label
        food.id = StableID.make("updated-product", id.uuidString, label.id.uuidString)
        food.name = name
        food.brand = brand ?? label.brand
        food.barcode = barcode ?? label.barcode
        food.packaging = label.packaging.completed(by: packaging)
        food.density = label.density ?? density
        food.calibrations += calibrations.filter { mine in
            !label.calibrations.contains { $0.unit == mine.unit && $0.fill == mine.fill }
        }
        food.cookedYield = label.cookedYield ?? cookedYield
        food.source.market = label.source.market ?? source.market
        if label.state == .unknown { food.state = state }
        if label.dairy == .unknown { food.dairy = dairy }
        if label.carbohydrateConvention == .unknown { food.carbohydrateConvention = carbohydrateConvention }
        // Values the photo does not show still hold for the same recipe. For a changed one they are unknown.
        if hasSameValues(as: label), let mine = nutrients(per: label.basis) {
            for (nutrient, amount) in mine.amounts where food.nutrients[nutrient] == nil { food.nutrients[nutrient] = amount }
            if label.nutrients[.energy] == nil { food.energyOrigin = energyOrigin }
        }
        // A catalogue asks to be named wherever its data is used, also when it only fills what the label leaves open.
        var stated = food
        (stated.id, stated.name, stated.brand, stated.barcode) = (label.id, label.name, label.brand, label.barcode)
        if stated != label { food.source.attribution = label.source.attribution ?? source.attribution }
        var sameFacts = food
        (sameFacts.id, sameFacts.source, sameFacts.originalFacts) = (id, source, originalFacts)
        return sameFacts == self ? self : food
    }

    /// This product with what was answered about it in an entry: the weight of a spoon or a millilitre, or what one raw
    /// gram becomes. Only what it does not know yet. An older entry can carry a measure that was corrected since, and
    /// other values of an entry are for that entry alone.
    fileprivate func taught(by food: FoodSnapshot, insteadOf old: FoodSnapshot? = nil) -> FoodSnapshot {
        var copy = self
        let known = calibrations + (old?.calibrations ?? [])
        copy.calibrations += food.calibrations.filter { new in !known.contains { $0.unit == new.unit && $0.fill == new.fill } }
        if density == nil, old?.density == nil { copy.density = food.density }
        if cookedYield == nil, old?.cookedYield == nil { copy.cookedYield = food.cookedYield }
        if copy != self { copy.id = StableID.make("taught-product", id.uuidString, food.id.uuidString) }
        return copy
    }

    /// This product with everything that was known about it in an older entry and that it does not say itself, for making
    /// the same once more.
    func completed(by old: FoodSnapshot) -> FoodSnapshot {
        guard old != self else { return self }
        var copy = taught(by: old)
        copy.packaging = packaging.completed(by: old.packaging)
        if copy.packaging != packaging { copy.id = StableID.make("completed-product", id.uuidString, old.id.uuidString) }
        return copy
    }

    /// No nutrient that both state differs. Grams and millilitres cannot be compared.
    private func hasSameValues(as other: FoodSnapshot) -> Bool {
        guard let mine = nutrients(per: other.basis) else { return false }
        return other.nutrients.amounts.allSatisfy { nutrient, amount in mine[nutrient].map { $0.value == amount.value } ?? true }
    }

    private func nutrients(per other: Measure) -> NutrientVector? {
        guard basis.unit == other.unit else { return nil }
        return other.amount.divided(by: basis.amount).map(nutrients.scaled)
    }
}

extension Packaging {
    /// False for another size of the same product, where "one pack" means something else.
    fileprivate func isSameSize(as other: Packaging) -> Bool {
        [(netWeight, other.netWeight), (netVolume, other.netVolume), (drainedWeight, other.drainedWeight),
         (pieces, other.pieces), (servings, other.servings)].allSatisfy { $0 == nil || $1 == nil || $0 == $1 }
    }

    fileprivate func completed(by other: Packaging) -> Packaging {
        Packaging(
            netWeight: netWeight ?? other.netWeight, netVolume: netVolume ?? other.netVolume,
            drainedWeight: drainedWeight ?? other.drainedWeight, pieces: pieces ?? other.pieces,
            servings: servings ?? other.servings, servingSize: servingSize ?? other.servingSize,
            pieceWeight: pieceWeight ?? other.pieceWeight
        )
    }
}

extension ChangePreview {
    /// The same edit plus what was answered in it about saved products, such as the weight of a spoon.
    public func remembering(reader: RecordReading) throws -> ChangePreview {
        try keeping(LibraryUpdate([], eaten: meals.flatMap { change in
            (change.after?.components ?? []).map { part in (part, change.before?.components.first { $0.id == part.id }?.food) }
        }, reader: reader))
    }

    fileprivate func keeping(_ library: LibraryUpdate) throws -> ChangePreview {
        var copy = self
        try library.append(to: &copy.transaction)
        copy.products = library.changes
        return copy
    }
}

extension DiaryEditor {
    /// What keeping these labels would do to the library.
    public func productChanges(keeping products: [FoodSnapshot]) throws -> [ProductChange] {
        try LibraryUpdate(products, reader: reader).changes
    }

    /// Keeps products from a label without logging anything.
    public func keep(_ products: [FoodSnapshot], operationID: UUID) throws -> DiaryTransaction? {
        var transaction = DiaryTransaction(operationID: operationID, action: .saveFood, subject: products.first?.name)
        try LibraryUpdate(products, reader: reader).append(to: &transaction)
        return transaction.isEmpty ? nil : transaction
    }
}
