import SwiftUI
import TrackerDomain

/// Two short steps. Targets are optional, and Health or notifications are asked for later, when needed.
struct OnboardingView: View {
    @Environment(AppModel.self) private var app
    @State private var isSettingTargets = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    // First of all, so that nobody has to read a page in the other language to find it.
                    ChoiceRow(
                        options: [AppLanguage.ukrainian, .english], selection: language, title: { $0 == .ukrainian ? "Українська" : "English" },
                        id: { "onboarding.language." + $0.rawValue }
                    )
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(tr("settings.language"))
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text(tr("onboarding.title")).font(.largeTitle.weight(.bold)).accessibilityAddTraits(.isHeader)
                        Text(tr("onboarding.subtitle")).font(.title3)
                    }
                    VStack(alignment: .leading, spacing: Space.m) {
                        Rule()
                        Text(tr("onboarding.private"))
                        Rule()
                        Text(tr("onboarding.confirm"))
                    }
                    // The one thing here that can go wrong.
                    LabelSection(tr("onboarding.backup")) { Text(tr("onboarding.backupDetail")) }
                }
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.l)
            }
            .background(Theme.paper)
            // There is no bar above, and text that scrolls up would run into the clock.
            .safeAreaInset(edge: .top, spacing: 0) { Theme.paper.frame(height: 0).background(Theme.paper, ignoresSafeAreaEdges: .top) }
            .bottomAction {
                Button(tr("onboarding.start")) { isSettingTargets = true }.accessibilityIdentifier("onboarding.start")
            }
            .navigationDestination(isPresented: $isSettingTargets) { StartingValuesView() }
        }
    }

    private var language: Binding<AppLanguage> {
        Binding(get: { app.preferences.language }, set: { value in
            Task { try? await app.changePreferences { $0.language = value } }
        })
    }
}

/// Daily targets and food preferences. Everything can stay empty and be set later.
struct StartingValuesView: View {
    @Environment(AppModel.self) private var app
    @State private var values = StartingValues()
    @State private var preset = PrivatePreset.bundled()
    @State private var usedPreset = false
    @State private var failure: String?

    var body: some View {
        LabelList {
            if let preset, !usedPreset {
                Section {
                    Button(tr("onboarding.usePreset"), systemImage: "person.crop.circle.badge.checkmark") { fill(from: preset) }
                        .rowActionStyle()
                        .accessibilityIdentifier("onboarding.preset")
                } footer: {
                    ListNote(tr("onboarding.presetHint"))
                }
            }
            Section {
                AmountRow(title: tr("nutrient.energy"), unit: tr("common.unit.kcal"), value: $values.energy)
                    .accessibilityIdentifier("onboarding.energy")
                AmountRow(title: tr("nutrient.protein"), unit: tr("common.unit.g"), value: $values.protein)
                AmountRow(title: tr("nutrient.fat"), unit: tr("common.unit.g"), value: $values.fat)
                AmountRow(title: tr("nutrient.carbohydrate"), unit: tr("common.unit.g"), value: $values.carbohydrate)
            } header: {
                ListTitle(tr("onboarding.targets"))
            } footer: {
                ListNote(tr("onboarding.targetsHint"))
            }
            ListSection(tr("settings.diet")) {
                Toggle(tr("settings.lactose"), isOn: $values.isLactoseIntolerant)
                Toggle(tr("settings.milkAllergy"), isOn: $values.hasMilkAllergy)
            }
            if usedPreset {
                Section {
                    ProfileFields(profile: $values.profile)
                    AmountRow(title: tr("onboarding.goalWeight"), unit: app.preferences.massUnit.weightName, value: Binding(
                        get: { values.goalWeight.map { $0 / app.preferences.massUnit.kilogramsPerUnit } },
                        set: { values.goalWeight = $0.map { $0 * app.preferences.massUnit.kilogramsPerUnit } }
                    ))
                    AmountRow(title: tr("onboarding.maintenance"), unit: tr("common.unit.kcal"), value: $values.maintenance)
                } header: {
                    ListTitle(tr("settings.profile"))
                } footer: {
                    ListNote(tr("onboarding.maintenanceHint"))
                }
                Section {
                    AmountRow(title: tr("onboarding.steps"), unit: "", value: $values.steps).accessibilityIdentifier("onboarding.steps")
                    AmountRow(title: tr("onboarding.trainings"), unit: "", value: $values.trainings)
                    AmountRow(title: tr("onboarding.trainingMinutes"), unit: tr("report.minutes"), value: $values.trainingMinutes)
                    MenuRow(
                        title: tr("energy.factor"), detail: values.activityFactor.map(ExpenditureText.meaning),
                        value: values.activityFactor.map { ExpenditureText.number(ofFactor: $0, app.display) } ?? tr("energy.model.none")
                    ) {
                        Picker(tr("energy.factor"), selection: $values.activityFactor) {
                            Text(tr("energy.model.none")).tag(Rational?.none)
                            ForEach(ExpenditureText.factors, id: \.self) { value in
                                Text(ExpenditureText.number(ofFactor: value, app.display) + ", " + ExpenditureText.meaning(ofFactor: value))
                                    .tag(Rational?.some(value))
                            }
                        }
                    }
                    .accessibilityIdentifier("onboarding.factor")
                } header: {
                    ListTitle(tr("onboarding.movement"))
                } footer: {
                    ListNote(tr("onboarding.movementHint"))
                }
            }
            if let failure { Notice(.problem, failure) }
        }
        .navigationTitle(tr("onboarding.targetsTitle"))
        .navigationBarTitleDisplayMode(.inline)
        .bottomAction {
            TaskButton(tr(values.storesSomething ? "onboarding.finish" : "onboarding.skipTargets")) { await finish() }
                .accessibilityIdentifier("onboarding.finish")
        }
    }

