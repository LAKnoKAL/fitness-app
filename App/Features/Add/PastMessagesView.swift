import SwiftUI
import TrackerDomain

/// Old messages from another chat or a notebook. The phone reads them and shows each entry with its day.
/// Only ticked entries are stored, all together, so one undo takes them back.
struct PastMessagesView: View {
    @Environment(AppModel.self) private var app
    let close: () -> Void
    @State var text = ""
    @State private var day = Date.now
    @State private var past: PastMessages?
    @State private var ticked: Set<UUID> = []
    /// Entries the person changed in the review.
    @State private var edits: [UUID: MealEntry] = [:]
    @State private var readAnyway: Set<UUID> = []
    /// Name of the person in a chat of several people.
    @State private var sender: String?
    @State private var editing: MealComposer?
    @State private var operationID = UUID()
    @State private var problem: String?
    @State private var isWorking = false

    var body: some View {
        Group {
            if let past { review(past) } else { paste }
        }
        .navigationTitle(tr("past.title"))
        .navigationBarTitleDisplayMode(.inline)
        // A week of messages, read and corrected, is too much to lose to a slip of the thumb.
        .carefulBack(isUnsaved: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id: "past.close", close: close)
        .sheet(item: $editing) { composer in
            NavigationStack {
                MealForm(composer: composer, onApply: { apply($0) }) { editing = nil }
                    .navigationTitle(tr("entry.review"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { editing = nil } }
                    }
            }
            .labelStyles()
        }
    }

    // MARK: Text

