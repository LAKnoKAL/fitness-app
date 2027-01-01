import SwiftUI
import TrackerDomain

/// One product: what is left, what waits for an answer, when the next doses are, and its schedules.
struct ProductView: View {
    @Environment(AppModel.self) private var app
    let productID: UUID
    @State private var state = LoadState<Content>.loading
    @State private var sheet: ProductSheet?
    @State private var isArchiving = false
    @State private var failure: String?

    nonisolated struct Content: Sendable {
        let status: ProductStatus
        let plan: DosePlan
        let revision: Int
    }

    private enum ProductSheet: Identifiable {
        case schedule(UUID?), pause(UUID), stock(StockForm.Kind)
        var id: String {
            switch self {
            case .schedule(let id): "schedule" + (id?.uuidString ?? "")
            case .pause(let id): "pause" + id.uuidString
            case .stock(let kind): "stock" + kind.rawValue
            }
        }
    }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { content in
            let product = content.status.product, waiting = waiting(content.plan), ahead = ahead(content.plan)
            LabelList {
                if let failure { Notice(.problem, failure) }
                Section {
                    ProductHead(status: content.status)
                    if product.isArchived {
                        Notice(.info, tr("pills.archivedNote"), actionTitle: tr("pills.restore")) { Task { await restore(content) } }
                    } else if !content.status.isPlanned {
                        RecordButton(title: tr("pills.recordIntake"), productID: productID)
                    }
                }
                if !waiting.isEmpty { WaitingSection(doses: waiting) }
                if !product.isArchived {
                    ScheduleSection(
                        status: content.status, onEdit: { sheet = .schedule($0) }, onPause: { sheet = .pause($0) },
                        onChange: { change in Task { await perform(change) } }
                    )
                    if !ahead.isEmpty { UpcomingSection(doses: ahead, label: product.label) }
                    StockSection(status: content.status) { sheet = .stock($0) }
                }
                IntakeSection(status: content.status, recordsExtra: content.status.isPlanned && !product.isArchived, waiting: waiting.last)
                if let panel = product.label.panel { PanelSection(panel: panel, label: product.label) }
                Section {
                    Group {
                        Button(tr("pills.edit"), systemImage: "pencil") { app.router.present(.productEditor(productID)) }
                            .accessibilityIdentifier("product.edit")
                        if !product.isArchived {
                            Button(tr("pills.archive"), systemImage: "archivebox", role: .destructive) { isArchiving = true }
                                .accessibilityIdentifier("product.archive")
                        }
                    }
                    .rowActionStyle()
                } header: {
                    ListTitle(tr("pills.section.product"))
                }
            }
            .navigationTitle(product.label.name)
            .sheet(item: $sheet) { sheet in sheetContent(sheet, product).labelStyles() }
            .confirmationDialog(tr("pills.archiveQuestion"), isPresented: $isArchiving, titleVisibility: .visible) {
                Button(tr("pills.archiveConfirm"), role: .destructive) {
                    Task { await perform { [productID] in try $0.archive(productID) } }
                }
            } message: {
                Text(tr("pills.archiveEffect"))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .reloads(for: productID, in: app, load)
    }

    // MARK: Doses

    /// A dose comes due without anything being saved, so both lists follow the clock.
    private var now: Date { app.reminders.moment }

    /// Doses of this product that are due or were missed, oldest first.
    private func waiting(_ plan: DosePlan) -> [DueList.Item] {
        let reminders = app.reminders
        let list = plan.due(on: reminders.today, now: now, calendar: reminders.calendar, preferences: app.preferences.reminders)
        return (list.needsReview + list.items).filter { item in
            item.product.id == productID && item.entry.dose == nil && [.due, .overdue, .unlogged].contains(item.state)
        }
    }

    private func ahead(_ plan: DosePlan) -> [Occurrence] {
        plan.ledger.entries.lazy.filter { entry in
            entry.occurrence.productID == productID && entry.dose == nil && !entry.isPaused && entry.occurrence.instant > now
        }.prefix(4).map(\.occurrence)
    }

    // MARK: Changes

    @ViewBuilder private func sheetContent(_ sheet: ProductSheet, _ product: MedicationProduct) -> some View {
        switch sheet {
        case .schedule(let id): ScheduleSheet(productID: productID, scheduleID: id)
        case .pause(let id): PauseSheet(scheduleID: id)
        case .stock(let kind): StockForm(product: product, kind: kind)
        }
    }

    private func perform(_ plan: @escaping @Sendable (MedicationEditor) throws -> DiaryTransaction) async {
        let clock = app.clock, zone = app.reminders.deviceZone
        failure = nil
        do {
            try await app.update { try plan(MedicationEditor(reader: $0, clock: clock, deviceZone: zone)) }
        } catch {
            failure = PillMessage.text(for: error)
        }
    }

    private func restore(_ content: Content) async {
        var product = content.status.product
        product.isArchived = false
        let restored = product, revision = content.revision
        await perform { try $0.save(restored, expecting: revision) }
    }

    private func load() async {
        let id = productID, clock = app.clock, calendar = app.reminders.calendar, zone = app.reminders.deviceZone
        do {
            state = .loaded(try await app.load { store in
                guard let product = try store.find(MedicationProduct.self, id) else { throw MedicationError.unknownProduct(id) }
                let plan = try DosePlan.load(from: store, now: clock.now, calendar: calendar)
                return Content(
                    status: try .load(product.value, plan: plan, from: store, clock: clock, deviceZone: zone), plan: plan, revision: product.revision
                )
            })
        } catch {
            state = .failed(PillMessage.text(for: error))
        }
    }
}

// MARK: - Blocks

/// What is left in the package is the main number, once somebody counted it.
private struct ProductHead: View {
    @Environment(AppModel.self) private var app
    let status: ProductStatus