    private func fill(from preset: PrivatePreset) {
        // An allergy that was switched on already is no part of the preset.
        let hasMilkAllergy = values.hasMilkAllergy
        values = StartingValues(preset, year: app.today.year)
        values.hasMilkAllergy = hasMilkAllergy
        usedPreset = true
    }

    private func finish() async {
        let goals = values.goals(today: app.today, now: app.clock.now, calendar: app.calendar, from: usedPreset ? .onboardingPreset : .user)
        var changed = app.preferences
        values.apply(to: &changed)
        changed.hasFinishedOnboarding = true
        do {
            if !goals.isEmpty {
                try await app.update { _ in
                    var transaction = DiaryTransaction(action: .setGoal, isUserVisible: false)
                    for goal in goals { try transaction.create(goal) }
                    return transaction
                }
            }
            try await app.save(changed)
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}

/// What the form holds. The words on its button and what the button stores come from here, so they cannot differ.
struct StartingValues {
    var energy: Rational?
    var protein: Rational?
    var fat: Rational?
    var carbohydrate: Rational?
    var goalWeight: Rational?
    var maintenance: Rational?
    var steps: Rational?
    var trainings: Rational?
    var trainingMinutes: Rational?
    /// `nil` leaves the estimate off.
    var activityFactor: Rational?
    var profile = BodyProfile()
    var isLactoseIntolerant = false
    var hasMilkAllergy = false

    init() {}

    init(_ preset: PrivatePreset, year: Int) {
        energy = preset.targets?.energy
        protein = preset.targets?.protein
        fat = preset.targets?.fat
        carbohydrate = preset.targets?.carbohydrate
        goalWeight = preset.goalWeightKilograms
        maintenance = preset.maintenanceReference
        steps = preset.stepsPerDay
        trainings = preset.trainingsPerWeek
        trainingMinutes = preset.trainingMinutes
        activityFactor = preset.activityFactor
        profile.heightCentimeters = preset.heightCentimeters
        profile.weightKilograms = preset.weightKilograms
        profile.coefficient = preset.coefficient
        profile.birthYear = preset.age.map { year - $0 }
        isLactoseIntolerant = preset.isLactoseIntolerant ?? false
    }

    private var targets: [(metric: GoalMetric, style: GoalTarget.Style, value: Rational, period: ReportPeriod)] {
        let all: [(GoalMetric, GoalTarget.Style, Rational?, ReportPeriod)] = [
            (.energyIntake, .about, energy, .day), (.nutrient(.protein), .atLeast, protein, .day), (.nutrient(.fat), .about, fat, .day),
            (.nutrient(.carbohydrate), .about, carbohydrate, .day), (.weight, .about, goalWeight, .day),
            (.totalBurnReference, .about, maintenance, .day), (.steps, .atLeast, steps, .day), (.trainingSessions, .atLeast, trainings, .week),
            (.trainingMinutes, .atLeast, trainings.flatMap { count in trainingMinutes.map { count * $0 } }, .week),
        ]
        return all.compactMap { metric, style, value, period in
            guard let value, value.isPositive else { return nil }
            return (metric, style, value, period)
        }
    }

    /// Whether anything but the two switches would be stored.
    var storesSomething: Bool { !targets.isEmpty || profile != BodyProfile() || activityFactor != nil }

    func goals(today: LocalDate, now: Date, calendar: ReportingCalendar, from source: GoalRevision.Provenance) -> [GoalRevision] {
        targets.map { target in
            GoalRevision(
                metric: target.metric, period: target.period, target: GoalTarget(target.style, target.value),
                effectiveFrom: calendar.range(target.period, containing: today).start, createdAt: now, provenance: source
            )
        }
    }

    func apply(to preferences: inout Preferences) {
        preferences.profile = profile
        preferences.diet.isLactoseIntolerant = isLactoseIntolerant
        preferences.diet.hasMilkAllergy = hasMilkAllergy
        if let activityFactor { preferences.expenditure = .formula(activityFactor: activityFactor) }
    }
}