    private var paste: some View {
        LabelList {
            Section {
                FootNote(tr("past.intro"))
                TextField(tr("past.field"), text: $text, prompt: Text(tr("past.placeholder")).foregroundStyle(.inkSoft), axis: .vertical)
                    .lineLimit(8...16)
                    .accessibilityIdentifier("past.text")
                // SwiftUI does not say on which thread it hands over what was pasted.
                PasteButton(payloadType: String.self) { @Sendable strings in
                    let added = strings.joined(separator: "\n")
                    Task { @MainActor in text = text.isEmpty ? added : text + "\n" + added }
                }
                .accessibilityIdentifier("past.paste")
                .buttonBorderShape(.roundedRectangle(radius: Radius.control))
                .tint(Theme.accent)
                .padding(.vertical, Space.s)
            }
            Section {
                DatePicker(tr("past.day"), selection: $day, in: ...app.clock.now, displayedComponents: .date)
                    .environment(\.timeZone, app.calendar.zone)
                    .environment(\.calendar, app.calendar.pickerCalendar)
            } footer: {
                FootNote(tr("past.dayHint"))
            }
            if let problem { Notice(.problem, problem) }
        }
        .bottomAction {
            Button(tr(isWorking ? "past.reading" : "past.read")) { Task { await read() } }
                .disabled(isWorking || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("past.read")
        }
        .onAppear { day = app.calendar.instant(on: app.selectedDay, at: .noon) }
        #if DEBUG
        .task {
            guard let sample = UserDefaults.standard.string(forKey: "uiTestPast") else { return }
            text = sample.replacingOccurrences(of: "\\n", with: "\n")
            await read()
        }
        #endif
    }

    /// Reads the whole text again, also after the person asked for a line that was left out.
    private func read() async {
        isWorking = true
        defer { isWorking = false }
        let text = text, day = app.calendar.localDate(of: day), now = app.clock.now, calendar = app.calendar
        let language = app.preferences.language, readAnyway = readAnyway, sender = sender
        let known = Set(past?.drafts.map(\.id) ?? [])
        do {
            let found = try await app.load { store in
                try PastMessages.read(
                    text, day: day, sender: sender, readAnyway: readAnyway, now: now, calendar: calendar, language: language,
                    reader: store
                )
            }
            ticked.formUnion(found.drafts.filter { $0.isSuggested && !known.contains($0.id) }.map(\.id))
            ticked.formIntersection(found.drafts.map(\.id))
            past = found
            problem = nil
        } catch {
            problem = UserMessage.text(for: error)
        }
    }

    // MARK: Review

    private func review(_ past: PastMessages) -> some View {
        LabelList {
            if !past.senders.isEmpty { whoIsWho(past.senders) }
            if past.drafts.isEmpty, past.senders.isEmpty || sender != nil {
                EmptyNote(tr("past.empty"), hint: tr("past.emptyHint")) { EmptyView() }
            }
            ForEach(days(past), id: \.day) { group in
                ListSection(app.display.dayTitle(group.day, today: app.today), value: energy(of: group.drafts)) {
                    ForEach(group.drafts) { row($0) }
                }
            }
            if !past.leftOut.isEmpty { leftOut(past.leftOut) }
            Section {
                Button(tr("past.changeText")) { (self.past, sender) = (nil, nil) }
                    .rowActionStyle()
                    .accessibilityIdentifier("past.changeText")
                if let problem { Notice(.problem, problem) }
            }
        }
        .bottomAction {
            Button(tr("past.add", ticked.count)) { Task { await save(past) } }
                .disabled(ticked.isEmpty || isWorking)
                .accessibilityIdentifier("past.add")
        }
    }

    /// Asked once, because a dinner of somebody else must not become the person's own.
    private func whoIsWho(_ names: [String]) -> some View {
        ListSection(tr("past.sender"), note: tr("past.senderHint")) {
            ChoiceRow(options: names.map(Optional.some), selection: $sender, title: { $0 ?? "" }, id: { "past.sender." + ($0 ?? "") })
                .listRowSeparator(.hidden)
        }
        .onChange(of: sender) { if sender != nil { Task { await read() } } }
    }

    private func days(_ past: PastMessages) -> [(day: LocalDate, drafts: [PastMessages.Draft])] {
        Dictionary(grouping: past.drafts) { app.calendar.localDate(of: meal($0).instant) }
            .map { (day: $0.key, drafts: $0.value) }.sorted { $0.day < $1.day }
    }

    private func meal(_ draft: PastMessages.Draft) -> MealEntry { edits[draft.id] ?? draft.meal }

    /// What the ticked entries add to that day.
    private func energy(of drafts: [PastMessages.Draft]) -> String {
        var totals = NutrientTotals()
        for component in drafts.filter({ ticked.contains($0.id) }).flatMap({ meal($0).components }) { totals.add(component.contribution) }
        return app.display.total(.energy, totals[.energy])
    }

    private func row(_ draft: PastMessages.Draft) -> some View {
        let meal = meal(draft), isTicked = ticked.contains(draft.id)
        return SplitRow {
            Button { if isTicked { ticked.remove(draft.id) } else { ticked.insert(draft.id) } } label: {
                HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                    Image(systemName: isTicked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(isTicked ? Theme.accent : Theme.inkSoft)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(meal.components.map { "\($0.food.name), \(app.display.portion($0))" }.joined(separator: "; "))
                            .fontWeight(.semibold)
                        Text(tr("meal.\(meal.slot.rawValue)") + ", " + app.display.total(.energy, meal.totals[.energy]))
                            .font(.footnote).monospacedDigit()
                        Text("«" + draft.texts.joined(separator: " / ") + "»").font(.footnote).foregroundStyle(.inkSoft)
                        ForEach(notes(draft, meal), id: \.self) { note in
                            Text(note).font(.footnote).foregroundStyle(Theme.clay)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.ink)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isTicked ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("past.entry")
        } trailing: {
            Button(tr("common.edit")) { editing = MealComposer(new: meal) }
                .compactActionStyle()
                .accessibilityIdentifier("past.edit")
        }
        .padding(.vertical, Space.m)
    }

    /// What speaks against an entry, and amounts the phone had to guess. The name already says which food it took.
    private func notes(_ draft: PastMessages.Draft, _ meal: MealEntry) -> [String] {
        let concerns = PastMessages.Draft.Concern.allCases.filter { concern in
            guard draft.concerns.contains(concern) else { return false }
            // An amount that was added in the review answers this one.
            return concern != .isIncomplete || meal.totals[.energy].completeValue == nil
        }
        let assumed = edits[draft.id] == nil ? draft.items.flatMap { Array($0.assumptions) }.filter { $0 != .genericFood } : []
        return concerns.map { tr("past.concern.\($0.rawValue)") }
            + Set(assumed).sorted { $0.rawValue < $1.rawValue }.map { app.display.assumption($0.rawValue).capitalizedFirst }
    }

    private func leftOut(_ lines: [PastMessages.LeftOut]) -> some View {
        Section {
            DisclosureGroup {
                ForEach(lines) { line in
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(line.text).lineLimit(4)
                        Text(tr("past.reason.\(line.reason.rawValue)")).font(.footnote).foregroundStyle(.inkSoft)
                        if line.canBeRead {
                            Button(tr("past.readAnyway")) {
                                readAnyway.insert(line.id)
                                Task { await read() }
                            }
                            .compactActionStyle()
                        }
                    }
                    .padding(.vertical, Space.s)
                }
            } label: {
                Text(tr("past.leftOut", lines.count)).fontWeight(.semibold).accessibilityIdentifier("past.leftOut")
            }
            .labelDisclosure()
        }
    }

    // MARK: Changing and storing

    private func apply(_ meal: MealEntry) {
        edits[meal.id] = meal
        ticked.insert(meal.id)
        editing = nil
    }

    private func save(_ past: PastMessages) async {
        isWorking = true
        defer { isWorking = false }
        let chosen = past.drafts.filter { ticked.contains($0.id) }.map { draft in
            var changed = draft
            changed.meal = meal(draft)
            return changed
        }
        let operationID = operationID
        do {
            _ = try await app.perform { try $0.importPast(chosen, operationID: operationID) }
            close()
        } catch DiaryError.nothingToChange {
            close()
        } catch {
            problem = UserMessage.text(for: error)
        }
    }
}
