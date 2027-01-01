import SwiftUI
import TrackerDomain

/// Energy out on Today. It never mentions food left: movement does not change that.
struct EnergyCard: View {
    @Environment(AppModel.self) private var app
    let day: LocalDate
    @State private var records: DayEnergyRecords?
    @State private var failure: String?
    @State private var isExplaining = false

    /// Nothing is said about days ahead, nor on a device that has neither Health nor an estimate to show.
    private var hasSomethingToSay: Bool {
        day <= app.today && (app.health.isAvailable || app.preferences.expenditure != .none)
    }

    var body: some View {
        if hasSomethingToSay {
            VStack(alignment: .leading, spacing: 0) {
                if let failure {
                    Notice(.problem, failure, actionTitle: tr("common.retry")) { Task { await load() } }
                } else if let records {
                    content(records)
                } else {
                    // An empty view would never load: the page asks only for what takes up room.
                    Rule()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .reloads(for: day, in: app, load)
            .readsHealth(for: DayRange(day: day), in: app)
            .sheet(isPresented: $isExplaining) { HealthAccessSheet() }
        }
    }

    @ViewBuilder private func content(_ records: DayEnergyRecords) -> some View {
        let report = records.report(in: app)
        switch app.health.state(on: records.day) {
        case .notConnected:
            Rule()
            row(tr("energy.title"), detail: tr("energy.connectHint")) { isExplaining = true }
                .accessibilityIdentifier("energy.connect")
            Rule()
            estimate(report)
        case .problem(.unavailable): estimate(report)
        case .reading: section { row(tr("energy.title"), detail: tr("health.reading"), action: open) }
        case .nothingReadable: section { row(tr("energy.title"), detail: tr("health.nothing"), action: open) }
        case .problem(let problem): section { row(tr("energy.title"), detail: problem.text, action: open) }
        case .ready:
            if let energy = report.energy.days.first {
                Button(action: open) { EnergySummary(energy: energy, report: report) }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(tr("energy.openHint"))
                    .accessibilityIdentifier("energy.card")
            }
        }
    }

    private func section(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            Rule(weight: .heavy)
            content().accessibilityIdentifier("energy.card")
        }
    }

    private func row(_ name: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { LabelRow(name: name, value: "", detail: detail, opens: true, isStrong: true) }.buttonStyle(.plain)
    }

    /// Only for people without Health: with Health, the estimate waits on the day's own screen.
    @ViewBuilder private func estimate(_ report: Report) -> some View {
        if let kilocalories = report.modeled.points.first?.value {
            Button(action: open) {
                LabelRow(
                    name: tr("energy.estimate"), value: app.display.energy(kilocalories),
                    detail: ExpenditureText.source(of: app.preferences.expenditure, app.display), opens: true
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("energy.estimate")
            Rule()
        }
    }

    private func open() { app.router.push(.activity(records?.day ?? day)) }

    private func load() async {
        do {
            records = try await DayEnergyRecords.load(day, in: app)
            failure = nil
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}

/// Burn, balance and movement of one day in three rows.
private struct EnergySummary: View {
    @Environment(AppModel.self) private var app
    let energy: DayEnergy
    let report: Report

    var body: some View {
        let words = EnergyWords(energy: energy, display: app.display)
        VStack(alignment: .leading, spacing: 0) {
            if words.burn == nil {
                Rule(weight: .heavy)
                recordedPart(words)
            } else {
                BurnBar(energy: energy, weight: .heavy)
                LabelRow(
                    name: words.burnTitle, value: words.burnValue + "\u{00A0}" + app.display.energyUnit,
                    detail: [parts, words.gap].compactMap(\.self).joined(separator: "\n"), opens: true, isStrong: true
                )
                Rule()
                LabelRow(
                    name: words.balanceTitle, value: words.balanceValue, detail: words.balanceMeaning ?? words.shortReason,
                    isMissing: words.balance == nil
                )
            }
            Rule()
            LabelRow(
                name: tr("activity.steps"), value: MovementText.steps(report, app.display), isMissing: report[.steps]?.figure.actual == nil
            )
            if let workouts {
                Rule()
                LabelRow(name: tr("activity.workouts"), value: workouts)
            }
            Rule()
            VStack(alignment: .leading, spacing: Space.s) {
                if let problem = app.health.problem { Notice(.caution, problem.text) }
                FootNote(
                    [energy.refreshedAt.map { tr("energy.synced", app.moment($0)) }, tr("energy.budgetUntouched")].compactMap(\.self)
                        .joined(separator: " ")
                )
            }
            .padding(.top, Space.s)
        }
        .contentShape(.rect)
    }

    /// An iPhone without a watch records no resting energy. What is there is shown under its own name, never as the burn.
    private func recordedPart(_ words: EnergyWords) -> some View {
        let (name, value) = energy.active.value.map { ("energy.active", $0) } ?? energy.resting.value.map { ("energy.resting", $0) }
            ?? ("energy.title", nil)
        return LabelRow(
            name: tr(name), value: value.map { app.display.energy($0) } ?? "", detail: words.shortReason, opens: true, isStrong: true
        )
    }

    private var parts: String {
        tr("energy.parts", app.display.energy(energy.resting.value, unit: false), app.display.energy(energy.active.value))
    }

    /// A workout belongs to the day it began, here as in the Diary.
    private var workouts: String? {
        let names = report.workouts.filter { app.calendar.localDate(of: $0.start) == energy.date }.map(MovementText.name)
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }
}

/// The burn as one line: rest in ink, movement in clay. Hours still ahead and hours without data stay empty.
struct BurnBar: View {
    @Environment(AppModel.self) private var app
    let energy: DayEnergy
    let weight: Rule.Weight

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width * recordedShare
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.hairline)
                if let resting = restingShare {
                    HStack(spacing: Space.xs) {
                        Rectangle().fill(Theme.ink).frame(width: max(width * resting - Space.xs, 0))
                        Rectangle().fill(Theme.clay).frame(width: width * (1 - resting))
                    }
                }
            }
        }
        .frame(height: weight.rawValue)
        .accessibilityHidden(true)
    }

    private var restingShare: Double? {
        guard let resting = energy.resting.value?.doubleValue, let active = energy.active.value?.doubleValue,
              resting + active > 0 else { return nil }
        return resting / (resting + active)
    }

    private var recordedShare: Double {
        guard let until = energy.recordedUntil else { return 1 }
        let day = app.calendar.interval(of: energy.date)
        let recorded = until.timeIntervalSince(day.lowerBound) - (energy.gap ?? 0)
        return min(max(recorded / day.upperBound.timeIntervalSince(day.lowerBound), 0), 1)
    }
}
