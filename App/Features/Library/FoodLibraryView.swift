import SwiftUI
import TrackerDomain

/// Saved foods, recipes and opened batches.
struct FoodLibraryView: View {
    @Environment(AppModel.self) private var app
    @State private var state = LoadState<Content>.loading
    @State private var query = ""
    @State private var isAdding = false
    @State private var isNamingRecipe = false
    @State private var starter: FoodStarter?
    /// Eaten lately and not saved as a product.
    @State private var remembered: MealComponent?

    struct Content: Sendable {
        let foods: [FoodItem]
        let recent: [MealComponent]
        let recipes: [Recipe]
        let batches: [BatchContent]
    }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { content in
            LabelList {
                if content.foods.isEmpty && content.recipes.isEmpty && content.batches.isEmpty {
                    EmptyNote(tr("library.empty"), hint: tr("library.emptyHint")) {
                        Button(tr("entry.newFood")) { isAdding = true }.primaryActionStyle()
                    }
                    .listRowSeparator(.hidden)
                }
                if !content.batches.isEmpty {
                    ListSection(tr("add.openBatches")) {
                        ForEach(content.batches) { batch in
                            BatchRow(content: batch, opens: true) { app.router.push(.batch(batch.id)) }
                        }
                    }
                }
                let recipes = matching(content.recipes) { [$0.name] }
                if query.isEmpty || !recipes.isEmpty {
                    ListSection(tr("recipe.plural")) {
                        ForEach(recipes) { recipe in
                            Button { app.router.push(.recipe(recipe.id)) } label: {
                                LabelRow(
                                    name: recipe.name, value: app.display.total(.energy, recipe.energy),
                                    detail: tr("recipe.ingredientCount", recipe.ingredients.count),
                                    valueDetail: tr("batch.whole").lowercased(), opens: true
                                )
                            }
                            .buttonStyle(.plain)
                        }
                        if query.isEmpty {
                            Button(tr("recipe.new"), systemImage: "plus") { isNamingRecipe = true }
                                .rowActionStyle()
                                .accessibilityIdentifier("recipe.new")
                        }
                    }
                }
                let foods = matching(content.foods) { [$0.snapshot.name, $0.snapshot.brand ?? ""] + $0.aliases }
                if !foods.isEmpty {
                    ListSection(tr("library.mine")) {
                        ForEach(foods) { item in
                            FoodRow(food: item.snapshot, isFavorite: item.isFavorite) { app.router.push(.food(item.id)) }
                        }
                    }
                }
                let recent = matching(content.recent) { [$0.food.name, $0.food.brand ?? ""] }
                if !recent.isEmpty {
                    ListSection(tr("entry.recent")) {
                        ForEach(recent) { component in
                            FoodRow(food: component.food, amount: app.display.portion(component)) { remembered = component }
                        }
                    }
                }
                if query.isEmpty { FoodStarterSection(foods: content.foods) { starter = $0 } }
            }
            .searchable(text: $query, prompt: Text(tr("entry.searchFoods")))
        }
        .navigationTitle(tr("library.title"))
        .toolbar {
            Button(tr("entry.newFood")) { isAdding = true }
        }
        .sheet(isPresented: $isAdding) {
            NavigationStack {
                FoodEditorForm(draft: FoodDraftForm(), itemID: nil, onCancel: { isAdding = false }) { _ in isAdding = false }
            }
        }
        .sheet(isPresented: $isNamingRecipe) { SaveRecipeSheet { app.router.push(.recipe($0)) }.labelStyles() }
        // Its values can be looked at, corrected, and kept as a product.
        .sheet(item: $remembered) { component in
            NavigationStack {
                FoodEditorForm(draft: FoodDraftForm(component.food), itemID: nil, onCancel: { remembered = nil }) { _ in remembered = nil }
            }
            .labelStyles()
        }
        .sheet(item: $starter) { starter in
            NavigationStack {
                FoodEditorForm(
                    draft: starter.draft(in: app.preferences.language), itemID: nil, isFavorite: true, onCancel: { self.starter = nil }
                ) { _ in self.starter = nil }
            }
        }
        .reloads(for: 0, in: app, load)
    }

    private func matching<T>(_ items: [T], names: (T) -> [String]) -> [T] {
        query.isEmpty ? items : NameMatcher.matches(query, in: items, names: names)
    }

    private func load() async {
        let now = app.clock.now
        do {
            state = .loaded(try await app.load { store in
                let foods = try store.fetch(FoodItem.self).map(\.value)
                let recent = MealSuggestions.recentComponents(from: try AddHome.recentMeals(before: now, in: store), limit: 8)
                return Content(
                    foods: foods.sorted { ($0.isFavorite ? 0 : 1, $0.snapshot.name) < ($1.isFavorite ? 0 : 1, $1.snapshot.name) },
                    recent: MealSuggestions.unsaved(recent, library: foods).filter {
                        $0.food.basis.unit != .batch && !$0.food.nutrients.isEmpty
                    },
                    recipes: try store.fetch(Recipe.self).map { $0.value.withProducts(from: foods) }.sorted { $0.name < $1.name },
                    batches: try BatchContent.open(in: store)
                )
            })
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

struct FoodDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let foodID: UUID
    @State private var state = LoadState<Versioned<FoodItem>>.loading
    @State private var isEditing = false
    @State private var isConfirmingDelete = false
    @State private var failure: String?

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { item in
            let food = item.value.snapshot
            LabelPage {
                VStack(alignment: .leading, spacing: 0) {
                    Text(food.name).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                    Text([food.brand, tr("food.valuesPerBasis", app.display.measure(food.basis.amount, food.basis.unit))]
                        .compactMap(\.self).joined(separator: ", "))
                        .foregroundStyle(.inkSoft)
                        .padding(.top, Space.xs)
                    HeroNumber(text: app.display.energy(food.nutrients[.energy]?.value, unit: false), unit: app.display.energyUnit)
                    Rule(weight: .heavy)
                    ForEach(NutrientID.allKnown.filter { $0 != .energy && food.nutrients[$0] != nil }, id: \.self) { id in
                        LabelRow(name: app.display.name(id), value: app.display.amount(id, food.nutrients[id]))
                        Rule()
                    }
                }
                LabelSection(tr("entry.foodValues")) {
                    let source = SourceText.full(food, display: app.display)
                    LabelRow(
                        name: tr("food.source"), value: source[0], detail: source.count > 1 ? source.dropFirst().joined(separator: ", ") : nil
                    )
                    Rule()
                    LabelRow(name: tr("food.dairy"), value: tr("dairy.\(food.dairy.rawValue)"))
                    ForEach(food.calibrations, id: \.self) { calibration in
                        Rule()
                        LabelRow(
                            name: tr("measure.one.\(calibration.unit.rawValue)") + ", " + tr("measure.fill.\(calibration.fill.rawValue)"),
                            value: app.display.measure(calibration.equals.amount, calibration.equals.unit)
                        )
                    }
                }
                if let failure { Notice(.problem, failure) }
                VStack(alignment: .leading, spacing: 0) {
                    Rule()
                    Button(tr("food.delete"), role: .destructive) { isConfirmingDelete = true }.rowActionStyle()
                    Rule()
                    FootNote(tr("food.pastUnchanged")).padding(.top, Space.s)
                }
            }
            .navigationTitle(tr("food.title"))
            .toolbar { Button(tr("meal.change")) { isEditing = true } }
            .sheet(isPresented: $isEditing) {
                NavigationStack {
                    FoodEditorForm(draft: FoodDraftForm(food), itemID: foodID, onCancel: { isEditing = false }) { _ in isEditing = false }
                }
            }
            .confirmationDialog(tr("food.deleteQuestion"), isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button(tr("food.delete"), role: .destructive) { Task { await delete(item) } }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .reloads(for: foodID, in: app, load)
    }

    private func delete(_ item: Versioned<FoodItem>) async {
        do {
            try await app.update { _ in
                var transaction = DiaryTransaction(action: .deleteFood, subject: item.value.snapshot.name)
                try transaction.delete(item)
                return transaction
            }
            dismiss()
        } catch {
            failure = UserMessage.text(for: error)
        }
    }

    private func load() async {
        let id = foodID
        do {
            guard let item = try await app.load({ try $0.find(FoodItem.self, id) }) else {
                throw StoreError.notFound(RecordKey(.food, id))
            }
            state = .loaded(item)
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

/// Saved way to make something. Logging it copies the ingredients, so later edits never change past meals.
struct RecipeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let recipeID: UUID
    @State private var state = LoadState<Versioned<Recipe>>.loading
    @State private var editing: MealComponent?
    @State private var isAddingFood = false
    @State private var isSettingYield = false
    @State private var isConfirmingDelete = false
    @State private var failure: String?

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { stored in
            let recipe = stored.value
            LabelList {
                Section {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(tr("batch.whole")).font(.headline)
                        HeroNumber(text: app.display.total(.energy, recipe.energy, unit: false), unit: app.display.energyUnit)
                    }
                    .padding(.vertical, Space.s)
                    if !recipe.ingredients.isEmpty {
                        TaskButton(tr("recipe.prepare"), systemImage: "frying.pan") { await prepare(recipe) }
                            .rowActionStyle()
                            .accessibilityIdentifier("recipe.prepare")
                    }
                } footer: {
                    ListNote(tr(recipe.ingredients.isEmpty ? "recipe.newHint" : "recipe.prepareHint"))
                }
                if let failure { Notice(.problem, failure) }
                ListSection(tr("recipe.ingredients")) {
                    ForEach(recipe.ingredients) { ingredient in
                        ComponentRow(component: ingredient) { editing = ingredient } onAnswer: { answer in
                            Task { await change(stored) { $0.replaceIngredient(answer) } }
                        }
                    }
                    .onDelete { offsets in Task { await change(stored) { $0.ingredients.remove(atOffsets: offsets) } } }
                    Button(tr("batch.addIngredient"), systemImage: "plus") { isAddingFood = true }.rowActionStyle()
                    Button { isSettingYield = true } label: {
                        LabelRow(
                            name: tr("batch.yield"),
                            value: recipe.yield.measure.unit == .batch
                                ? tr("batch.notWeighed") : app.display.measure(recipe.yield.measure.amount, recipe.yield.measure.unit),
                            opens: true
                        )
                    }
                    .buttonStyle(.plain)
                }
                Section {
                    Toggle(tr("library.favorite"), isOn: Binding(get: { recipe.isFavorite }, set: { value in
                        Task { await change(stored) { $0.isFavorite = value } }
                    }))
                    Button(tr("recipe.delete"), role: .destructive) { isConfirmingDelete = true }.rowActionStyle()
                }
                .continuesList()
            }
            .navigationTitle(recipe.name)
            .sheet(item: $editing) { ingredient in
                QuantitySheet(component: ingredient) { changed in Task { await change(stored) { $0.replaceIngredient(changed) } } }
            }
            .sheet(isPresented: $isAddingFood) {
                FoodPickerSheet { component in Task { await change(stored) { $0.ingredients.append(component) } } }
            }
            .sheet(isPresented: $isSettingYield) {
                YieldSheet(yield: recipe.yield) { yield in Task { await change(stored) { $0.yield = yield } } }
            }
            .confirmationDialog(tr("recipe.deleteQuestion"), isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button(tr("recipe.delete"), role: .destructive) { Task { await delete(stored) } }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .reloads(for: recipeID, in: app, load)
    }

    /// Makes a batch. Nothing is eaten until a portion is confirmed.
    private func prepare(_ recipe: Recipe) async {
        let batch = recipe.makeBatch(at: app.clock.now, zoneID: app.zoneID)
        do {
            try await app.perform { try $0.createBatch(batch) }
            app.router.push(.batch(batch.id))
        } catch {
            failure = UserMessage.text(for: error)
        }
    }

    private func change(_ stored: Versioned<Recipe>, _ body: (inout Recipe) -> Void) async {
        var recipe = stored.value
        body(&recipe)
        guard recipe != stored.value else { return }
        await run { [recipe] transaction in try transaction.update(recipe, expecting: stored.revision) }
    }

    private func delete(_ stored: Versioned<Recipe>) async {
        await run { try $0.delete(stored) }
        if failure == nil { dismiss() }
    }

    private func run(_ body: @escaping @Sendable (inout DiaryTransaction) throws -> Void) async {
        let name = state.value?.value.name
        do {
            try await app.update { _ in
                var transaction = DiaryTransaction(action: .saveRecipe, subject: name)
                try body(&transaction)
                return transaction
            }
            failure = nil
        } catch {
            failure = UserMessage.text(for: error)
        }
    }

    private func load() async {
        let id = recipeID
        do {
            let found = try await app.load { store in
                (recipe: try store.find(Recipe.self, id), foods: try store.fetch(FoodItem.self).map(\.value))
            }
            guard let recipe = found.recipe else { throw StoreError.notFound(RecordKey(.recipe, id)) }
            // Shown the way it would be cooked now.
            state = .loaded(Versioned(
                value: recipe.value.withProducts(from: found.foods), revision: recipe.revision, isDeleted: recipe.isDeleted,
                updatedAt: recipe.updatedAt
            ))
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

extension Recipe {
    mutating func replaceIngredient(_ component: MealComponent) {
        guard let index = ingredients.firstIndex(where: { $0.id == component.id }) else { return }
        ingredients[index] = component
    }
}
