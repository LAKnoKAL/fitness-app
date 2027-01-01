import SwiftUI
import TrackerDomain

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            LabelList {
                if let failure { Notice(.problem, failure) }
                general
                food
                Section {
                    PageLink(tr("habits.title")) { HabitsView() }.accessibilityIdentifier("settings.habits")
                    PageLink(tr("cloud.title")) { CloudSettings() }.accessibilityIdentifier("settings.cloud")
                    PageLink(tr("settings.profile")) { ProfileSettings() }
                    PageLink(tr("goals.title")) { GoalsView() }
                } header: {
                    ListTitle(tr("tab.diary"))
                }
                PermissionRows()
                ReminderSettings()
                DataSettings()
                DamagedFilesSection()
                Section {
                    PageLink(tr("settings.about")) { AboutView() }
                } header: {
                    Rule(weight: .heavy).padding(.horizontal, Space.l).padding(.top, Space.l).background(Theme.paper)
                        .listRowInsets(EdgeInsets())
                }
            }
            .navigationTitle(tr("settings.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("common.done")) { dismiss() }.accessibilityIdentifier("settings.done")
                }
            }
        }
    }

    private var general: some View {
        Section {
            Picker(tr("settings.language"), selection: binding(\.language)) {
                Text("Українська").tag(AppLanguage.ukrainian)
                Text("English").tag(AppLanguage.english)
            }
            .accessibilityIdentifier("settings.language")
            Picker(tr("settings.appearance"), selection: Bindable(app).appearance) {
                ForEach(Appearance.allCases, id: \.self) { Text(tr("settings.appearance.\($0.rawValue)")).tag($0) }
            }
            .accessibilityIdentifier("settings.appearance")
            Picker(tr("settings.energyUnit"), selection: binding(\.energyUnit)) {
                Text(tr("common.unit.kcal")).tag(EnergyDisplayUnit.kcal)
                Text(tr("common.unit.kJ")).tag(EnergyDisplayUnit.kJ)
            }
            Picker(tr("settings.massUnit"), selection: binding(\.massUnit)) {
                Text(tr("settings.metric")).tag(MassDisplayUnit.metric)
                Text(tr("settings.imperial")).tag(MassDisplayUnit.imperial)
            }
            Picker(tr("settings.weekStart"), selection: binding(\.weekStart)) {
                ForEach([Weekday.monday, .saturday, .sunday], id: \.self) { Text(app.display.weekdayName($0).capitalizedFirst).tag($0) }
            }
            PageLink {
                ZonePicker(zoneID: app.preferences.reportingZoneID) { zone in change { $0.reportingZoneID = zone } }
            } label: {
                LabeledContent(tr("settings.zone"), value: app.display.zone(app.preferences.reportingZoneID))
            }
        } footer: {
            ListNote(tr("settings.zoneHint"))
        }
    }

    private var food: some View {
        Section {
            Toggle(tr("settings.lactose"), isOn: binding(\.diet.isLactoseIntolerant))
            Toggle(tr("settings.milkAllergy"), isOn: binding(\.diet.hasMilkAllergy))
            Picker(tr("settings.menuPriority"), selection: binding(\.diet.priority)) {
                ForEach(DietPreferences.Priority.allCases, id: \.self) { Text(tr("settings.priority.\($0.rawValue)")).tag($0) }
            }
            PageLink {
                ExclusionsView(exclusions: app.preferences.diet.exclusions) { list in change { $0.diet.exclusions = list } }
            } label: {
                let count = app.preferences.diet.exclusions.count
                LabeledContent(tr("settings.exclusions"), value: count == 0 ? tr("settings.exclusions.none") : tr("meal.componentCount", count))
            }
        } header: {
            ListTitle(tr("settings.diet"))
        } footer: {
            ListNote(tr("settings.dietHint"))
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        Binding(get: { app.preferences[keyPath: path] }, set: { value in change { $0[keyPath: path] = value } })
    }

    private func change(_ body: @escaping (inout Preferences) -> Void) {
        Task {
            do { try await app.changePreferences(body) } catch { failure = UserMessage.text(for: error) }
        }
    }
}

/// Changing the zone moves entries near midnight to another day, so the effect is stated before it applies.
private struct ZonePicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let zoneID: String
    let onPick: (String) -> Void
    @State private var query = ""
    @State private var pending: String?
    @State private var effect: ZoneChangePreview?
    /// Every zone with the name of its city in the language of the app, worked out once.
    @State private var names: [String: String] = [:]

    private static let usual = ["Europe/Kyiv", "Europe/Warsaw", "Europe/Berlin", "Europe/London"]

    private var zones: [String] {
        guard !query.isEmpty else { return Self.usual + (Self.usual.contains(zoneID) ? [] : [zoneID]) }
        return names.filter { $0.value.localizedStandardContains(query) || $0.key.localizedStandardContains(query) }
            .sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }.map(\.key)
    }

    var body: some View {
        LabelList {
            ForEach(zones, id: \.self) { zone in
                Button { Task { await consider(zone) } } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(app.display.zone(zone)).foregroundStyle(.ink)
                            Text(zone).font(.footnote).foregroundStyle(.inkSoft)
                        }
                        Spacer(minLength: Space.s)
                        if zone == zoneID {
                            Image(systemName: "checkmark").foregroundStyle(Theme.accent).accessibilityLabel(tr("common.selected"))
                        }
                    }
                    .padding(.vertical, Space.m)
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(tr("settings.zoneSearch")))
        .onAppear {
            let known = TimeZone.knownTimeZoneIdentifiers
            names = Dictionary(uniqueKeysWithValues: known.map { ($0, app.display.zone($0)) })
        }
        .navigationTitle(tr("settings.zone"))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            tr("settings.zoneQuestion", pending.map(app.display.zone) ?? ""), isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible
        ) {
            Button(tr("settings.zoneChange")) {
                if let pending { onPick(pending) }
                dismiss()
            }
        } message: {
            Text(effect.map(app.display.effect(of:)) ?? "")
        }
    }

    /// Finds the entries that would show on a different date.
    private func consider(_ zone: String) async {
        guard zone != zoneID else { return dismiss() }
        let old = app.calendar, new = ReportingCalendar(zoneID: zone, weekStart: app.preferences.weekStart)
        effect = try? await app.load { store in
            ZoneChangePreview(
                meals: try store.fetch(MealEntry.self).map(\.value), weights: try store.fetch(WeightEntry.self).map(\.value), from: old, to: new
            )
        }
        pending = zone
    }
}

