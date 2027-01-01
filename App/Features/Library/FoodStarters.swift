import SwiftUI
import TrackerDomain

/// Foods that many diaries need, one tap away from the editor. What a label has to say stays empty, generic foods bring
/// their reference values, and nothing is saved before the person has looked at it.
enum FoodStarter: String, CaseIterable, Identifiable {
    case milk02, milk15, milk25, protein, ghee, eggs, cheese

    var id: String { rawValue }
    var name: String { tr("library.starter.\(rawValue)") }

    func draft(in language: AppLanguage) -> FoodDraftForm {
        func reference(_ slug: String) -> FoodDraftForm {
            ReferenceFoods[slug].map { FoodDraftForm($0.snapshot(named: language)) } ?? FoodDraftForm(name: name)
        }
        switch self {
        case .milk02: return lactoseFreeMilk("0.2")
        case .milk15: return lactoseFreeMilk("1.5")
        case .milk25: return lactoseFreeMilk("2.5")
        case .protein:
            var draft = FoodDraftForm(name: name)
            draft.dairy = .possible
            return draft
        case .ghee: return reference("butter_oil_ghee")
        case .eggs: return reference("egg_whole_raw")
        case .cheese: return reference("gouda")
        }
    }

    /// The fat content is part of the name. Everything else is on the carton.
    private func lactoseFreeMilk(_ fat: Rational) -> FoodDraftForm {
        var draft = FoodDraftForm(name: name)
        draft.basisUnit = .milliliter
        draft.values[.fat] = fat
        draft.dairy = .lactoseFree
        return draft
    }
}

/// Those that are not in the library yet.
struct FoodStarterSection: View {
    @Environment(AppModel.self) private var app
    let foods: [FoodItem]
    let onPick: (FoodStarter) -> Void

    var body: some View {
        let missing = FoodStarter.allCases.filter { starter in
            let name = starter.draft(in: app.preferences.language).name
            return !foods.contains { TextNormalizer.normalize($0.snapshot.name) == TextNormalizer.normalize(name) }
        }
        if !missing.isEmpty {
            ListSection(tr("library.starters"), note: tr("library.startersHint")) {
                FlowLayout(spacing: Space.s) {
                    ForEach(missing) { starter in
                        Button(starter.name, systemImage: "plus") { onPick(starter) }
                            .compactActionStyle()
                            .accessibilityIdentifier("library.starter.\(starter.rawValue)")
                    }
                }
                .padding(.vertical, Space.s)
                .listRowSeparator(.hidden)
            }
        }
    }
}
