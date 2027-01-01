import Foundation
import Observation
import TrackerDomain

/// Products read from label pictures while they are checked. Values that look misread stay out until the person
/// confirms them, and the printed net weight is never an eaten amount.
@Observable
final class LabelReview {
    private(set) var products: [LabelProduct]
    /// The entry these products become. Its amounts start empty.
    let entry: MealReview
    /// On by default: the next scan of the same pack then needs no photo.
    var keepsProducts = true { didSet { update() } }
    /// The entry logged before the label was there, as the label makes it. Words about its amount or its day go in here while it
    /// is what the screen offers.
    private(set) var correction: Correction?
    /// The person came to correct an entry, so the one that is there comes before a new one.
    let isCorrection: Bool
    /// The person saw the earlier entry and wants a new one beside it.
    var logsAnyway = false
    /// Words that came before there was anything to calculate with.
    var waitingWords: [String] = []
    /// Food of each product as it was put into the entry last. What the person changed in the entry by hand stays.
    private var applied: [String: FoodSnapshot] = [:]
    private let images: [RecognizedImage]
    private let accessedOn: LocalDate
    private let market: String
    private let scannedBarcode: String?

    init(
        _ images: [RecognizedImage], meal: MealEntry, isPlan: Bool = false, message: ConversationMessage, draftID: UUID?, today: LocalDate, market: String,
        scannedBarcode: String? = nil
    ) {
        self.images = images
        self.scannedBarcode = scannedBarcode
        isCorrection = message.mode == .correction
        accessedOn = today
        self.market = market
        products = Self.read(images).map { LabelProduct($0, supplement: Self.supplement($0, images), today: today, market: market) }
        entry = MealReview(meal: meal, isPlan: isPlan, operationID: message.operationID, draftID: draftID)
        adoptBarcode()
        update()
        entry.isAsRead()
    }

    struct Correction {
        let entry: ConversationContext.EarlierEntry
        fileprivate(set) var change: ChangeProposal
    }

    /// The label corrects the entry that is there, instead of becoming a new one.
    var isCorrecting: Bool { isCorrection && correction != nil && !logsAnyway }

    /// With several packs nobody knows whose code it is.
    private func adoptBarcode() {
        if products.count == 1, let scannedBarcode { products[0].adopt(barcode: scannedBarcode) }
    }

    /// Several pictures were read as one pack, or as several, and only the person knows.
    var canRegroup: Bool { images.count > 1 && (products.count > 1 || products.contains { $0.reading.grouping == .complementary }) }
    var isOneProduct: Bool { products.count == 1 }

    func regroup(asOne: Bool) {
        let readings = asOne ? LabelParser.read(images, areSameProduct: true) : images.flatMap { Self.read([$0]) }
        // Pictures that belong together already keep what the person checked, typed and answered for them.
        products = readings.map { reading in
            products.first { Set($0.reading.imageIDs) == Set(reading.imageIDs) }
                ?? LabelProduct(reading, supplement: Self.supplement(reading, images), today: accessedOn, market: market)
        }
        for index in products.indices where asOne { products[index].confirmGrouping() }
        adoptBarcode()
        update()
    }

    /// Without a table, a code or a name there is nothing to show for a picture.
    private static func read(_ images: [RecognizedImage]) -> [LabelReading] {
        LabelParser.read(images).filter {
            !$0.panels.isEmpty || !$0.barcodes.isEmpty || !$0.names.isEmpty || supplement($0, images) != nil
        }
    }

    /// Capsules and tablets are no food. Their label leads to Pills, where the vitamins count once.
    private static func supplement(_ reading: LabelReading, _ images: [RecognizedImage]) -> SupplementLabel? {
        SupplementLabel(images.filter { reading.imageIDs.contains($0.id) }).flatMap { $0.isSupplement ? $0 : nil }
    }

    /// False for a picture without any table: a front, a menu, a plate.
    var isReadable: Bool { products.contains { $0.food != nil || !$0.questions.isEmpty || $0.supplement != nil } }
    var hasComposition: Bool { products.contains { $0.food != nil } }
    /// Nothing in the pictures is food. The front of a bottle, without a table, may stand next to its back.
    var isSupplement: Bool {
        products.contains { $0.supplement != nil } && products.allSatisfy { $0.food == nil && $0.questions.isEmpty }
    }

