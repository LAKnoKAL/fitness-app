import SwiftUI
import TrackerDomain

/// Finds a food in this order: eaten recently, saved by the person, reference table. Works offline.
struct FoodPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onPick: (MealComponent) -> Void
    @State private var path: [FoodPickerStep] = []

    var body: some View {
        NavigationStack(path: $path) {
            FoodPickerList(path: $path)
                .navigationTitle(tr("entry.addFood"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
                }
                .navigationDestination(for: FoodPickerStep.self) { step in
                    FoodPickerStepView(step: step, path: $path) { component in
                        onPick(component)
                        dismiss()
                    }
                }
        }
    }
}

enum FoodPickerStep: Hashable {
    case amount(MealComponent)
    case newFood(name: String)
    case caloriesOnly
}

/// Screens after the list, shared by every sheet that lets you pick a food.
struct FoodPickerStepView: View {
    let step: FoodPickerStep
    @Binding var path: [FoodPickerStep]
    let onPick: (MealComponent) -> Void

    var body: some View {
        switch step {
        case .amount(let component):
            QuantityForm(component: component, doneTitle: tr("common.add"), onSave: onPick)
        case .newFood(let name):
            FoodEditorForm(draft: FoodDraftForm(name: name), itemID: nil) { item in
                path[path.count - 1] = .amount(MealComponent(
                    food: item.snapshot, portion: .unknown(for: item.snapshot), link: .food(item.id)
                ))
            }
        case .caloriesOnly:
            CaloriesOnlyForm(onPick: onPick)
        }
    }
}

struct FoodPickerList: View {
    @Environment(AppModel.self) private var app
    @Binding var path: [FoodPickerStep]
    /// Foods that fit what was written, offered above everything else.
    var suggestions: [FoodMatch] = []
    var onSuggestion: (FoodMatch) -> Void = { _ in }
    @State private var query = ""
    @State private var library: [FoodItem] = []
    @State private var recent: [MealComponent] = []
    @State private var failure: String?
    /// Answer of the server, for exactly these words.
    @State private var online: (query: String, foods: [FoodSnapshot])?
    @State private var isSearchingOnline = false
    @State private var asked: String?

