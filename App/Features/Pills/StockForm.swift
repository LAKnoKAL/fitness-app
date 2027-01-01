import SwiftUI
import TrackerDomain

/// A new package, or a fresh count. Recorded doses are subtracted by themselves and never entered here.
struct StockForm: View {
    enum Kind: String { case refill, count }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let product: MedicationProduct
    let kind: Kind
    @State private var units: Rational?
    @State private var threshold: Rational?
    @State private var failure: String?
    @State private var operationID = UUID()
    @FocusState private var isFocused: Bool

    init(product: MedicationProduct, kind: Kind) {
        self.product = product
        self.kind = kind
        _threshold = State(initialValue: product.stock?.refillThreshold)
    }

    private var isRefill: Bool { kind == .refill }

    var body: some View {
        NavigationStack {
            LabelList {
                Section {
                    FieldRow(tr(isRefill ? "stock.packSize" : "stock.counted")) {
                        let unit = app.display.unitWord(for: units, of: product.label)
                        HStack(spacing: Space.s) {
                            DecimalField(
                                title: tr(isRefill ? "stock.packSize" : "stock.counted") + ", " + unit, value: $units, placeholder: Display.unknown
                            )
                            .focused($isFocused)
                            .frame(minWidth: 60)
                            .accessibilityIdentifier("stock.units")
                            Text(unit).foregroundStyle(.inkSoft).accessibilityHidden(true).layoutPriority(1)
                        }
                    }
                    if !isRefill {
                        UnitsRow(title: tr("stock.threshold"), label: product.label, units: $threshold)
                            .accessibilityIdentifier("stock.threshold")
                    }
                } footer: {
                    FootNote(tr(isRefill ? "stock.refillHint" : "stock.countHint"))
                }
                if let failure { Notice(.problem, failure) }
            }
            .navigationTitle(tr(isRefill ? "stock.addPack" : "stock.recount"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
            }
            .bottomAction {
                TaskButton(tr(isRefill ? "stock.saveRefill" : "stock.saveCount")) { await save() }
                    .disabled(units == nil)
                    .accessibilityIdentifier("stock.save")
            }
        }
        .onAppear { isFocused = true }
        .presentationDetents([.medium, .large])
    }

    private func save() async {
        guard let units else { return }
        let clock = app.clock, zone = app.reminders.deviceZone, operationID = operationID
        let isRefill = isRefill, threshold = threshold, id = product.id
        do {
            try await app.update { store in
                let editor = MedicationEditor(reader: store, clock: clock, deviceZone: zone)
                var transaction = try editor.addStock(
                    StockEntry(productID: id, change: isRefill ? .refill : .count, units: units, instant: clock.now), operationID: operationID
                )
                // Counting starts to track the package, and may change when to warn. Both belong to one operation.
                if !isRefill, let stored = try store.find(MedicationProduct.self, id) {
                    var product = stored.value
                    product.stock = StockTracking(refillThreshold: threshold)
                    if product != stored.value { try transaction.update(product, expecting: stored.revision) }
                }
                return transaction
            }
            dismiss()
        } catch {
            failure = PillMessage.text(for: error)
        }
    }
}