    /// Brings the entry in line with the checked values. Amounts, other foods and what was changed there by hand stay.
    func update() {
        let composer = entry.composer
        for id in applied.keys where !products.contains(where: { $0.id == id }) {
            composer.remove(componentID(id))
            applied[id] = nil
        }
        for (index, product) in products.enumerated() {
            guard let food = product.food, food != applied[product.id] else { continue }
            let id = componentID(product.id)
            if var component = composer.meal.components.first(where: { $0.id == id }) {
                component.setFood(Self.updated(component.food, from: applied[product.id], to: food))
                composer.update(component)
            } else if applied[product.id] == nil {
                let count = composer.meal.components.count
                composer.meal.components.insert(MealComponent(id: id, food: food, portion: .unknown(for: food)), at: min(index, count))
            }
            applied[product.id] = food
        }
        composer.keptComponents = keepsProducts ? Set(products.filter { !$0.name.isEmpty }.map { componentID($0.id) }) : []
        if let offered = correction, let food = products.first?.food { take(offered.change.setting(food, of: offered.entry.component.id)) }
    }

    /// `new`, unless the person put another food in its place. A pack weight that was answered in the entry stays with it.
    private static func updated(_ shown: FoodSnapshot, from old: FoodSnapshot?, to new: FoodSnapshot) -> FoodSnapshot {
        guard let old else { return new }
        guard shown.nutrients == old.nutrients, shown.basis == old.basis else { return shown }
        var food = new
        if shown.packaging != old.packaging, new.packaging == old.packaging { food.packaging = shown.packaging }
        return food
    }

    private func componentID(_ product: String) -> UUID { StableID.make("label-item", entry.id.uuidString, product) }

    // MARK: An earlier entry

    /// Offers to put the values of the label into an entry that is there, or stops offering it.
    func offer(_ earlier: ConversationContext.EarlierEntry?) {
        guard let earlier, let food = products.first?.food else { return correction = nil }
        guard earlier.meal.id != correction?.entry.meal.id || earlier.id != correction?.entry.id else { return }
        var component = earlier.component
        component.setFood(food)
        correction = Correction(entry: earlier, change: ChangeProposal(command: .replaceComponent(
            meal: RecordVersion(id: earlier.meal.id, revision: earlier.meal.revision), component
        )))
    }

    func take(_ change: ChangeProposal) { correction?.change = change }

    /// The food of the earlier entry with the values of the label and what was said about it.
    var corrected: MealComponent? { correction.flatMap { offered in offered.change.command.components.first { $0.id == offered.entry.component.id } } }

    // MARK: The library

    /// "Лише зберегти продукт" needs a name to find the product by.
    var canKeepOnly: Bool { products.contains { $0.food != nil && !$0.name.isEmpty } }

    /// Records the products alone, for a pack that is only being put on the shelf.
    func keep(in app: AppModel) async throws -> UUID? {
        let foods = products.filter { !$0.name.isEmpty }.compactMap(\.food), operationID = StableID.make("label-keep", entry.id.uuidString)
        let calendar = app.calendar, clock = app.clock
        return try await app.update { store in
            try DiaryEditor(reader: store, calendar: calendar, clock: clock).keep(foods, operationID: operationID)
        }?.operation.id
    }
}

/// One pack: what was read, what is still unclear, and the values to calculate with.
@Observable
final class LabelProduct: Identifiable {
    /// Something only the person can settle, by looking at the picture.
    enum Question: Identifiable, Hashable {
        case unreadable(UnreadableField)
        case conflict(LabelConflict)
        /// The heading with "per 100 g" is not in the picture.
        case basis

        var id: String {
            switch self {
            case .unreadable(let field): "field-\(field.field)"
            case .conflict(let conflict): "conflict-\(conflict.field)"
            case .basis: "basis"
            }
        }
    }

