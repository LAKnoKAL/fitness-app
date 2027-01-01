import SwiftUI
import TrackerDomain

/// One measurement typed by hand, for a day and without asking for the hour. An earlier one can be corrected the same way.
struct WeightEntrySheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    private let typed: Versioned<WeightEntry>?
    @State private var value: Rational?
    /// Set once somebody picks another day than the one that was open.
    @State private var picked: LocalDate?
    @State private var failure: String?
    @FocusState private var isFocused: Bool

    /// Outside these limits the number is almost certainly a typing mistake.
    private static let plausible: ClosedRange<Rational> = 20...400

    init() { typed = nil }

    init(correcting entry: Versioned<WeightEntry>, unit: MassDisplayUnit) {
        typed = entry
        _value = State(initialValue: entry.value.kilograms / unit.kilogramsPerUnit)
    }

    private var unit: MassDisplayUnit { app.preferences.massUnit }
    private var day: LocalDate {
        picked ?? typed.map { app.calendar.localDate(of: $0.value.instant) } ?? min(app.selectedDay, app.today)
    }

    private var kilograms: Rational? {
        value.map { $0 * unit.kilogramsPerUnit }.flatMap { Self.plausible.contains($0) ? $0 : nil }
    }

    var body: some View {
        NavigationStack {
            LabelList {
                AmountRow(title: tr("weight.title"), unit: unit.weightName, value: $value)
                    .focused($isFocused)
                    .accessibilityIdentifier("weight.value")
                // Noon stands for the day, so no zone can turn it into another one.
                DatePicker(
                    tr("entry.day"),
                    selection: Binding(
                        get: { app.calendar.instant(on: day, at: .noon) }, set: { picked = app.calendar.localDate(of: $0) }
                    ),
                    in: ...app.calendar.instant(on: app.today, at: .noon), displayedComponents: .date
                )
                .environment(\.timeZone, app.calendar.zone)
                .environment(\.calendar, app.calendar.pickerCalendar)
                .accessibilityIdentifier("weight.day")
                if value != nil, kilograms == nil {
                    Text(tr("weight.implausible", limit(Self.plausible.lowerBound), limit(Self.plausible.upperBound)))
                        .font(.subheadline)
                        .foregroundStyle(.inkSoft)
                        .padding(.vertical, Space.m)
                }
                if let failure { Notice(.problem, failure) }
            }
            .navigationTitle(tr("weight.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    TaskButton(tr("common.save")) { await save() }
                        .confirms(when: kilograms != nil)
                        .accessibilityIdentifier("weight.save")
                }
            }
        }
        .onAppear { isFocused = true }
        .presentationDetents([.medium, .large])
    }

    private func limit(_ kilograms: Rational) -> String {
        app.display.number(kilograms / unit.kilogramsPerUnit) + "\u{00A0}" + unit.weightName
    }

    private func save() async {
        guard let kilograms else { return }
        let now = app.clock.now, calendar = app.calendar, zoneID = app.zoneID, day = day, typed = typed
        let imported = app.health.weights, subject = app.display.bodyWeight(kilograms)
        do {
            try await app.update { store in
                let others = try store.fetch(WeightEntry.self).map(\.value) + imported
                let entry = typed?.value.corrected(to: kilograms, on: day, now: now, in: calendar, besides: others) ?? WeightEntry(
                    kilograms: kilograms, instant: WeightEntry.instant(on: day, now: now, in: calendar, besides: others), zoneID: zoneID
                )
                guard entry != typed?.value else { return nil }
                var transaction = DiaryTransaction(action: .logWeight, subject: subject)
                if let typed { try transaction.update(entry, expecting: typed.revision) } else { try transaction.create(entry) }
                return transaction
            }
            dismiss()
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}
