import SwiftUI
import TrackerDomain

/// The values behind the optional resting estimate, in the person's own units. Every one may stay empty.
struct ProfileFields: View {
    @Environment(AppModel.self) private var app
    @Binding var profile: BodyProfile
    /// What stands in the field. "19" on the way to "1990" is no year yet, and the one before it stays.
    @State private var typedYear: Rational?
    @State private var logged: WeightEntry?
    private static let centimetersPerInch: Rational = "2.54"

    var body: some View {
        AmountRow(title: tr("settings.birthYear"), unit: "", value: $typedYear)
            .accessibilityIdentifier("profile.birthYear")
            .onChange(of: profile.birthYear, initial: true) { _, year in
                if year != validYear { typedYear = year.map { Rational($0) } }
            }
            .onChange(of: typedYear) {
                if typedYear == nil { profile.birthYear = nil } else if let validYear { profile.birthYear = validYear }
            }
        if typedYear != nil, validYear == nil {
            Text(tr("settings.birthYearHint", String(years.lowerBound), String(years.upperBound)))
                .font(.subheadline).foregroundStyle(.inkSoft).padding(.vertical, Space.s)
        }
        AmountRow(
            title: tr("settings.height"), unit: tr(isMetric ? "common.unit.cm" : "common.unit.inch"),
            value: converted(\.heightCentimeters, by: isMetric ? 1 : Self.centimetersPerInch)
        )
        .accessibilityIdentifier("profile.height")
        AmountRow(
            title: tr("weight.title"), unit: app.preferences.massUnit.weightName,
            value: converted(\.weightKilograms, by: app.preferences.massUnit.kilogramsPerUnit)
        )
        .accessibilityIdentifier("profile.weight")
        if let logged, logged.kilograms != profile.weightKilograms {
            // The estimate follows the weight only when the person says so.
            Button(tr("settings.useLoggedWeight", app.display.bodyWeight(logged.kilograms), app.display.dayText(app.calendar.localDate(of: logged.instant)))) {
                profile.weightKilograms = logged.kilograms
            }
            .rowActionStyle()
            .accessibilityIdentifier("profile.useLogged")
        }
        Picker(tr("settings.coefficient"), selection: $profile.coefficient) {
            Text(tr("settings.coefficient.none")).tag(RestingEstimate.Coefficient?.none)
            Text(tr("settings.coefficient.male")).tag(RestingEstimate.Coefficient?.some(.male))
            Text(tr("settings.coefficient.female")).tag(RestingEstimate.Coefficient?.some(.female))
        }
        .accessibilityIdentifier("profile.coefficient")
        .task(id: app.changeCount) { await loadWeight() }
    }

    private var isMetric: Bool { app.preferences.massUnit == .metric }
    private var years: ClosedRange<Int> { 1900...app.today.year }
    private var validYear: Int? { typedYear?.intValue.flatMap { years.contains($0) ? $0 : nil } }

    private func converted(_ path: WritableKeyPath<BodyProfile, Rational?>, by factor: Rational) -> Binding<Rational?> {
        Binding(get: { profile[keyPath: path].map { $0 / factor } }, set: { profile[keyPath: path] = $0.map { $0 * factor } })
    }

    private func loadWeight() async {
        let typed = (try? await app.load { try $0.fetch(WeightEntry.self).map(\.value) }) ?? []
        logged = (typed + app.health.weights).max { $0.instant < $1.instant }
    }
}