    var body: some View {
        let label = status.product.label
        VStack(alignment: .leading, spacing: 0) {
            Text(tr("pills.category.\(label.category.rawValue)") + "\u{00A0}· " + app.display.productDetail(label))
                .font(.subheadline).foregroundStyle(.inkSoft)
            if let stock = status.stock, !stock.needsRecount {
                let isLow = stock.needsRefill && !status.product.isArchived
                Text(tr(isLow ? "stock.needsRefill" : "stock.left")).font(.headline)
                    .foregroundStyle(isLow ? Theme.clay : Theme.ink)
                    .padding(.top, Space.m)
                HeroNumber(text: app.display.amount(stock.units), unit: app.display.unitWord(for: stock.units, of: label))
                    .accessibilityIdentifier("product.stock")
            }
        }
        .padding(.vertical, Space.s)
        .listRowSeparator(.hidden)
        if let directions = status.product.directions { DirectionsRow(text: directions) }
    }
}

private struct ScheduleSection: View {
    @Environment(AppModel.self) private var app
    let status: ProductStatus
    let onEdit: (UUID?) -> Void
    let onPause: (UUID) -> Void
    let onChange: (@escaping @Sendable (MedicationEditor) throws -> DiaryTransaction) -> Void
    @State private var stopping: UUID?

    var body: some View {
        Section {
            ForEach(status.schedules) { schedule in
                Menu {
                    menu(for: schedule)
                } label: {
                    ScheduleRow(schedule: schedule, label: status.product.label)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("product.schedule")
            }
            Button(tr("schedule.add"), systemImage: "plus") { onEdit(nil) }
                .rowActionStyle()
                .accessibilityIdentifier("schedule.add")
        } header: {
            ListTitle(tr("schedule.title"))
        } footer: {
            if status.schedules.isEmpty { ListNote(tr("schedule.noneHint")) }
        }
        .confirmationDialog(
            tr("schedule.stopQuestion"), isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }),
            titleVisibility: .visible, presenting: stopping
        ) { id in
            Button(tr("schedule.stopConfirm"), role: .destructive) { onChange { try $0.stopSchedule(id) } }
        } message: { _ in
            Text(tr("schedule.stopEffect"))
        }
    }

    @ViewBuilder private func menu(for schedule: ScheduleRevision) -> some View {
        let id = schedule.scheduleID
        Button(tr("schedule.edit"), systemImage: "pencil") { onEdit(id) }
        if schedule.plan.recurrence != .asNeeded {
            if schedule.isPaused(at: app.clock.now) {
                Button(tr("schedule.resume"), systemImage: "play") { onChange { try $0.resumeSchedule(id) } }
            } else {
                Button(tr("schedule.pause"), systemImage: "pause") { onPause(id) }
            }
        }
        Button(tr("schedule.stop"), systemImage: "stop", role: .destructive) { stopping = id }
    }
}

private struct ScheduleRow: View {
    @Environment(AppModel.self) private var app
    let schedule: ScheduleRevision
    let label: ProductLabel

