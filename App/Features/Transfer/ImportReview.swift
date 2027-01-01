import SwiftUI
import TrackerDomain

/// Everything the file would change, with a decision for each kind of record and each disagreement.
struct ImportReview: View {
    @Environment(AppModel.self) private var app
    let archive: DiaryArchive
    @State private var state = LoadState<Content>.loading
    @State private var choices: [RecordKey: ImportChoice] = [:]
    /// Alerts start on this phone only because somebody asked for them.
    @State private var remindsHere = false
    @State private var skipsProblems = false
    @State private var outcome: Outcome?
    @State private var isWorking = false
    @State private var failure: String?

    struct Content {
        let preview: ImportPreview
        let words: RecordWords
        let loadedAt: Date
    }

    private enum Outcome: Equatable {
        case imported(count: Int, operation: UUID?)
        case undone
    }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { content in
            if let outcome { result(outcome) } else { review(content) }
        }
        // Here, because the settings of the file can bring another language.
        .navigationTitle(tr("transfer.import"))
        .reloads(for: archive.checksum, in: app, load)
    }

    // MARK: Review

    private func review(_ content: Content) -> some View {
        let preview = content.preview, accepted = Set(preview.accepted(choices).map(\.id))
        return LabelList {
            Section {
                VStack(alignment: .leading, spacing: 0) {
                    Text(tr("transfer.archiveFrom", app.display.dayText(app.calendar.localDate(of: archive.exportedAt), year: true)))
                        .foregroundStyle(.inkSoft)
                    Text(tr("transfer.willAdd")).font(.headline).padding(.top, Space.s)
                    HeroNumber(text: app.display.count(accepted.count), unit: MetricFormat.word("transfer.records", for: accepted.count))
                        .accessibilityIdentifier("import.count")
                    if preview.items.allSatisfy({ $0.status == .identical }) { Text(tr("transfer.allHere")) }
                }
                .listRowSeparator(.hidden)
            }
            new(preview, accepted)
            reminders(content)
            zone(content)
            decisions(content, accepted)
            unchanged(preview)
            problems(preview)
            if let failure { Notice(.problem, failure) }
        }
        .bottomAction {
            Button { Task { await apply(preview, count: accepted.count) } } label: {
                if isWorking { ProgressView().accessibilityLabel(tr("transfer.importing")) } else { Text(tr("transfer.importRecords", accepted.count)) }
            }
            .disabled(isWorking || accepted.isEmpty || (!preview.problems.isEmpty && !skipsProblems))
            .accessibilityIdentifier("import.apply")
        }
    }

    @ViewBuilder private func new(_ preview: ImportPreview, _ accepted: Set<RecordKey>) -> some View {
        let items = Dictionary(grouping: preview.items.filter { $0.status == .new }) { RecordGroup($0.id.kind) }
        let groups = RecordGroup.allCases.filter { items[$0] != nil }, heldBack = preview.heldBack(choices)
        if !groups.isEmpty {
            ListSection(tr("transfer.new")) {
                ForEach(groups, id: \.self) { group in
                    let all = items[group] ?? []
                    Toggle(isOn: isTaking(all)) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(group.name)
                            Group {
                                Text(count(all, accepted)).monospacedDigit()
                                ForEach(Set(all.compactMap { heldBack[$0.id]?.rawValue }).sorted(), id: \.self) { Text(tr("transfer.heldBack.\($0)")) }
                            }
                            .font(.footnote)
                            .foregroundStyle(.inkSoft)
                        }
                    }
                    .accessibilityIdentifier("import.new.\(group.rawValue)")
                }
            }
        }
    }

    /// Some records stay out together with others, so fewer may come in than were chosen.
    private func count(_ items: [ImportPreview.Item], _ accepted: Set<RecordKey>) -> String {
        let taken = items.filter { accepted.contains($0.id) }.count
        let isOff = !items.contains { choice(for: $0) == .takeImported }
        return isOff || taken == items.count
            ? tr("transfer.records", items.count) : tr("report.outOf", tr("transfer.records", taken), items.count)
    }

    private func isTaking(_ items: [ImportPreview.Item]) -> Binding<Bool> {
        Binding(
            get: { items.contains { choice(for: $0) == .takeImported } },
            set: { isOn in for item in items { choices[item.id] = isOn ? .takeImported : .keepMine } }
        )
    }

    private func choice(for item: ImportPreview.Item) -> ImportChoice { choices[item.id] ?? item.status.defaultChoice }

    @ViewBuilder private func reminders(_ content: Content) -> some View {
        if content.preview.startsReminders(choices, at: content.loadedAt) {
            let hours = content.preview.changedHours(choices, at: content.loadedAt)
            ListSection(tr("reminder.title"), note: hours.isEmpty ? tr("transfer.remindHint") : tr("transfer.remindHint") + " " + tr("transfer.hoursHere")) {
                Toggle(tr("transfer.remindHere"), isOn: $remindsHere).accessibilityIdentifier("import.remind")
                ForEach(hours) { hour in
                    LabelRow(name: app.display.hour(hour.part, hour.here), value: hour.here.text, detail: tr("transfer.inFile", hour.inFile.text))
                        .accessibilityIdentifier("import.hour.\(hour.part.rawValue)")
                }
            }
        }
    }

    /// Two diaries that count their days in different zones. Whichever zone stays, somebody's records change their date.
    @ViewBuilder private func zone(_ content: Content) -> some View {
        if let change = content.preview.zoneChange(choices) {
            let zone = app.display.zone(change.zoneID), other = app.display.zone(change.otherZoneID)
            // Europe/Kiev and Europe/Kyiv are two names of one zone.
            if zone != other || !change.moves.isEmpty {
                ListSection(tr("transfer.zone"), note: change.moves.isEmpty ? nil : tr("transfer.zoneHint")) {
                    LabelRow(name: tr("settings.zone"), value: zone, detail: tr(change.isTaken ? "transfer.instead" : "transfer.inFile", other))
                        .accessibilityIdentifier("import.zone")
                    if !change.moves.isEmpty {
                        PageLink { ImportMoves(change: change, words: content.words) } label: {
                            LabelRow(
                                name: tr(change.isTaken ? "transfer.zoneMoves.mine" : "transfer.zoneMoves.file"),
                                value: tr("transfer.records", change.moves.count), detail: app.display.dayList(change.days)
                            )
                        }
                        .accessibilityIdentifier("import.zone.moves")
                    }
                }
            }
        }
    }

    @ViewBuilder private func decisions(_ content: Content, _ accepted: Set<RecordKey>) -> some View {
        let open: [ImportPreview.Status] = [.conflict, .changesPlan, .possibleDuplicate, .exceedsBatch, .deletedHere]
        let items = Dictionary(grouping: content.preview.items, by: \.status)
        let shown = open.filter { items[$0] != nil }
        if !shown.isEmpty {
            ListSection(tr("transfer.decide"), note: tr("transfer.decideHint")) {
                ForEach(shown, id: \.self) { status in
                    let items = items[status] ?? []
                    PageLink {
                        ImportDecisions(status: status, items: items, words: content.words, choices: $choices)
                    } label: {
                        LabelRow(
                            name: tr("transfer.status.\(status.rawValue)"), value: tr("transfer.records", items.count),
                            detail: tr("transfer.fromFile", items.filter { accepted.contains($0.id) }.count, items.count)
                        )
                    }
                    .accessibilityIdentifier("import.status.\(status.rawValue)")
                }
            }
        }
    }

    @ViewBuilder private func unchanged(_ preview: ImportPreview) -> some View {
        let count = preview.items.filter { $0.status == .identical }.count
        if count > 0 {
            ListSection(tr("transfer.unchanged")) {
                LabelRow(name: tr("transfer.status.identical"), value: tr("transfer.records", count))
                    .accessibilityIdentifier("import.status.identical")
            }
        }
    }

    @ViewBuilder private func problems(_ preview: ImportPreview) -> some View {
        if !preview.problems.isEmpty {
            ListSection(tr("transfer.unreadable"), note: tr("transfer.unreadableHint")) {
                Toggle(tr("transfer.skipProblems", preview.problems.count), isOn: $skipsProblems).accessibilityIdentifier("import.skipProblems")
            }
        }
    }

    // MARK: Result

    private func result(_ outcome: Outcome) -> some View {
        LabelPage {
            switch outcome {
            case .imported(let count, let operation):
                EmptyNote(tr("transfer.imported", count), hint: tr("transfer.importedHint")) {
                    if let operation {
                        Button(tr("transfer.undoImport")) { Task { await undo(operation) } }
                            .compactActionStyle()
                            .accessibilityIdentifier("import.undo")
                    }
                }
            case .undone:
                EmptyNote(tr("transfer.undone"), hint: tr("transfer.undoneHint"))
            }
            if let failure { Notice(.problem, failure) }
        }
        .accessibilityIdentifier("import.result")
    }

    // MARK: Work

    private func load() async {
        guard outcome == nil else { return }
        let archive = archive, calendar = app.calendar
        do {
            let (preview, labels) = try await app.load { store in
                (try ImportPreview(of: archive, against: store, calendar: calendar), try Self.labels(in: archive, and: store))
            }
            state = .loaded(Content(
                preview: preview, words: RecordWords(display: app.display, calendar: calendar, today: app.today, labels: labels),
                loadedAt: app.clock.now
            ))
        } catch {
            state = .failed(TransferMessage.text(for: error))
        }
    }

    private nonisolated static func labels(in archive: DiaryArchive, and store: StoreEngine) throws -> [UUID: ProductLabel] {
        let theirs = try archive.records.filter { $0.key.kind == .product }.map { try RecordCoding.decode(MedicationProduct.self, from: $0).value }
        let mine = try store.fetch(MedicationProduct.self).map(\.value)
        return Dictionary((mine + theirs).map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
    }

    private func apply(_ preview: ImportPreview, count: Int) async {
        isWorking = true
        defer { isWorking = false }
        failure = nil
        let choices = choices, skips = skipsProblems, clock = app.clock, zone = app.reminders.deviceZone
        let reminds = remindsHere && preview.startsReminders(choices, at: clock.now)
        do {
            let receipt = try await app.update { _ in
                try preview.transaction(choices, skippingProblems: skips, remindingHere: reminds, at: clock.now, in: zone)
            }
            outcome = .imported(count: count, operation: receipt?.operation.id)
            if reminds { await app.reminders.requestPermission() }
        } catch {
            failure = TransferMessage.text(for: error)
            await load()
        }
    }

    private func undo(_ operation: UUID) async {
        do {
            try await app.undo(operation)
            failure = nil
            outcome = .undone
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}

/// Records that disagree, with both versions next to each other.
private struct ImportDecisions: View {
    let status: ImportPreview.Status
    let items: [ImportPreview.Item]
    let words: RecordWords
    @Binding var choices: [RecordKey: ImportChoice]

    var body: some View {
        LabelList {
            Section {
                ForEach([ImportChoice.keepMine, .takeImported], id: \.self) { choice in
                    Button(tr("transfer.all.\(status.rawValue).\(choice.rawValue)")) { for item in items { choices[item.id] = choice } }
                        .rowActionStyle()
                        .accessibilityIdentifier("import.all.\(choice.rawValue)")
                }
            } footer: {
                ListNote(tr("transfer.statusHint.\(status.rawValue)"))
            }
            ForEach(items) { item in
                let (mine, theirs) = words.lines(item.mine, item.imported)
                ListSection(theirs.title, note: mine == theirs && status == .conflict ? tr("transfer.sameWords") : nil) {
                    option(
                        .keepMine, for: item, content: mine.map { $0.title == theirs.title ? $0.content : [$0.title] + $0.content } ?? [],
                        detail: item.mine.map(words.changed)
                    )
                    option(.takeImported, for: item, content: theirs.content, detail: words.changed(item.imported))
                }
            }
        }
        .navigationTitle(tr("transfer.status.\(status.rawValue)"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func option(_ choice: ImportChoice, for item: ImportPreview.Item, content: [String], detail: String?) -> some View {
        let isChosen = (choices[item.id] ?? item.status.defaultChoice) == choice
        let label = tr("transfer.option.\(status.rawValue).\(choice.rawValue)")
        return Button { choices[item.id] = choice } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(content.count == 1 ? label + ": " + content[0] : label).fontWeight(isChosen ? .semibold : .regular)
                    if content.count > 1 { ForEach(content, id: \.self) { Text($0) } }
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.inkSoft) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: Space.s)
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").foregroundStyle(Theme.accent).accessibilityHidden(true)
            }
            .foregroundStyle(.ink)
            .padding(.vertical, Space.m)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier("import.choice.\(choice.rawValue)")
    }
}

/// Records that get another date, with the one they had and the one they will have.
private struct ImportMoves: View {
    let change: ImportZoneChange
    let words: RecordWords

    var body: some View {
        LabelList {
            Section {
                ForEach(change.moves) { move in
                    LabelRow(
                        name: words.line(move.record).content.joined(separator: ", "), value: "",
                        detail: words.display.dayText(move.from) + " → " + words.display.dayText(move.to)
                    )
                    .accessibilityIdentifier("import.move")
                }
            } footer: {
                ListNote(tr("transfer.zoneHint"))
            }
        }
        .navigationTitle(tr("transfer.zone"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
