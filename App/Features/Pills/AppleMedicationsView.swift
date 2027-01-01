import SwiftUI
import TrackerDomain

/// Optional, read-only look at the Medications list of Apple Health. Everything it finds is a question; nothing is
/// linked, created or recorded by itself, and nothing is ever written back.
struct AppleMedicationsView: View {
    @Environment(AppModel.self) private var app
    @State private var state = Stage.explanation
    @State private var failure: String?
    @State private var isWorking = false
    @State private var creating: AppleMedication?

    private enum Stage { case explanation, review(AppleReview) }

    private var reader: any AppleMedicationReading { app.reminders.appleMedications }

    var body: some View {
        LabelList {
            Section {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text(tr("appleMeds.headline")).font(.title2.weight(.bold))
                    Text(tr("appleMeds.explain")).foregroundStyle(.inkSoft)
                }
                .padding(.vertical, Space.s)
                .listRowSeparator(.hidden)
                if !reader.isSupported { Notice(.info, tr("appleMeds.problem.unavailable")).accessibilityIdentifier("appleMeds.unsupported") }
            }
            if let failure { Notice(.problem, failure).accessibilityIdentifier("appleMeds.failure") }
            if case .review(let review) = state { ReviewSections(review: review, actions: actions) }
        }
        .navigationTitle(tr("appleMeds.title"))
        .navigationBarTitleDisplayMode(.inline)
        .bottomAction {
            Button(tr(isReviewing ? "appleMeds.chooseMore" : "appleMeds.choose")) { Task { await askAndLoad() } }
                .disabled(!reader.isSupported || isWorking)
                .accessibilityIdentifier("appleMeds.choose")
        }
        .sheet(item: $creating) { medication in
            ProductEditorSheet(draft: ProductDraft(
                category: .medication, name: medication.name, healthLink: AppleHealthLink(medicationID: medication.id)
            ))
            .labelStyles()
        }
        .onChange(of: app.changeCount) { if isReviewing { Task { await load() } } }
        // New doses of a linked product are why somebody comes back here, and reading what was allowed before asks nothing.
        .task { if reader.isSupported, !isReviewing, await hasLinks() { await load(isAsked: false) } }
    }

    private var isReviewing: Bool { if case .review = state { true } else { false } }

    private var actions: ReviewActions {
        ReviewActions(
            link: { product, medication in Task { await change { try $0.link(product, toAppleMedication: medication) } } },
            unlink: { product in Task { await change { try $0.link(product, toAppleMedication: nil) } } },
            create: { creating = $0 },
            confirm: { proposal, units in Task { await confirm(proposal, units) } },
            decline: { proposal in Task { await change { try $0.declineAppleDose(proposal.id, productID: proposal.productID) } } }
        )
    }

    private func askAndLoad() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await reader.requestAccess()
        } catch {
            return failure = PillMessage.text(for: error)
        }
        await load()
    }

    private func hasLinks() async -> Bool {
        (try? await app.load { try $0.fetch(MedicationProduct.self).contains { $0.value.healthLink != nil } }) ?? false
    }

    /// Two weeks are enough to catch up with, and few enough to look through. Where nobody asked, as on a new iPhone with an
    /// imported diary, nothing to show means that the explanation stays.
    private func load(isAsked: Bool = true) async {
        let clock = app.clock, calendar = app.calendar, today = app.today
        let range = DayRange(start: today.adding(days: -13), end: today.adding(days: 1))
        do {
            let medications = try await reader.medications()
            guard isAsked || !medications.isEmpty else { return }
            let doses = try await reader.doses(in: calendar.interval(of: range).lowerBound..<clock.now)
            state = .review(try await app.load { store in
                let products = try store.fetch(MedicationProduct.self).map(\.value)
                let wide = DayRange(start: range.start.adding(days: -1), end: range.end.adding(days: 1))
                return AppleReview(
                    medications: medications,
                    review: AppleMedicationReconciler.review(
                        medications: medications, doses: doses, products: products,
                        schedules: try store.fetch(ScheduleRevision.self).map(\.value),
                        ledger: try DoseLedger.load(wide, calendar: calendar, from: store), now: clock.now
                    ),
                    products: Dictionary(products.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                )
            })
            failure = nil
        } catch {
            if isAsked { failure = PillMessage.text(for: error) }
        }
    }

    private func change(_ plan: @escaping @Sendable (MedicationEditor) throws -> DiaryTransaction) async {
        let clock = app.clock, zone = app.reminders.deviceZone
        do {
            try await app.update { try plan(MedicationEditor(reader: $0, clock: clock, deviceZone: zone)) }
        } catch {
            failure = PillMessage.text(for: error)
        }
    }

    private func confirm(_ proposal: AppleMedicationReview.ProposedDose, _ units: Rational?) async {
        let clock = app.clock, zoneID = app.reminders.deviceZone.identifier
        do {
            try await app.update { try DoseRecorder(reader: $0, clock: clock, zoneID: zoneID).confirm(proposal, units: units) }
        } catch {
            failure = PillMessage.text(for: error)
        }
    }
}

nonisolated struct AppleReview: Sendable {
    let medications: [AppleMedication]
    let review: AppleMedicationReview
    let products: [UUID: MedicationProduct]

    func name(of medicationID: String) -> String { medications.first { $0.id == medicationID }?.name ?? "" }
}

