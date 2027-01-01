import SwiftUI
import TrackerDomain

/// Exactly what is read from Apple Health and where it stays. Before connecting it asks, afterwards it can stop.
struct HealthAccessSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// Stays as it was when the sheet opened, so the page does not turn into the other one while it closes.
    @State private var isConnected = false
    @State private var isWaiting = false
    @State private var isStopping = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            page
                .navigationTitle(tr("health.title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: isConnected ? .confirmationAction : .cancellationAction) {
                        Button(tr(isConnected ? "common.done" : "health.notNow")) { dismiss() }
                            .accessibilityIdentifier("health.close")
                    }
                }
        }
        .labelStyles()
        .onAppear { isConnected = app.health.readsActivity }
        .confirmationDialog(
            tr(app.health.readsWeight ? "health.stopEnergyQuestion" : "health.stopQuestion"), isPresented: $isStopping,
            titleVisibility: .visible
        ) {
            Button(tr("health.stopConfirm"), role: .destructive) { change { try await app.health.disconnectActivity(in: app) } }
        } message: {
            Text(tr(app.health.readsWeight ? "health.stopEnergyEffect" : "health.stopEffect"))
        }
    }

    @ViewBuilder private var page: some View {
        if isConnected {
            content
        } else {
            content.bottomAction {
                VStack(spacing: Space.s) {
                    if let failure { Notice(.problem, failure) }
                    Button(tr("health.connect")) { change { try await app.health.connectActivity(in: app) } }
                        .disabled(isWaiting)
                        .accessibilityIdentifier("health.connect")
                }
            }
        }
    }

    private var content: some View {
        LabelPage {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(tr(isConnected ? "health.readsTitle" : "health.introTitle"))
                    .font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Text(tr("health.introLead")).foregroundStyle(.inkSoft)
            }
            VStack(alignment: .leading, spacing: 0) {
                Rule(weight: .heavy)
                fact(tr("health.data.energy"), tr("health.data.energyDetail"))
                Rule()
                fact(tr("health.data.movement"), tr("health.data.movementDetail"))
                Rule()
                fact(tr("health.data.workouts"), tr("health.data.workoutsDetail"))
            }
            VStack(alignment: .leading, spacing: 0) {
                Rule(weight: .heavy)
                fact(tr("health.readOnly"), tr("health.readOnlyDetail"))
                Rule()
                fact(tr("health.onPhone"), tr("health.onPhoneDetail"))
                Rule()
                fact(
                    tr("health.weightSeparate"), tr(app.health.readsWeight ? "health.weightIsReadDetail" : "health.weightSeparateDetail")
                )
            }
            if isConnected { stop } else { FootNote(tr("health.nextStep")) }
        }
    }

    private var stop: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rule()
            Button(tr("health.stop"), role: .destructive) { isStopping = true }
                .rowActionStyle()
                .disabled(isWaiting)
                .accessibilityIdentifier("health.stop")
            if let failure { Notice(.problem, failure).padding(.bottom, Space.s) }
            FootNote(tr("health.whereToChange"))
        }
    }

    private func fact(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(title).fontWeight(.semibold)
            Text(detail).font(.subheadline).foregroundStyle(.inkSoft)
        }
        .padding(.vertical, Space.m)
        .accessibilityElement(children: .combine)
    }

    private func change(_ body: @escaping () async throws -> Void) {
        isWaiting = true
        Task {
            defer { isWaiting = false }
            do {
                try await body()
                dismiss()
            } catch {
                failure = HealthModel.Problem(error).text
            }
        }
    }
}