extension Display {
    /// How many entries change their date, and which days to look at again: a day marked complete may lose or gain a meal.
    func effect(of change: ZoneChangePreview) -> String {
        let text = tr("settings.zoneEffect", change.moves.count), days = change.days
        guard !days.isEmpty else { return text }
        let named = days.prefix(5).map { dayText($0) }.joined(separator: ", ") + (days.count > 5 ? "…" : "")
        return text + " " + tr("settings.zoneDays", named)
    }
}

private struct ExclusionsView: View {
    @State var exclusions: [String]
    let onChange: ([String]) -> Void
    @State private var text = ""

    var body: some View {
        LabelList {
            ForEach(exclusions, id: \.self) { Text($0).padding(.vertical, Space.m) }
                .onDelete { offsets in
                    exclusions.remove(atOffsets: offsets)
                    onChange(exclusions)
                }
            HStack(spacing: Space.s) {
                TextField(tr("settings.addExclusion"), text: $text, prompt: Text(tr("settings.addExclusion")).foregroundStyle(.inkSoft))
                    .onSubmit(add)
                    .accessibilityIdentifier("exclusions.field")
                    .filledWords()
                if !text.isEmpty {
                    Button(tr("common.add"), action: add).compactActionStyle()
                        .accessibilityIdentifier("exclusions.add")
                }
            }
            .padding(.vertical, Space.s)
        }
        // Whoever types a food and goes back means it.
        .onDisappear(perform: add)
        .navigationTitle(tr("settings.exclusions"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func add() {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        guard !value.isEmpty, !exclusions.contains(where: { $0.localizedCaseInsensitiveCompare(value) == .orderedSame }) else { return }
        exclusions.append(value)
        onChange(exclusions)
    }
}

/// Only feeds the optional resting estimate and the weight goal.
/// Values for the estimate, and the estimate they give. They are saved while they are typed.
private struct ProfileSettings: View {
    @Environment(AppModel.self) private var app
    @State private var profile = BodyProfile()
    @State private var isLoaded = false
    @State private var failure: String?

    var body: some View {
        LabelList {
            Section {
                ProfileFields(profile: $profile)
            } footer: {
                ListNote(tr("settings.profileHint"))
            }
            if let failure { Notice(.problem, failure) }
            ExpenditureSettings(profile: profile)
        }
        .navigationTitle(tr("settings.profile"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !isLoaded else { return }
            profile = app.preferences.profile
            isLoaded = true
        }
        .task(id: profile) {
            // A short wait, so that "171" is one change and not three.
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { await save() }
        }
        .onDisappear { Task { await save() } }
    }

    private func save() async {
        guard isLoaded, profile != app.preferences.profile else { return }
        let changed = profile
        do {
            try await app.changePreferences { $0.profile = changed }
            failure = nil
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}

/// Erase, and later export and import.
private struct DataSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var isConfirming = false
    @State private var failure: String?

    var body: some View {
        Section {
            TransferLinks()
            Button(tr("settings.erase"), role: .destructive) { isConfirming = true }
                .rowActionStyle()
                .accessibilityIdentifier("settings.erase")
            if let failure { Notice(.problem, failure) }
        } header: {
            ListTitle(tr("settings.data"))
        } footer: {
            ListNote(tr("settings.dataHint"))
        }
        .confirmationDialog(tr("settings.eraseQuestion"), isPresented: $isConfirming, titleVisibility: .visible) {
            Button(tr("settings.eraseConfirm"), role: .destructive) {
                Task {
                    do {
                        try await app.eraseDiary()
                        dismiss()
                    } catch {
                        failure = UserMessage.text(for: error)
                    }
                }
            }
            .accessibilityIdentifier("settings.eraseConfirm")
        } message: {
            // The values stand in the app itself, where erasing cannot reach.
            Text(tr("settings.eraseEffect") + (PrivatePreset.bundled() == nil ? "" : " " + tr("settings.eraseKeepsPreset")))
        }
    }
}

private struct AboutView: View {
    var body: some View {
        LabelList {
            ListSection(tr("about.limits")) {
                Text(tr("about.noAdvice")).font(.subheadline)
                Text(tr("about.estimates")).font(.subheadline)
                Text(tr("about.reminders")).font(.subheadline)
            }
            ListSection(tr("about.sources")) {
                Text(tr("about.usda", ReferenceFoods.version)).font(.subheadline)
                Text(tr("about.openFoodFacts")).font(.subheadline)
                Text(tr("about.mifflin")).font(.subheadline)
                Text(tr("about.euLabels")).font(.subheadline)
            }
        }
        .navigationTitle(tr("settings.about"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
