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
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text(tr("onboarding.title"))
                            .font(.system(.largeTitle, weight: .heavy).width(.condensed))
                            .accessibilityAddTraits(.isHeader)
                        Text(tr("onboarding.subtitle")).font(.title3)
                    }
                    VStack(alignment: .leading, spacing: Space.m) {
                        Rule(weight: .heavy)
                        point(tr("onboarding.private"), tr("onboarding.privateDetail"))
                        Rule()
                        point(tr("onboarding.confirm"), tr("onboarding.confirmDetail"))
                        Rule()
                        point(tr("onboarding.backup"), tr("onboarding.backupDetail"))
                        Rule()
                    }
                    Picker(tr("settings.language"), selection: language) {
                        Text("Українська").tag(AppLanguage.ukrainian)
                        Text("English").tag(AppLanguage.english)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.xl)
            }
            .background(Theme.paper)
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

    private func point(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(title).font(.headline)
            Text(detail).foregroundStyle(.inkSoft)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Daily targets and food preferences. Everything can stay empty and be set later.
struct StartingValuesView: View {
    @Environment(AppModel.self) private var app
    @State private var energy: Rational?
    @State private var protein: Rational?
    @State private var fat: Rational?
    @State private var carbohydrate: Rational?
    @State private var goalWeight: Rational?
    @State private var maintenance: Rational?
    @State private var steps: Rational?
    @State private var trainings: Rational?
    @State private var trainingMinutes: Rational?
    /// `nil` leaves the estimate off.
    @State private var activityFactor: Rational?
    @State private var profile = BodyProfile()
    @State private var isLactoseIntolerant = false
    @State private var hasMilkAllergy = false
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
                    FootNote(tr("onboarding.presetHint"))
                }
            }
            Section {
                AmountRow(title: tr("nutrient.energy"), unit: tr("common.unit.kcal"), value: $energy)
                    .accessibilityIdentifier("onboarding.energy")
                AmountRow(title: tr("nutrient.protein"), unit: tr("common.unit.g"), value: $protein)
                AmountRow(title: tr("nutrient.fat"), unit: tr("common.unit.g"), value: $fat)
                AmountRow(title: tr("nutrient.carbohydrate"), unit: tr("common.unit.g"), value: $carbohydrate)
            } header: {
                ListTitle(tr("onboarding.targets"))
            } footer: {
                FootNote(tr("onboarding.targetsHint"))
            }
            ListSection(tr("settings.diet")) {
                Toggle(tr("settings.lactose"), isOn: $isLactoseIntolerant)
                Toggle(tr("settings.milkAllergy"), isOn: $hasMilkAllergy)
            }
            if usedPreset {
                Section {
                    ProfileFields(profile: $profile)
                    AmountRow(title: tr("onboarding.goalWeight"), unit: app.preferences.massUnit.weightName, value: Binding(
                        get: { goalWeight.map { $0 / app.preferences.massUnit.kilogramsPerUnit } },
                        set: { goalWeight = $0.map { $0 * app.preferences.massUnit.kilogramsPerUnit } }
                    ))
                    AmountRow(title: tr("onboarding.maintenance"), unit: tr("common.unit.kcal"), value: $maintenance)
                } header: {
                    ListTitle(tr("settings.profile"))
                } footer: {
                    FootNote(tr("onboarding.maintenanceHint"))
                }
                Section {
                    AmountRow(title: tr("onboarding.steps"), unit: "", value: $steps).accessibilityIdentifier("onboarding.steps")
                    AmountRow(title: tr("onboarding.trainings"), unit: "", value: $trainings)
                    AmountRow(title: tr("onboarding.trainingMinutes"), unit: tr("report.minutes"), value: $trainingMinutes)
                    MenuRow(
                        title: tr("energy.factor"), detail: activityFactor.map(ExpenditureText.meaning),
                        value: activityFactor.map { ExpenditureText.number(ofFactor: $0, app.display) } ?? tr("energy.model.none")
                    ) {
                        Picker(tr("energy.factor"), selection: $activityFactor) {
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
                    FootNote(tr("onboarding.movementHint"))
                }
            }
            if let failure { Notice(.problem, failure) }
        }
        .navigationTitle(tr("onboarding.targetsTitle"))
        .navigationBarTitleDisplayMode(.inline)
        .bottomAction {
            TaskButton(tr(hasTargets ? "onboarding.finish" : "onboarding.skipTargets")) { await finish() }
                .accessibilityIdentifier("onboarding.finish")
        }
    }

    private var hasTargets: Bool { [energy, protein, fat, carbohydrate].contains { $0 != nil } }

    private func fill(from preset: PrivatePreset) {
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
        profile.birthYear = preset.age.map { app.today.year - $0 }
        isLactoseIntolerant = preset.isLactoseIntolerant ?? false
        usedPreset = true
    }

    private func finish() async {
        let today = app.today, now = app.clock.now
        let provenance: GoalRevision.Provenance = usedPreset ? .onboardingPreset : .user
        var goals: [GoalRevision] = []
        func add(_ metric: GoalMetric, _ style: GoalTarget.Style, _ value: Rational?, per period: ReportPeriod = .day) {
            guard let value, value.isPositive else { return }
            goals.append(GoalRevision(
                metric: metric, period: period, target: GoalTarget(style, value),
                effectiveFrom: app.calendar.range(period, containing: today).start, createdAt: now, provenance: provenance
            ))
        }
        add(.energyIntake, .about, energy)
        add(.nutrient(.protein), .atLeast, protein)
        add(.nutrient(.fat), .about, fat)
        add(.nutrient(.carbohydrate), .about, carbohydrate)
        add(.weight, .about, goalWeight)
        add(.totalBurnReference, .about, maintenance)
        add(.steps, .atLeast, steps)
        add(.trainingSessions, .atLeast, trainings, per: .week)
        add(.trainingMinutes, .atLeast, trainings.flatMap { count in trainingMinutes.map { count * $0 } }, per: .week)
        var changed = app.preferences
        changed.profile = profile
        changed.diet.isLactoseIntolerant = isLactoseIntolerant
        changed.diet.hasMilkAllergy = hasMilkAllergy
        if let activityFactor { changed.expenditure = .formula(activityFactor: activityFactor) }
        changed.hasFinishedOnboarding = true
        do {
            if !goals.isEmpty {
                try await app.update { [goals] _ in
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
