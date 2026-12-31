import SwiftUI
import TrackerDomain

/// Where a day's burn comes from: Apple Health, and for days it knows nothing about, an optional estimate. The two
/// never mix.
struct ExpenditureSettings: View {
    @Environment(AppModel.self) private var app
    /// Values still being typed on the same screen. Without them the saved profile counts.
    var profile: BodyProfile?
    @State private var choice = Choice.none
    @State private var factor: Rational?
    @State private var reference: Rational?
    @State private var isRestored = false
    @State private var saving: Task<Void, Never>?
    @State private var failure: String?

    private enum Choice: String, CaseIterable { case none, resting, active, manual }

    /// `nil` until the last detail of the choice is there.
    private var model: ExpenditureModel? {
        switch choice {
        case .none: ExpenditureModel.none
        case .resting: .formula(activityFactor: 1)
        case .active: factor.map(ExpenditureModel.formula)
        case .manual: reference.map(ExpenditureModel.manual)
        }
    }

    private var result: ModeledExpenditure? {
        model.map { ModeledExpenditure($0, profile: profile ?? app.preferences.profile, on: app.today) }
    }

    var body: some View {
        HealthAccessRow()
        Section {
            MenuRow(title: tr("energy.model"), value: tr("energy.model.\(choice.rawValue)")) {
                Picker(tr("energy.model"), selection: saved($choice)) {
                    ForEach(Choice.allCases, id: \.self) { Text(tr("energy.model.\($0.rawValue)")).tag($0) }
                }
            }
            .accessibilityIdentifier("expenditure.model")
            .task { await restore() }
            if choice == .active { factorMenu }
            if choice == .manual {
                AmountRow(title: tr("energy.reference"), unit: tr("common.unit.kcal"), value: saved($reference))
                    .accessibilityIdentifier("expenditure.reference")
            }
            if choice != .none { outcome }
            if let failure { Notice(.problem, failure) }
        } header: {
            ListTitle(tr("energy.estimate"))
        } footer: {
            FootNote(tr(choice == .none ? "energy.modelHint" : "energy.estimateHint"))
        }
    }

    private var factorMenu: some View {
        MenuRow(
            title: tr("energy.factor"), detail: factor.map(ExpenditureText.meaning),
            value: factor.map { ExpenditureText.number(ofFactor: $0, app.display) } ?? tr("energy.factor.choose")
        ) {
            Picker(tr("energy.factor"), selection: saved($factor)) {
                ForEach(ExpenditureText.factors, id: \.self) { value in
                    Text(ExpenditureText.number(ofFactor: value, app.display) + ", " + ExpenditureText.meaning(ofFactor: value))
                        .tag(Rational?.some(value))
                }
            }
        }
        .accessibilityIdentifier("expenditure.factor")
    }

    @ViewBuilder private var outcome: some View {
        if let kilocalories = result?.kilocaloriesPerDay {
            LabeledContent(tr("energy.estimateResult"), value: tr("energy.perDay", app.display.energy(kilocalories)))
                .accessibilityIdentifier("expenditure.result")
        } else {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(missing, id: \.self) { Text($0) }
            }
            .font(.subheadline)
            .foregroundStyle(.inkSoft)
            .padding(.vertical, Space.m)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("expenditure.reason")
        }
    }

    private var missing: [String] {
        guard case .unavailable(let reasons)? = result else {
            return [tr(choice == .manual ? "energy.reason.numberMissing" : "energy.reason.factorMissing")]
        }
        // Also true for every number that is still being typed.
        if choice == .manual, reasons == [.implausibleInput] { return [tr("energy.reason.numberImplausible")] }
        return ExpenditureText.reasons(reasons)
    }

    private func restore() async {
        guard !isRestored else { return }
        isRestored = true
        switch app.preferences.expenditure {
        case .none: choice = .none
        case .formula(1): choice = .resting
        case .formula(let saved): (choice, factor) = (.active, saved)
        case .manual(let kilocalories): (choice, reference) = (.manual, kilocalories)
        }
        guard reference == nil else { return }
        // The number given at the first start is offered again instead of being asked for twice.
        let today = app.today
        reference = try? await app.load { try GoalBook.load(from: $0).dailyTarget(.totalBurnReference, on: today)?.value }
    }

    /// Saves after every change made by hand. One save waits for the one before it, and the last one wins.
    private func saved<Value>(_ value: Binding<Value>) -> Binding<Value> {
        Binding(get: { value.wrappedValue }, set: { new in
            value.wrappedValue = new
            let previous = saving
            saving = Task {
                await previous?.value
                await save()
            }
        })
    }

    private func save() async {
        // "24" on the way to "2450" is no reference yet.
        let isTyping = choice == .manual && result?.kilocaloriesPerDay == nil
        let next = isTyping ? .none : model ?? .none
        do {
            try await app.changePreferences { $0.expenditure = next }
            failure = nil
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}

/// Measured burn comes first. This is also the place in Settings where reading Apple Health is turned on and off.
private struct HealthAccessRow: View {
    @Environment(AppModel.self) private var app
    @State private var isShowingAccess = false

    var body: some View {
        if app.health.isAvailable {
            Section {
                Button { isShowingAccess = true } label: {
                    LabelRow(
                        name: tr("health.title"), value: tr(app.health.readsActivity ? "health.connected" : "health.notConnected"),
                        opens: true
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.health")
                .sheet(isPresented: $isShowingAccess) { HealthAccessSheet() }
            } header: {
                ListTitle(tr("energy.title"))
            }
        }
    }
}

enum ExpenditureText {
    /// Common multipliers of resting energy. The person picks one, nothing is picked for them.
    static let factors: [Rational] = ["1.2", "1.375", "1.55", "1.725", "1.9"]

    static func number(ofFactor factor: Rational, _ display: Display) -> String {
        "×\u{00A0}" + display.number(factor, places: 3, trimmingZeros: true)
    }

    static func meaning(ofFactor factor: Rational) -> String { tr("energy.factor.\(factor.canonicalText)") }

    /// Where a finished estimate comes from.
    static func source(of model: ExpenditureModel, _ display: Display) -> String {
        switch model {
        case .none: tr("energy.reason.notChosen")
        case .formula(1): tr("energy.formulaResting")
        case .formula(let factor): tr("energy.formula", number(ofFactor: factor, display))
        case .manual: tr("energy.formulaManual")
        }
    }

    /// Missing values share one sentence, every other reason gets its own.
    static func reasons(_ reasons: Set<ModeledExpenditure.Reason>) -> [String] {
        let inputs: [ModeledExpenditure.Reason] = [.birthYearMissing, .heightMissing, .weightMissing, .coefficientMissing]
        let missing = inputs.filter(reasons.contains).map { tr("energy.input.\($0.rawValue)") }
        return (missing.isEmpty ? [] : [tr("energy.missing", missing.joined(separator: ", "))])
            + ModeledExpenditure.Reason.allCases.filter { reasons.contains($0) && !inputs.contains($0) }
            .map { tr("energy.reason.\($0.rawValue)") }
    }
}