    var body: some View {
        SplitRow {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(app.display.recurrence(schedule.plan.recurrence))
                ForEach(app.display.times(schedule.plan, of: label), id: \.self) { Text($0).fontWeight(.semibold).monospacedDigit() }
                ForEach(facts, id: \.self) { Text($0.capitalizedFirst).font(.footnote).foregroundStyle(.inkSoft) }
            }
            .multilineTextAlignment(.leading)
        } trailing: {
            HStack(spacing: Space.xs) {
                Text(tr("schedule.actions")).fontWeight(.semibold)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true)
            }
            .foregroundStyle(Theme.accent)
        }
        .foregroundStyle(.ink)
        .padding(.vertical, Space.m)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var facts: [String] {
        var list: [String] = []
        let phone = app.reminders.deviceZone, now = app.reminders.moment
        if let pause = schedule.pauses.first(where: { $0.contains(now) }) {
            list.append(pause.end.map {
                tr("schedule.pausedUntil", app.display.day($0, in: phone.identifier, today: app.reminders.today).lowercasedFirst)
            } ?? tr("schedule.paused"))
        }
        if let period = app.display.period(schedule, now: now, phone: phone) { list.append(period) }
        if schedule.plan.recurrence != .asNeeded {
            if !schedule.plan.remindersEnabled { list.append(tr("schedule.alertsOff.short")) }
            if case .fixed(let zoneID) = schedule.plan.zone { list.append(tr("schedule.zone.fixed", app.display.city(zoneID))) }
        }
        return list
    }
}

/// Doses that came due without an answer. They stand above everything that is still ahead.
private struct WaitingSection: View {
    @Environment(AppModel.self) private var app
    let doses: [DueList.Item]

