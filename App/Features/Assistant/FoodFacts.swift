import SwiftUI
import TrackerDomain

/// Everything printed on a pack, to compare with it. Closed at first: the amount and the button matter more than the salt.
struct FoodFacts: View {
    @Environment(AppModel.self) private var app
    let food: FoodSnapshot
    let onEdit: () -> Void
    @State private var showsAll = false

    var body: some View {
        DisclosureGroup(isExpanded: $showsAll) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(shown, id: \.self) { id in
                    Rule(weight: id == .energy ? .light : .hairline)
                    LabelRow(
                        name: app.display.name(id), value: app.display.amount(id, food.nutrients[id]), isStrong: id == .energy
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("label.\(id.rawValue)")
                }
                packageRow
                if let barcode = food.barcode {
                    Rule()
                    LabelRow(name: tr("picture.barcode"), value: barcode).accessibilityIdentifier("label.barcode")
                }
                Button(tr("label.edit"), action: onEdit)
                    .compactActionStyle()
                    .padding(.vertical, Space.s)
                    .accessibilityIdentifier("label.edit")
            }
        } label: {
            Text(tr("label.allValues")).padding(.vertical, Space.s).accessibilityIdentifier("label.all")
        }
        .labelDisclosure()
    }

    private var shown: [NutrientID] {
        let main: [NutrientID] = [.energy, .protein, .fat, .saturatedFat, .carbohydrate, .sugars, .fiber, .salt]
        let extra = food.nutrients.amounts.keys.filter { !main.contains($0) }.sorted { $0.rawValue < $1.rawValue }
        return main.filter { food.nutrients[$0] != nil || [.energy, .protein, .fat, .carbohydrate].contains($0) } + extra
    }

    /// Said next to the number, because a pack weight is easily taken for an amount eaten.
    @ViewBuilder private var packageRow: some View {
        let content = food.packaging.netWeight.map { app.display.measure($0, .gram) }
            ?? food.packaging.netVolume.map { app.display.measure($0, .milliliter) }
        if let content {
            Rule()
            let drained = food.packaging.drainedWeight.map { tr("label.drained", app.display.measure($0, .gram)) }
            LabelRow(name: tr("food.netContent"), value: content, detail: tr("label.netIsNotEaten"), valueDetail: drained)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("label.netContent")
        }
    }
}
