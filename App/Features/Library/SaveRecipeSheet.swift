import SwiftUI
import TrackerDomain

/// Keeps ingredients as a recipe: those of a meal, those of a dish that was cooked, or none yet for a new one.
struct SaveRecipeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    private let ingredients: [MealComponent]
    private let yield: BatchYield
    private let onSaved: (UUID) -> Void
    @State private var name: String
    /// The same for a second tap on "Save".
    @State private var id = UUID()
    @State private var failure: String?
    @FocusState private var isNaming: Bool

    /// A new dish. Its ingredients are added on its own page.
    init(onSaved: @escaping (UUID) -> Void) {
        self.init(name: "", ingredients: [], yield: .undivided, onSaved: onSaved)
    }

    init(meal: MealEntry) { self.init(name: meal.displayName, ingredients: meal.components, yield: .undivided) { _ in } }

    init(batch: Batch) { self.init(name: batch.name, ingredients: batch.ingredients, yield: batch.yield) { _ in } }

    private init(name: String, ingredients: [MealComponent], yield: BatchYield, onSaved: @escaping (UUID) -> Void) {
        _name = State(initialValue: name)
        // The recipe has its own ingredients. A portion of some other dish is food that is already gone.
        self.ingredients = ingredients.map {
            MealComponent(
                food: $0.food, portion: $0.portion, link: $0.link?.batchID == nil ? $0.link : nil, assumptions: $0.assumptions
            )
        }
        self.yield = yield
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            LabelList {
                Section {
                    TextField(tr("recipe.name"), text: $name, prompt: Text(tr("recipe.name")).foregroundStyle(.inkSoft))
                        .focused($isNaming)
                        .accessibilityIdentifier("recipe.name")
                } footer: {
                    if ingredients.isEmpty { FootNote(tr("recipe.newHint")) }
                }
                if !ingredients.isEmpty {
                    ListSection(tr("recipe.ingredients")) {
                        ForEach(ingredients) { LabelRow(name: $0.food.name, value: app.display.portion($0)) }
                    }
                }
                if let failure { Notice(.problem, failure) }
            }
            .navigationTitle(tr(ingredients.isEmpty ? "recipe.new" : "meal.saveRecipe"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    TaskButton(tr("common.save")) { await save() }
                        .disabled(trimmed.isEmpty)
                        .accessibilityIdentifier("recipe.save")
                }
            }
        }
        .onAppear { isNaming = ingredients.isEmpty }
        .presentationDetents([.medium, .large])
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() async {
        let recipe = Recipe(id: id, name: trimmed, ingredients: ingredients, yield: yield)
        do {
            try await app.update { _ in
                var transaction = DiaryTransaction(action: .saveRecipe, subject: recipe.name)
                try transaction.create(recipe)
                return transaction
            }
            dismiss()
            onSaved(recipe.id)
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}