    var body: some View {
        LabelList {
            Section {
                Button(tr("entry.newFood"), systemImage: "square.and.pencil") { path.append(.newFood(name: query)) }
                    .rowActionStyle()
                    .accessibilityIdentifier("picker.newFood")
                Button(tr("entry.caloriesOnly"), systemImage: "flame") { path.append(.caloriesOnly) }
                    .rowActionStyle()
                    .accessibilityIdentifier("picker.caloriesOnly")
            }
            if let failure { Notice(.problem, failure) }
            if query.isEmpty, !suggestions.isEmpty {
                ListSection(tr("assistant.closeMatches")) {
                    ForEach(suggestions) { match in FoodRow(food: match.food, opens: false) { onSuggestion(match) } }
                }
            }
            if !shownRecent.isEmpty {
                ListSection(tr("entry.recent")) {
                    ForEach(shownRecent) { component in
                        FoodRow(food: component.food, amount: app.display.portion(component)) {
                            path.append(.amount(fresh(component)))
                        }
                    }
                }
            }
            if !shownLibrary.isEmpty {
                ListSection(tr("library.mine")) {
                    ForEach(shownLibrary) { item in
                        FoodRow(food: item.snapshot, isFavorite: item.isFavorite) { path.append(.amount(component(of: item))) }
                    }
                }
            }
            if !shownReference.isEmpty {
                Section {
                    ForEach(shownReference) { food in
                        let snapshot = food.snapshot(named: app.preferences.language)
                        FoodRow(food: snapshot) {
                            path.append(.amount(MealComponent(food: snapshot, portion: .unknown(for: snapshot))))
                        }
                    }
                } header: {
                    ListTitle(tr("library.reference"))
                } footer: {
                    FootNote(tr("library.referenceFooter"))
                }
            }
            onlineResults
            if !query.isEmpty, shownRecent.isEmpty, shownLibrary.isEmpty, shownReference.isEmpty, online?.foods.isEmpty ?? true {
                EmptyNote(tr("entry.nothingFound", query), hint: tr("entry.nothingFoundHint"))
            }
        }
        .asksForLookup(of: $asked) { words in Task { await searchOnline(words) } }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(tr("entry.searchFoods")))
        .reloads(for: 0, in: app, load)
    }

    /// The person's own server may know more foods. It is asked only by a tap, never while typing.
    @ViewBuilder private var onlineResults: some View {
        let search = app.cloud.search(.genericFoods, in: app)
        if !query.isEmpty, search != .unavailable {
            Section {
                if let online, online.query == query {
                    ForEach(online.foods, id: \.id) { food in
                        FoodRow(food: food) { Task { await pick(food) } }.disabled(isSearchingOnline)
                    }
                    if online.foods.isEmpty { FootNote(tr("lookup.englishOnly")) }
                } else {
                    if let words = englishWords {
                        Button(tr(isSearchingOnline ? "lookup.searching" : "lookup.search", words), systemImage: "magnifyingglass") {
                            if search == .allowed { Task { await searchOnline(words) } } else { asked = words }
                        }
                        .rowActionStyle()
                        .disabled(isSearchingOnline)
                        .accessibilityIdentifier("picker.online")
                    }
                    if englishWords != query { FootNote(tr("lookup.englishOnly")).accessibilityIdentifier("picker.englishOnly") }
                }
            } header: {
                ListTitle("USDA FoodData Central")
            }
        }
    }

    /// USDA describes foods in English, and Ukrainian words would find nothing. A food of the bundled table lends its
    /// English name. `nil` when nobody here knows one.
    private var englishWords: String? {
        query.contains(/\p{Script=Latin}/) ? query : shownReference.first?.snapshot(named: .english).name
    }

    private func pick(_ found: FoodSnapshot) async {
        isSearchingOnline = true
        defer { isSearchingOnline = false }
        let food = await app.cloud.details(of: found, in: app)
        path.append(.amount(MealComponent(food: food, portion: .unknown(for: food))))
    }

    private func searchOnline(_ words: String) async {
        let asked = query
        isSearchingOnline = true
        defer { isSearchingOnline = false }
        do {
            online = (asked, try await app.cloud.foods(words, in: app))
            failure = nil
        } catch let problem as FoodLookupError {
            failure = CloudText.failure(problem)
        } catch {
            failure = UserMessage.text(for: error)
        }
    }

    private var shownRecent: [MealComponent] {
        query.isEmpty ? Array(recent.prefix(8)) : NameMatcher.matches(query, in: recent) { [$0.food.name] }
    }

    private var shownLibrary: [FoodItem] {
        query.isEmpty ? library : NameMatcher.matches(query, in: library) { [$0.snapshot.name, $0.snapshot.brand ?? ""] + $0.aliases }
    }

    private var shownReference: [ReferenceFood] { ReferenceFoods.search(query) }

    /// Same food and usual amount under a new identity. An amount that nobody knew is asked for again.
    private func fresh(_ component: MealComponent) -> MealComponent {
        guard component.portion.problem != .missing(.amount) else {
            return MealComponent(food: component.food, portion: .unknown(for: component.food), link: component.link)
        }
        return MealComponent(food: component.food, quantity: component.portion.entered, link: component.link)
    }

    private func component(of item: FoodItem) -> MealComponent {
        let portion = item.defaultQuantity.map { Portion($0, for: item.snapshot) } ?? .unknown(for: item.snapshot)
        return MealComponent(food: item.snapshot, portion: portion, link: .food(item.id))
    }

    private func load() async {
        let now = app.clock.now
        do {
            (library, recent) = try await app.load { store in
                let items = try store.fetch(FoodItem.self).map(\.value).sorted {
                    ($0.isFavorite ? 0 : 1, $0.snapshot.name) < ($1.isFavorite ? 0 : 1, $1.snapshot.name)
                }
                let window = RecordQuery(instants: now.addingTimeInterval(-90 * 86_400)..<now.addingTimeInterval(86_400))
                return (items, MealSuggestions.recentComponents(from: try store.fetch(MealEntry.self, window).map(\.value)))
            }
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}

struct FoodRow: View {
    @Environment(AppModel.self) private var app
    let food: FoodSnapshot
    var amount: String?
    var isFavorite = false
    /// A tap leads to another page. Otherwise it takes this food at once.
    var opens = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LabelRow(name: food.name, value: amount ?? "", detail: detail, opens: opens)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("food.row")
    }

    private var detail: String {
        let energy = app.display.energy(food.nutrients[.energy]?.value)
            + " / " + app.display.measure(food.basis.amount, food.basis.unit)
        return [food.brand, energy, isFavorite ? tr("library.favorite").lowercased() : nil].compactMap(\.self).joined(separator: " · ")
    }
}

/// For a meal where only the number is known, such as a restaurant menu with kcal.
struct CaloriesOnlyForm: View {
    @Environment(AppModel.self) private var app
    let onPick: (MealComponent) -> Void
    @State private var name = ""
    @State private var energy: Rational?
    @State private var protein: Rational?
    @FocusState private var nameIsFocused: Bool

    var body: some View {
        LabelList {
            Section {
                TextField(tr("food.name"), text: $name, prompt: Text(tr("food.name")).foregroundStyle(.inkSoft))
                    .focused($nameIsFocused)
                    .accessibilityIdentifier("calories.name")
                AmountRow(title: tr("nutrient.energy"), unit: tr("common.unit.kcal"), value: $energy)
                AmountRow(title: tr("nutrient.protein"), unit: tr("common.unit.g"), value: $protein)
            } footer: {
                FootNote(tr("entry.caloriesOnlyHint"))
            }
        }
        .navigationTitle(tr("entry.caloriesOnly"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(tr("common.add"), action: add)
                    .disabled(energy == nil)
                    .accessibilityIdentifier("calories.add")
            }
        }
        .onAppear { nameIsFocused = true }
    }

    private func add() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let food = FoodSnapshot(
            name: trimmed.isEmpty ? tr("entry.unnamedFood") : trimmed, basis: Measure(1, .serving),
            nutrients: NutrientVector(energy: energy, protein: protein, fat: nil, carbohydrate: nil), state: .asPrepared
        )
        onPick(MealComponent(food: food, quantity: EnteredQuantity(1, .serving)))
    }
}
