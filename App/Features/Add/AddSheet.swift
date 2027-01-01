import SwiftUI
import TrackerDomain

/// Every way of adding something to the diary. All of them end in the same review.
struct AddSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let start: AddStart
    /// Opened from the quick field or a picture: the thread itself is the first screen.
    @State private var conversation: ConversationModel?
    @State private var step: AddStep?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Group {
                if let conversation {
                    ConversationView(model: conversation, opensWithPictures: startsWithPictures) { dismiss() }
                } else {
                    AddHome(open: { step = $0 }, failure: failure).navigationTitle(tr("add.title"))
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .carefulClose(tr("common.close"), isUnsaved: conversation?.hasUnsavedReview ?? false, id: "add.close") { dismiss() }
            .navigationDestination(item: $step) { step in
                switch step {
                case .review(let composer):
                    MealForm(composer: composer) { dismiss() }
                        .navigationTitle(tr("entry.review"))
                        .navigationBarTitleDisplayMode(.inline)
                        .carefulBack(isUnsaved: composer.isUnsaved, id: "review.back") { self.step = nil }
                case .conversation(let mode):
                    ConversationScreen(mode: mode, goBack: { self.step = nil }) { dismiss() }
                case .pastMessages:
                    PastMessagesView { dismiss() }
                }
            }
        }
        .task { await openStart() }
    }

    private var startsWithPictures: Bool {
        switch start {
        case .camera, .draft: true
        default: false
        }
    }

    private func openStart() async {
        do {
            switch start {
            case .menu: return
            case .pastMessages: step = .pastMessages
            case .camera: conversation = ConversationModel()
            case .draft(let id):
                let model = ConversationModel()
                conversation = model
                await model.open(draft: id, in: app)
                #if DEBUG
                if DebugScreens.sendsDraft { await model.send(in: app) }
                #endif
            case .message(let text):
                let model = ConversationModel()
                model.text = text
                conversation = model
                await model.send(in: app)
            case .repeatMeal(let id):
                let now = app.clock.now
                let meals = try await app.load { try AddHome.recentMeals(before: now, in: $0) }
                if let match = MealSuggestions.repeatable(from: meals, now: now, limit: .max).first(where: { $0.id == id }) {
                    step = .review(app.composer(repeating: match))
                }
            case .copyMeal(let id):
                let meal = try await app.load { store in
                    try store.find(MealEntry.self, id)?.value.withProducts(from: store.fetch(FoodItem.self).map(\.value))
                }
                if let meal { step = .review(app.composer(copying: meal)) }
            case .batchPortion(let id):
                guard let content = try await app.load({ try BatchContent.load(id, from: $0) }) else { return }
                step = .review(app.composer(from: content))
            }
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}

/// Screens behind the first one of the Add sheet.
enum AddStep: Hashable {
    case review(MealComposer)
    case conversation(AssistantMode)
    case pastMessages
}

/// Owns the thread when it is pushed from the list.
private struct ConversationScreen: View {
    let goBack: () -> Void
    let close: () -> Void
    @State private var model: ConversationModel

    init(mode: AssistantMode, goBack: @escaping () -> Void, close: @escaping () -> Void) {
        self.goBack = goBack
        self.close = close
        _model = State(initialValue: ConversationModel(mode: mode))
    }

    var body: some View {
        ConversationView(model: model, close: close).carefulBack(isUnsaved: model.hasUnsavedReview, id: "conversation.back", close: goBack)
    }
}

extension MealComposer: Hashable {
    nonisolated static func == (lhs: MealComposer, rhs: MealComposer) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

extension AppModel {
    func composer(repeating repeatable: RepeatableMeal) -> MealComposer {
        let blank = blankMeal()
        return MealComposer(new: repeatable.makeEntry(at: blank.instant, slot: blank.slot, zoneID: blank.zoneID))
    }

    /// Copy of one entry with new identities.
    func composer(copying meal: MealEntry) -> MealComposer {
        var copy = blankMeal(origin: EntryOrigin(.repeated))
        copy.title = meal.title
        copy.components = meal.components.map { $0.again() }
        return MealComposer(new: copy)
    }

    func composer(from content: BatchContent) -> MealComposer {
        var meal = blankMeal(origin: EntryOrigin(.batch))
        let share = max(content.ledger.available, 0)
        meal.title = content.batch.value.name
        meal.components = [DiaryEditor.component(
            of: content.batch.value, EnteredQuantity(1, .batch, fraction: share.isPositive ? share : 1)
        )]
        return MealComposer(new: meal, action: .logBatchPortion)
    }

    /// All ingredients, or one food to take a plate of when the finished dish was weighed.
    func composer(preparing recipe: Recipe) -> MealComposer {
        var meal = blankMeal(origin: EntryOrigin(.recipe))
        meal.title = recipe.name
        if recipe.yield.measure.unit != .batch {
            let dish = recipe.makeBatch(at: clock.now, zoneID: zoneID), food = dish.snapshot
            meal.components = [MealComponent(food: food, portion: .unknown(for: food), assumptions: dish.assumptions)]
            return MealComposer(new: meal)
        }
        meal.components = recipe.ingredients.map { $0.served() }
        return MealComposer(new: meal)
    }
}

/// The four kinds of request, then shortcuts: food already opened, meals eaten often, recipes, and manual entry.
struct AddHome: View {
    @Environment(AppModel.self) private var app
    let open: (AddStep) -> Void
    var failure: String?
    @State private var content = Content()
    @State private var loadFailure: String?
    @State private var isPickingFood = false
    @State private var isNamingRecipe = false

    struct Content: Sendable {
        var repeatable: [RepeatableMeal] = []
        var openBatches: [BatchContent] = []
        var recipes: [Recipe] = []
    }

    var body: some View {
        LabelList {
            if let failure = failure ?? loadFailure { Notice(.problem, failure) }
            Section {
                ForEach([AssistantMode.log, .menu, .label, .correction], id: \.self) { mode in
                    Button { open(.conversation(mode)) } label: {
                        LabelRow(
                            name: tr("assistant.mode.\(mode.rawValue)"), value: "", detail: tr("assistant.about.\(mode.rawValue)"),
                            opens: true, isStrong: true
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("add.mode.\(mode.rawValue)")
                }
                Button(tr("add.manual"), systemImage: "square.and.pencil") { isPickingFood = true }
                    .accessibilityIdentifier("add.manual")
                Button(tr("weight.log"), systemImage: "scalemass") { app.router.present(.weightEntry) }
                Button(tr("past.title"), systemImage: "text.badge.plus") { open(.pastMessages) }
                    .accessibilityIdentifier("add.past")
            }
            .rowActionStyle()
            if !content.openBatches.isEmpty {
                ListSection(tr("add.openBatches")) {
                    ForEach(content.openBatches) { batch in
                        BatchRow(content: batch, opens: true) { open(.review(app.composer(from: batch))) }.accessibilityIdentifier("add.batch")
                    }
                }
            }
            if !content.repeatable.isEmpty {
                ListSection(tr("add.repeat")) {
                    ForEach(content.repeatable) { meal in
                        Button { open(.review(app.composer(repeating: meal))) } label: {
                            LabelRow(
                                name: meal.title, value: app.display.total(.energy, meal.energy), detail: tr("add.timesEaten", meal.timesEaten),
                                opens: true
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("add.repeat")
                    }
                }
            }
            ListSection(tr("recipe.plural")) {
                ForEach(content.recipes) { recipe in
                    Button { open(.review(app.composer(preparing: recipe))) } label: {
                        LabelRow(
                            name: recipe.name, value: app.display.total(.energy, recipe.energy),
                            detail: tr("recipe.ingredientCount", recipe.ingredients.count), valueDetail: tr("batch.whole").lowercased(),
                            opens: true
                        )
                    }
                    .buttonStyle(.plain)
                }
                Button(tr("recipe.new"), systemImage: "plus") { isNamingRecipe = true }
                    .rowActionStyle()
                    .accessibilityIdentifier("add.newRecipe")
            }
        }
        // Its page lies in the diary, so the sheet makes room for it.
        .sheet(isPresented: $isNamingRecipe) { SaveRecipeSheet { app.router.show(.diary, .recipe($0)) }.labelStyles() }
        .sheet(isPresented: $isPickingFood) {
            FoodPickerSheet { component in
                var meal = app.blankMeal()
                meal.components = [component]
                open(.review(MealComposer(new: meal)))
            }
        }
        .reloads(for: 0, in: app, load)
    }

    /// Two months back is enough to know what is eaten often. The meals are as they would be made today.
    nonisolated static func recentMeals(before now: Date, in store: StoreEngine) throws -> [MealEntry] {
        let window = now.addingTimeInterval(-60 * 86_400)..<now.addingTimeInterval(86_400)
        return MealSuggestions.asMade(
            try store.fetch(MealEntry.self, RecordQuery(instants: window)).map(\.value),
            batches: try store.fetch(Batch.self).map(\.value), foods: try store.fetch(FoodItem.self).map(\.value)
        )
    }

    private func load() async {
        let now = app.clock.now
        do {
            content = try await app.load { store in
                let foods = try store.fetch(FoodItem.self).map(\.value)
                return Content(
                    repeatable: MealSuggestions.repeatable(from: try Self.recentMeals(before: now, in: store), now: now),
                    openBatches: try BatchContent.open(in: store),
                    // One without ingredients is still being written and has nothing to eat.
                    recipes: try store.fetch(Recipe.self).map { $0.value.withProducts(from: foods) }.filter { !$0.ingredients.isEmpty }.sorted {
                        ($0.isFavorite ? 0 : 1, $0.name) < ($1.isFavorite ? 0 : 1, $1.name)
                    }
                )
            }
        } catch {
            loadFailure = UserMessage.text(for: error)
        }
    }
}

/// Food already made or opened, with what is left of it.
struct BatchRow: View {
    @Environment(AppModel.self) private var app
    let content: BatchContent
    var opens = false
    let action: () -> Void

    var body: some View {
        let left = content.ledger.available
        Button(action: action) {
            LabelRow(
                name: content.batch.value.name,
                value: app.display.total(.energy, content.batch.value.totals[.energy], share: left),
                detail: tr("batch.left", app.display.share(left)).capitalizedFirst, opens: opens
            )
        }
        .buttonStyle(.plain)
    }
}

extension RepeatableMeal {
    nonisolated var energy: NutrientTotal { components.energy }
}

extension Recipe {
    nonisolated var energy: NutrientTotal { ingredients.energy }
}

extension [MealComponent] {
    /// Says too when a part of it is unknown.
    nonisolated fileprivate var energy: NutrientTotal {
        var totals = NutrientTotals()
        for component in self { totals.add(component.contribution) }
        return totals[.energy]
    }
}

/// Frequent meals on Today. One tap opens the review, the second saves it.
struct RepeatSection: View {
    @Environment(AppModel.self) private var app
    let meals: [RepeatableMeal]

    var body: some View {
        if !meals.isEmpty {
            LabelSection(tr("add.repeat")) {
                ForEach(meals) { meal in
                    if meal.id != meals.first?.id { Rule() }
                    SplitRow(alignment: .center) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(meal.title).lineLimit(2)
                            Text(app.display.total(.energy, meal.energy)).font(.footnote).foregroundStyle(.inkSoft).monospacedDigit()
                        }
                    } trailing: {
                        Button(tr("today.repeat")) { app.router.present(.add(.repeatMeal(meal.id))) }
                            .compactActionStyle()
                            .accessibilityLabel(tr("today.repeatMeal", meal.title, app.display.total(.energy, meal.energy)))
                            .accessibilityIdentifier("today.repeat")
                    }
                    .padding(.vertical, Space.s)
                }
            }
        }
    }
}