    let id: String
    let reading: LabelReading
    /// Set for a supplement, which has no food and becomes no meal.
    let supplement: ProductDraft?
    private(set) var panel: NutritionPanel?
    /// Checked values, in the form that the food editor uses too.
    private(set) var form: FoodDraftForm? { didSet { food = form?.snapshot(fallbackName: tr("label.unnamed")) } }
    /// `nil` while the label shows no values with a known basis.
    private(set) var food: FoodSnapshot?
    private(set) var warnings: [LabelWarning] = []
    private(set) var questions: [Question] = []
    private(set) var isGroupingConfirmed = false
    var name: String { didSet { form?.name = name } }
    private let today: LocalDate
    /// Where the pack was bought. The same code can be another recipe elsewhere.
    private let market: String
    /// Scanned on its own right before the photo. It stays with the pack, whatever else about it is changed.
    private var scannedBarcode: String?

    init(_ reading: LabelReading, supplement: SupplementLabel? = nil, today: LocalDate, market: String) {
        id = reading.id
        self.reading = reading
        self.supplement = supplement.map(ProductDraft.init)
        self.today = today
        self.market = market
        name = reading.names.first?.text ?? ""
        guard supplement == nil else { return }
        choose(reading.preferredPanel)
        if panel == nil, !reading.panels.isEmpty { questions = [.basis] }
    }

    /// Columns with a stated basis: per 100 g, per serving, as prepared.
    var panels: [NutritionPanel] { reading.panels.filter { $0.basis != nil } }

    func confirmGrouping() { isGroupingConfirmed = true }

    func adopt(barcode: String) {
        guard reading.barcodes.isEmpty else { return }
        scannedBarcode = barcode
        form?.barcode = barcode
    }

    func choose(_ panel: NutritionPanel?) {
        guard let panel else { return }
        let food = reading.food(from: panel, accessedOn: today)
        guard let snapshot = food.snapshot else { return }
        self.panel = panel
        var form = FoodDraftForm(snapshot)
        form.source.market = market
        form.name = name
        form.barcode = form.barcode ?? scannedBarcode
        // The printed energy is there, only not read yet. A worked-out one would hide that.
        form.estimatesEnergy = !(food.unreadable.map(\.field) + food.conflicts.map(\.field)).contains { field in
            if case .nutrient(.energy, _) = field { true } else { false }
        }
        self.form = form
        warnings = food.warnings
        questions = food.unreadable.filter { Self.canAnswer($0.field) }.map(Question.unreadable)
            + food.conflicts.filter { Self.canAnswer($0.field) }.map(Question.conflict)
    }

    /// The person says what the printed values refer to.
    func setBasis(_ basis: Measure) {
        guard var panel = reading.panels.first else { return }
        panel.basis = basis
        choose(panel)
    }

    func use(_ edited: FoodDraftForm) {
        name = edited.name
        form = edited
        questions = []
        warnings = edited.normalized?.warnings ?? []
    }

    /// `nil` leaves the value unknown.
    func answer(_ question: Question, with value: Rational?, unit: NutrientUnit?) {
        questions.removeAll { $0.id == question.id }
        guard let value, var form else { return }
        let field: LabelField
        switch question {
        case .unreadable(let unreadable): field = unreadable.field
        case .conflict(let conflict): field = conflict.field
        case .basis: return
        }
        switch field {
        case .nutrient(.energy, _):
            form.energy = value
            form.energyUnit = unit ?? .kcal
        case .nutrient(let id, _):
            guard let basis = form.basis else { return }
            let normalized = LabelNormalizer.normalize(
                [LabelFact(id, value, unit ?? id.definition.unit)], basis: basis, convention: form.convention, allowMacroEnergy: false
            )
            for (id, amount) in normalized.nutrients.amounts { form[id] = amount.value }
        case .netWeight: (form.netContent, form.netUnit) = (value, .gram)
        case .netVolume: (form.netContent, form.netUnit) = (value, .milliliter)
        case .drainedWeight: form.drainedWeight = value
        case .pieces: form.pieces = value
        case .pieceWeight: form.pieceWeight = value
        case .servingSize: form.servingSize = value
        case .servings, .barcode: return
        }
        self.form = form
        warnings = form.normalized?.warnings ?? []
    }

    private static func canAnswer(_ field: LabelField) -> Bool {
        switch field {
        case .servings, .barcode: false
        default: true
        }
    }
}