private struct ReviewActions {
    let link: (UUID, String) -> Void
    let unlink: (UUID) -> Void
    let create: (AppleMedication) -> Void
    let confirm: (AppleMedicationReview.ProposedDose, Rational?) -> Void
    let decline: (AppleMedicationReview.ProposedDose) -> Void
}

private struct ReviewSections: View {
    @Environment(AppModel.self) private var app
    let review: AppleReview
    let actions: ReviewActions

    var body: some View {
        let found = review.review
        if review.medications.isEmpty {
            Section { EmptyNote(tr("appleMeds.empty"), hint: tr("appleMeds.emptyHint")).listRowSeparator(.hidden) }
        }
        if !found.doubleReminders.isEmpty {
            ListSection(tr("appleMeds.double"), note: tr("appleMeds.doubleHint")) {
                ForEach(found.doubleReminders, id: \.self) { item in
                    Text(tr("appleMeds.doubleRow", review.products[item.productID]?.label.name ?? review.name(of: item.medicationID)))
                        .padding(.vertical, Space.m)
                        .accessibilityIdentifier("appleMeds.double")
                }
            }
        }
        if !found.possibleLinks.isEmpty {
            ListSection(tr("appleMeds.similar"), note: tr("appleMeds.similarHint")) {
                ForEach(found.possibleLinks, id: \.self) { link in
                    MedicationQuestion(medication: link.medication, candidates: link.productIDs.compactMap { review.products[$0] }, actions: actions)
                }
            }
        }
        if !found.unmatched.isEmpty {
            ListSection(tr("appleMeds.unmatched")) {
                ForEach(found.unmatched) { medication in
                    MedicationQuestion(medication: medication, candidates: [], actions: actions)
                }
            }
        }
        if !found.doses.isEmpty {
            ListSection(tr("appleMeds.doses"), note: tr("appleMeds.dosesHint")) {
                ForEach(found.doses) { dose in
                    if let product = review.products[dose.productID] { ProposedDoseRow(proposal: dose, product: product, actions: actions) }
                }
            }
        }
        let linked = review.products.values.filter { $0.healthLink != nil }.sorted { $0.label.name < $1.label.name }
        if !linked.isEmpty {
            ListSection(tr("appleMeds.linked"), note: tr("appleMeds.linkedHint")) {
                ForEach(linked) { product in
                    VStack(alignment: .leading, spacing: 0) {
                        LabelRow(name: product.label.name, value: "", detail: review.name(of: product.healthLink?.medicationID ?? ""))
                        Button(tr("appleMeds.unlink")) { actions.unlink(product.id) }
                            .compactActionStyle()
                            .accessibilityLabel(tr("appleMeds.unlinkOf", product.label.name))
                            .accessibilityIdentifier("appleMeds.unlink")
                            .padding(.bottom, Space.m)
                    }
                }
            }
        }
    }
}

/// "Is this the same thing?" for one Apple medication.
private struct MedicationQuestion: View {
    let medication: AppleMedication
    let candidates: [MedicationProduct]
    let actions: ReviewActions

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(medication.name).fontWeight(.semibold)
            FlowLayout(spacing: Space.s) {
                ForEach(candidates) { product in
                    Button(tr("appleMeds.same", product.label.name)) { actions.link(product.id, medication.id) }
                        .accessibilityIdentifier("appleMeds.link")
                }
                Button(tr(candidates.isEmpty ? "appleMeds.create" : "appleMeds.other")) { actions.create(medication) }
                    .accessibilityIdentifier("appleMeds.create")
            }
            .compactActionStyle()
        }
        .padding(.vertical, Space.m)
    }
}

/// One dose Apple Health has. The person says whether it belongs in the diary, and how much it was if Apple does not.
private struct ProposedDoseRow: View {
    @Environment(AppModel.self) private var app
    let proposal: AppleMedicationReview.ProposedDose
    let product: MedicationProduct
    let actions: ReviewActions
    @State private var units: Rational?

    private var isTaken: Bool { proposal.dose.status == .taken }
    /// Linking to a recorded dose keeps the amount that is already there.
    private var needsAmount: Bool {
        if case .recorded = proposal.match { return false }
        return isTaken && proposal.dose.units == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            LabelRow(
                name: product.label.name, value: isTaken ? app.display.units(proposal.dose.units, of: product.label) : tr("dose.state.skipped"),
                detail: app.display.moment(
                    proposal.dose.instant, in: app.reminders.deviceZone.identifier, today: app.reminders.today, phone: app.reminders.deviceZone
                ) + "\u{00A0}· " + match
            )
            if needsAmount { UnitsRow(title: tr("appleMeds.howMuch"), label: product.label, units: $units) }
            FlowLayout(spacing: Space.s) {
                Button(tr(isLink ? "appleMeds.linkDose" : "appleMeds.addDose")) { actions.confirm(proposal, units) }
                    .disabled(needsAmount && units?.isPositive != true)
                    .accessibilityIdentifier("appleMeds.confirmDose")
                Button(tr("appleMeds.declineDose")) { actions.decline(proposal) }.accessibilityIdentifier("appleMeds.declineDose")
            }
            .compactActionStyle()
        }
        .padding(.bottom, Space.m)
    }

    private var isLink: Bool { if case .recorded = proposal.match { true } else { false } }

    private var match: String {
        switch proposal.match {
        case .recorded: tr("appleMeds.match.recorded")
        case .planned: tr("appleMeds.match.planned")
        case .new: tr("appleMeds.match.new")
        }
    }
}