    var body: some View {
        ListSection(tr("pills.waiting")) {
            ForEach(doses) { item in
                Button { app.router.present(.dose(item.id)) } label: {
                    DoseRow(
                        name: app.display.planned(item.entry.occurrence, today: app.reminders.today, phone: app.reminders.deviceZone),
                        amount: app.display.units(item.entry.occurrence.units, of: item.product.label),
                        detail: app.display.state(of: item, today: app.reminders.today, phone: app.reminders.deviceZone).capitalizedFirst, needsLook: item.state != .due
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("product.waiting")
            }
        }
    }
}

private struct UpcomingSection: View {
    @Environment(AppModel.self) private var app
    let doses: [Occurrence]
    let label: ProductLabel

    var body: some View {
        ListSection(tr("schedule.upcoming")) {
            ForEach(doses) { dose in
                Button { app.router.present(.dose(dose.id)) } label: {
                    LabelRow(
                        name: app.display.planned(dose, today: app.reminders.today, phone: app.reminders.deviceZone),
                        value: app.display.units(dose.units, of: label), opens: true
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct StockSection: View {
    @Environment(AppModel.self) private var app
    let status: ProductStatus
    let onChange: (StockForm.Kind) -> Void

    var body: some View {
        ListSection(tr("stock.title")) {
            if let stock = status.stock {
                if stock.needsRecount {
                    Notice(.caution, tr("stock.recountNote"))
                } else if let outlook {
                    LabelRow(name: tr("stock.outlook"), value: outlook, detail: tr("stock.outlookHint"))
                }
                if let threshold = stock.threshold {
                    LabelRow(name: tr("stock.threshold"), value: app.display.units(threshold, of: status.product.label))
                }
                Button(tr("stock.addPack"), systemImage: "plus") { onChange(.refill) }
                    .rowActionStyle()
                    .accessibilityIdentifier("stock.addPack")
                Button(tr("stock.recount"), systemImage: "number") { onChange(.count) }
                    .rowActionStyle()
                    .accessibilityIdentifier("stock.recount")
            } else {
                Text(tr("stock.untracked")).foregroundStyle(.inkSoft).padding(.vertical, Space.m)
                Button(tr("stock.start"), systemImage: "number") { onChange(.count) }
                    .rowActionStyle()
                    .accessibilityIdentifier("stock.start")
            }
        }
    }

    private var outlook: String? {
        switch status.outlook {
        case .lasts(let days, let runsOut):
            days == 0 ? tr("stock.lasts.today") : tr("stock.lasts.until", app.display.dayText(runsOut, year: days >= 300))
        case .outlastsSchedule: tr("stock.lasts.schedule")
        case .unknown: nil
        }
    }
}

private struct RecordButton: View {
    @Environment(AppModel.self) private var app
    let title: String
    let productID: UUID
    /// A planned dose without an answer. It is most likely the one that was just taken.
    var waiting: DueList.Item?
    @State private var isAsking = false

    var body: some View {
        Button(title, systemImage: "checkmark") {
            if waiting == nil { app.router.present(.dose(productID)) } else { isAsking = true }
        }
        .rowActionStyle()
        .accessibilityIdentifier("product.record")
        .confirmationDialog(question, isPresented: $isAsking, titleVisibility: .visible, presenting: waiting) { dose in
            Button(tr("dose.extra.planned")) { app.router.present(.dose(dose.id)) }
            Button(tr("dose.extra.another")) { app.router.present(.dose(productID)) }
        }
    }

    private var question: String {
        waiting.map { dose in
            tr("dose.extra.question", app.display.planned(
                dose.entry.occurrence, today: app.reminders.today, phone: app.reminders.deviceZone
            ).lowercasedFirst)
        } ?? ""
    }
}

private struct IntakeSection: View {
    @Environment(AppModel.self) private var app
    let status: ProductStatus
    let recordsExtra: Bool
    /// The latest dose without an answer.
    let waiting: DueList.Item?

    var body: some View {
        ListSection(tr("pills.section.records")) {
            Button { app.router.push(.doseHistory(status.id)) } label: {
                LabelRow(
                    name: tr("dose.last"),
                    value: status.lastIntake.map { app.display.moment(of: $0, today: app.reminders.today, phone: app.reminders.deviceZone) }
                        ?? tr("dose.last.none"),
                    detail: tr("pills.openHistory"),
                    valueDetail: status.lastIntake.map { app.display.units($0.units, of: $0.label) }, opens: true
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("product.history")
            if recordsExtra { RecordButton(title: tr("pills.recordExtra"), productID: status.id, waiting: waiting) }
        }
    }
}

private struct PanelSection: View {
    @Environment(AppModel.self) private var app
    let panel: IngredientPanel
    let label: ProductLabel

    var body: some View {
        ListSection(tr("panel.title"), value: tr("panel.per", app.display.units(panel.servingUnits, of: label))) {
            ForEach(Array(panel.lines.enumerated()), id: \.offset) { _, line in IngredientRow(line: line, issue: app.display.issue(of: line, in: panel), opens: false) }
        }
    }
}

// MARK: - Schedule sheets

private struct ScheduleSheet: View {
    @Environment(\.dismiss) private var dismiss
    let productID: UUID
    let scheduleID: UUID?

    var body: some View {
        NavigationStack {
            ScheduleEditor(productID: productID, scheduleID: scheduleID) { dismiss() }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
                }
        }
    }
}

/// Doses of a paused schedule stay visible, ring no alert and count nowhere.
private struct PauseSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let scheduleID: UUID
    @State private var hasEnd = false
    @State private var end: LocalDate?
    @State private var failure: String?

    private var tomorrow: LocalDate { app.reminders.today.adding(days: 1) }

    var body: some View {
        NavigationStack {
            LabelList {
                Section {
                    ChoiceRow(
                        options: [false, true], selection: $hasEnd, title: { tr($0 ? "schedule.pause.date" : "schedule.pause.open") },
                        id: { $0 ? "pause.date" : "pause.open" }
                    )
                    .listRowSeparator(.hidden)
                    if hasEnd {
                        DayField(title: tr("schedule.pause.until"), day: Binding(get: { end ?? tomorrow }, set: { end = $0 }), from: tomorrow)
                    }
                } footer: {
                    ListNote(tr("schedule.pauseHint"))
                }
                if let failure { Notice(.problem, failure) }
            }
            .navigationTitle(tr("schedule.pause"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
            }
            .bottomAction {
                Button(tr("schedule.pause")) { Task { await pause() } }.accessibilityIdentifier("pause.save")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func pause() async {
        let id = scheduleID, clock = app.clock, zone = app.reminders.deviceZone
        // The first day with doses again, from its first minute.
        let until = hasEnd ? ReportingCalendar(zoneID: zone.identifier).startOfDay(end ?? tomorrow) : nil
        do {
            try await app.update {
                try MedicationEditor(reader: $0, clock: clock, deviceZone: zone).pauseSchedule(id, until: until)
            }
            dismiss()
        } catch {
            failure = PillMessage.text(for: error)
        }
    }
}
