import SwiftUI
import TrackerDomain

/// Makes a file of the diary and hands it over. The file exists on the phone only while the share sheet is open.
struct ExportView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var request: ExportRequest
    /// What the file would hold, and the choices it was worked out for. After a change it says nothing until it is
    /// worked out again.
    @State private var worked: (request: ExportRequest, contents: LoadState<[ExportLine]>)?
    @State private var isMaking = false
    @State private var making: Task<Void, Never>?
    @State private var shared: SharedFiles?
    @State private var handedOver = false
    @State private var failure: String?
    private let isSheet: Bool

    /// Inside a sheet it needs a way out. Pushed on a stack it has the one back.
    init(page: ReportPage, format: ExportFormat = .pdf, isSheet: Bool = true) {
        _request = State(initialValue: ExportRequest(format: format, page: page))
        self.isSheet = isSheet
    }

    private var contents: LoadState<[ExportLine]> {
        guard let worked, worked.request == request else { return .loading }
        return worked.contents
    }

    var body: some View {
        LabelList {
            formats
            if request.format == .archive { whatArchive } else { period }
            choices
            preview
            if let failure { Notice(.problem, failure) }
            if handedOver { Notice(.info, tr("transfer.handedOver")) }
        }
        .navigationTitle(tr("transfer.export"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isSheet {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("common.close")) { dismiss() }.accessibilityIdentifier("export.close")
                }
            }
        }
        .bottomAction {
            Button { making = Task { await make() } } label: {
                if isMaking { ProgressView().accessibilityLabel(tr("transfer.making")) } else { Text(tr("transfer.make.\(request.format.rawValue)")) }
            }
            .disabled(isMaking || contents.value?.isEmpty != false)
            .accessibilityIdentifier("export.make")
        }
        .sheet(item: $shared, onDismiss: clear) { files in
            ShareSheet(files: files) { isDone in finish(isDone) }.presentationDetents([.medium, .large])
        }
        .task { clear() }
        // Nobody is left to take the file, so it must not stay behind.
        .onDisappear { making?.cancel() }
        .reloads(for: request, in: app, load)
    }

    // MARK: Choices

    private var formats: some View {
        Section {
            ChoiceRow(
                options: ExportFormat.allCases, selection: $request.format, title: { tr("transfer.format.\($0.rawValue)") },
                id: { "export.format.\($0.rawValue)" }
            )
            .listRowSeparator(.hidden)
        } footer: {
            ListNote(tr("transfer.formatHint.\(request.format.rawValue)"))
        }
    }

    /// Why an archive matters, said once and without alarm.
    private var whatArchive: some View {
        Section {
            LastArchiveRow()
        } footer: {
            ListNote(tr("transfer.onlyCopy"))
        }
    }

    private var period: some View {
        Section {
            if request.format == .csv {
                Toggle(tr("transfer.wholeDiary"), isOn: $request.coversEverything).accessibilityIdentifier("export.everything")
            }
            if request.format == .pdf || !request.coversEverything {
                VStack(alignment: .leading, spacing: Space.s) {
                    ScopePicker(scope: Binding(get: { request.page.scope }, set: { request.page.scope = $0 }))
                    PeriodHeader(page: request.page, startsAtEdge: true) { request.page = $0 }
                }
                .padding(.vertical, Space.s)
            }
        } header: {
            ListTitle(tr("report.scope"))
        }
    }

    @ViewBuilder private var choices: some View {
        if request.format == .archive {
            ListSection(tr("transfer.include"), note: tr("transfer.archiveHint")) {
                ForEach(ArchiveSection.allCases, id: \.self) { section in
                    let title = tr("transfer.section.\(section.rawValue)")
                    Toggle(isOn: $request.sections.contains(section)) { Text(title.clearOfEdge).accessibilityLabel(title) }
                        .accessibilityIdentifier("export.section.\(section.rawValue)")
                }
            }
        } else {
            ListSection(tr("transfer.alsoInclude"), note: tr("transfer.sensitiveHint")) {
                ForEach(ExportPart.allCases, id: \.self) { part in
                    Toggle(tr("transfer.part.\(part.rawValue)"), isOn: $request.parts.contains(part))
                        .accessibilityIdentifier("export.part.\(part.rawValue)")
                }
            }
        }
    }

    private var preview: some View {
        ListSection(tr("transfer.contents"), note: tr("transfer.plainText")) {
            switch contents {
            case .loading:
                HStack(spacing: Space.s) {
                    ProgressView()
                    if request.needsHealth, app.health.isReading { Text(tr("health.reading")).foregroundStyle(.inkSoft) }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            case .failed(let text): Notice(.problem, text)
            case .loaded(let lines):
                if lines.isEmpty { Text(tr("transfer.nothing")).foregroundStyle(.inkSoft).padding(.vertical, Space.m) }
                ForEach(lines) { LabelRow(name: $0.name, value: $0.value).accessibilityIdentifier("export.line") }
                if let missing { FootNote(missing).padding(.vertical, Space.s).accessibilityIdentifier("export.missing") }
                if request.needsHealth, let problem = app.health.problem { Notice(.problem, problem.text) }
            }
        }
    }

    /// Said whether there are any pills or not. Otherwise the note alone would give them away.
    private var missing: String? {
        let notes = [
            request.format == .archive || request.parts.contains(.doses) ? nil : tr("transfer.withoutDoses"),
            request.format == .archive || !request.parts.contains(.health) || app.health.readsActivity ? nil : tr("energy.notConnected") + ".",
        ].compactMap(\.self)
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    // MARK: Actions

    private func load() async {
        let request = request, contents: LoadState<[ExportLine]>
        do {
            contents = .loaded(try await ExportMaker(app: app).lines(of: request))
        } catch {
            contents = .failed(TransferMessage.text(for: error))
        }
        // Reading a long period from Apple Health can outlast the choice it was for.
        if !Task.isCancelled { worked = (request, contents) }
    }

    private func make() async {
        isMaking = true
        defer { isMaking = false }
        failure = nil
        handedOver = false
        do {
            let files = try await ExportMaker(app: app).files(for: request)
            guard !Task.isCancelled else { return }
            let urls = try await Task.detached { try ExportFolder.write(files) }.value
            // The writing does not hear that the page is gone.
            guard !Task.isCancelled else { return clear() }
            shared = SharedFiles(urls: urls)
        } catch {
            clear()
            failure = TransferMessage.text(for: error)
        }
    }

    private func finish(_ isDone: Bool) {
        shared = nil
        clear()
        guard isDone else { return }
        handedOver = true
        guard request.format == .archive else { return }
        let entry = ExportLog.Entry(date: app.clock.now, isWhole: request.sections == Set(ArchiveSection.allCases))
        Task { ExportLog.save(entry, for: try? await app.load { try ExportLog.diaryID(in: $0) }) }
    }

    private func clear() { try? ExportFolder.clear() }
}

/// When a copy of the diary last left the phone.
struct LastArchiveRow: View {
    @Environment(AppModel.self) private var app
    @State private var last: ExportLog.Entry?

    var body: some View {
        LabelRow(
            name: tr("transfer.lastArchive"),
            value: last.map { app.display.dayText(app.calendar.localDate(of: $0.date), year: true) } ?? tr("transfer.never"),
            detail: last.map { $0.isWhole ? nil : tr("transfer.notWhole") } ?? nil
        )
        .accessibilityIdentifier("export.last")
        .task(id: app.changeCount) { last = ExportLog.last(for: try? await app.load { try ExportLog.diaryID(in: $0) }) }
    }
}

extension Binding {
    /// A switch for one member of a set.
    func contains<Element: Hashable>(_ element: Element) -> Binding<Bool> where Value == Set<Element> {
        Binding<Bool>(
            get: { wrappedValue.contains(element) },
            set: { isOn in
                if isOn { wrappedValue.insert(element) } else { wrappedValue.remove(element) }
            }
        )
    }
}
