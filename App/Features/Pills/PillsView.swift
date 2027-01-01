import SwiftUI
import TrackerDomain

/// The Pills tab: what waits for an answer, what is still ahead today, what is recorded, then the products.
/// It reads the diary only, so it stays right when notifications are off.
struct PillsView: View {
    @Environment(AppModel.self) private var app
    @State private var state = LoadState<PillsOverview>.loading

    var body: some View {
        @Bindable var reminders = app.reminders
        LoadView(state: state, retry: { Task { await load() } }) { overview in
            LabelPage {
                ReminderNotices()
                if overview.isEmpty {
                    EmptyPills()
                } else {
                    DueSections(plan: overview.plan)
                    ProductSections(overview: overview)
                    RecordLinks(hasAppleLink: overview.products.contains { $0.product.healthLink != nil })
                    if !overview.archived.isEmpty { ArchiveSection(products: overview.archived) }
                    FootNote(tr("pills.limits"))
                }
            }
        }
        .navigationTitle(tr("pills.title"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $reminders.sheet) { sheet in PillsSheetContent(sheet: sheet).labelStyles() }
        .reloads(for: reminders.today, in: app, load)
    }

    private func load() async {
        let clock = app.clock, calendar = app.reminders.calendar
        do {
            state = .loaded(try await app.load { try PillsOverview.load(from: $0, clock: clock, calendar: calendar) })
        } catch {
            state = .failed(PillMessage.text(for: error))
        }
    }
}

private struct PillsSheetContent: View {
    @Environment(\.dismiss) private var dismiss
    let sheet: PillsSheet

    var body: some View {
        switch sheet {
        case .travel: TravelSheet()
        case .diagnostics: ClosableSheet { ReminderDiagnostics() }
        case .appleMedications: ClosableSheet { AppleMedicationsView() }
        case .newProduct(let name): ProductEditorSheet(name: name)
        #if DEBUG
        case .schedule(let product, let schedule):
            ClosableSheet { ScheduleEditor(productID: product, scheduleID: schedule) { dismiss() } }
        case .panel(let label): ClosableSheet { PanelEditor(label: label, panel: .constant(label.panel)) }
        case .settings: ClosableSheet { LabelList { ReminderSettings() } }
        #endif
        }
    }
}

/// A screen that is pushed in Settings and presented from the Pills tab.
private struct ClosableSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content.toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.close")) { dismiss() } }
            }
        }
    }
}

// MARK: - Things that need a look

/// Travel, alerts that cannot arrive, and a check that failed.
private struct ReminderNotices: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    var body: some View {
        let reminders = app.reminders
        if let travel = reminders.travel {
            Notice(.caution, tr("reminder.travel.notice", app.display.clock(of: travel)), actionTitle: tr("reminder.travel.show")) {
                reminders.sheet = .travel
            }
            .accessibilityIdentifier("pills.travel")
        }
        if let failure = reminders.failure {
            Notice(.problem, failure, actionTitle: tr("reminder.checkAgain")) { Task { await reminders.synchronize() } }
        }
        if reminders.plan?.wantsAlerts == true {
            switch reminders.authorization {
            case .denied:
                Notice(.caution, tr("reminder.denied"), actionTitle: tr("reminder.openSettings")) {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
                .accessibilityIdentifier("pills.denied")
            // Schedules can come from another phone, with an imported diary.
            case .notDetermined:
                Notice(.caution, tr("reminder.notAsked"), actionTitle: tr("reminder.allow")) {
                    Task { await reminders.requestPermission() }
                }
                .accessibilityIdentifier("pills.notAsked")
            default: EmptyView()
            }
        }
    }
}

// MARK: - Doses of today

private struct DueSections: View {
    @Environment(AppModel.self) private var app
    let plan: DosePlan

    var body: some View {
        // The moment is read here, because the plan stays the same for hours while a dose becomes due.
        let reminders = app.reminders
        let list = plan.due(
            on: reminders.today, now: reminders.moment, calendar: reminders.calendar, preferences: app.preferences.reminders
        )
        let waiting = list.items.filter { [.due, .overdue].contains($0.state) }
        let first = waiting.isEmpty ? list.ahead : waiting
        if let leading = first.first { NextDoseBlock(leading: leading, doses: first) }
        section(tr("pills.section.review"), list.needsReview, note: tr("pills.reviewHint"))
        section(tr("pills.section.later"), list.items.filter { item in item.state == .later && !first.contains { $0.id == item.id } })
        section(tr("pills.section.paused"), list.items.filter { $0.state == .paused })
        section(tr("pills.section.answered"), list.items.filter { $0.entry.dose != nil })
    }

    @ViewBuilder private func section(_ title: String, _ items: [DueList.Item], note: String? = nil) -> some View {
        if !items.isEmpty {
            LabelSection(title) {
                DoseRows(items: items)
                if let note { FootNote(note).padding(.top, Space.s) }
            }
        }
    }
}

/// What the screen is about: the earliest dose without an answer, or the next one ahead.
private struct NextDoseBlock: View {
    @Environment(AppModel.self) private var app
    let leading: DueList.Item
    let doses: [DueList.Item]

    private var caption: String {
        switch leading.state {
        case .overdue: tr("pills.waiting")
        case .due: tr("pills.dueNow")
        default: tr("pills.next")
        }
    }

    var body: some View {
        let dose = leading.entry.occurrence, phone = app.reminders.deviceZone
        let isSameClock = app.display.isSameClock(dose.zoneID, phone, at: dose.instant)
        VStack(alignment: .leading, spacing: 0) {
            Text(caption).font(.headline).accessibilityAddTraits(.isHeader)
            HeroNumber(
                // Evening in Kyiv says nothing in London. There the hour on this phone counts.
                text: isSameClock ? app.display.hour(of: dose, phone: phone) : app.display.time(dose.instant, in: phone.identifier),
                unit: app.display.day(dose.instant, in: phone.identifier, today: app.reminders.today).lowercasedFirst
            )
            .accessibilityIdentifier("pills.next")
            Rule(weight: .heavy)
            DoseRows(items: doses, showsDay: leading.state != .later)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Planned doses, each opening its own sheet.
struct DoseRows: View {
    @Environment(AppModel.self) private var app
    let items: [DueList.Item]
    /// Any day but today is named, unless the heading does that.
    var showsDay = true
    /// Latest intake of each product, where nobody should have to open the dose to see it.
    var lastIntakes: [UUID: DoseEvent] = [:]

    var body: some View {
        ForEach(items) { item in
            Button { app.router.present(.dose(item.id)) } label: {
                DoseRow(
                    name: item.label.name, amount: app.display.units(amount(item), of: item.label),
                    detail: detail(item), needsLook: item.state == .overdue || item.state == .unlogged && item.entry.dose == nil,
                    note: lastIntakes[item.product.id].map(lastIntake)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("dose.\(item.state.rawValue)")
            if item.id != items.last?.id { Rule() }
        }
    }

    /// What was taken once that is known, otherwise what is planned.
    private func amount(_ item: DueList.Item) -> Rational {
        guard let dose = item.entry.dose, dose.status.isIntake, let units = dose.units else { return item.entry.occurrence.units }
        return units
    }

    private func detail(_ item: DueList.Item) -> String {
        let dose = item.entry.occurrence, reminders = app.reminders, phone = reminders.deviceZone
        let isToday = reminders.calendar.localDate(of: dose.instant) == reminders.today
        return [
            showsDay && !isToday
                ? app.display.planned(dose, today: reminders.today, phone: phone) : app.display.plannedHour(dose, phone: phone),
            app.display.state(of: item, today: reminders.today, phone: phone),
        ].joined(separator: "\u{00A0}· ")
    }

    private func lastIntake(_ dose: DoseEvent) -> String {
        let reminders = app.reminders
        return tr("pills.lastAt", app.display.moment(of: dose, today: reminders.today, phone: reminders.deviceZone).lowercasedFirst)
    }
}

/// Name and state on the left, amount on the right. At the largest text sizes the amount moves below the name.
struct DoseRow: View {
    let name: String
    let amount: String
    let detail: String
    var needsLook = false
    var note: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let units = Text(amount).fontWeight(.semibold).monospacedDigit()
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(name)
                // Directly under the name. After the note it would read as what was taken then.
                if typeSize.isAccessibilitySize, !amount.isEmpty { units }
                Text(detail).font(.footnote).foregroundStyle(needsLook ? Theme.clay : Theme.inkSoft)
                if let note { Text(note).font(.footnote).foregroundStyle(Theme.inkSoft) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            if !typeSize.isAccessibilitySize { units }
            Disclosure()
        }
        .foregroundStyle(.ink)
        .padding(.vertical, Space.m)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Products

private struct ProductSections: View {
    @Environment(AppModel.self) private var app
    let overview: PillsOverview

    var body: some View {
        let planned = overview.products.filter(\.isPlanned), others = overview.products.filter { !$0.isPlanned }
        recordable(tr("pills.section.asNeeded"), others.filter(\.isAsNeeded))
        // Stopped, or never planned. Nobody said that these may be taken when needed.
        recordable(tr("schedule.later"), others.filter { !$0.isAsNeeded })
        LabelSection(tr("pills.section.products")) {
            ForEach(planned) { status in
                ProductRow(status: status, plan: overview.plan)
                Rule()
            }
            Button(tr("pills.add"), systemImage: "plus") { app.router.present(.productEditor(nil)) }
                .rowActionStyle()
                .accessibilityIdentifier("pills.add")
        }
    }

    @ViewBuilder private func recordable(_ title: String, _ products: [ProductStatus]) -> some View {
        if !products.isEmpty {
            LabelSection(title) {
                ForEach(products) { status in
                    ProductRow(status: status, plan: overview.plan)
                    Button(tr("pills.recordIntake")) { app.router.present(.dose(status.id)) }
                        .compactActionStyle()
                        .accessibilityLabel(tr("pills.recordIntakeOf", status.product.label.name))
                        .accessibilityIdentifier("pills.record")
                        .padding(.bottom, Space.m)
                    if status.id != products.last?.id { Rule() }
                }
            }
        }
    }
}

/// A product, when its next dose is, and what is left of it. The stock has a line of its own, so it never reads as a dose.
private struct ProductRow: View {
    @Environment(AppModel.self) private var app
    let status: ProductStatus
    let plan: DosePlan

    var body: some View {
        Button { app.router.push(.product(status.id)) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(status.product.label.name)
                    Text(schedule).font(.footnote).foregroundStyle(.inkSoft)
                    if let stock = status.stock {
                        let needsLook = stock.needsRecount || stock.needsRefill
                        Text(text(for: stock))
                            .font(.footnote.weight(needsLook ? .semibold : .regular))
                            .foregroundStyle(needsLook ? Theme.clay : Theme.inkSoft)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
                Disclosure()
            }
            .foregroundStyle(.ink)
            .padding(.vertical, Space.m)
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pills.product")
    }

    private func text(for stock: StockLevel) -> String {
        if stock.needsRecount { return tr("stock.needsRecount") }
        return tr(stock.needsRefill ? "stock.needsRefill" : "stock.left") + ": " + app.display.units(stock.units, of: status.product.label)
    }

    private var schedule: String {
        let reminders = app.reminders
        if let next = plan.next(of: status.id, after: reminders.moment) {
            return tr("pills.nextAt", app.display.planned(next, today: reminders.today, phone: reminders.deviceZone).lowercasedFirst)
        }
        if status.isPlanned {
            return tr(status.schedules.allSatisfy { $0.isPaused(at: reminders.moment) } ? "pills.paused" : "pills.noneAhead")
        }
        guard let last = status.lastIntake else { return tr("pills.neverRecorded") }
        return tr("pills.lastAt", app.display.moment(of: last, today: reminders.today, phone: reminders.deviceZone).lowercasedFirst)
    }
}

private struct RecordLinks: View {
    @Environment(AppModel.self) private var app
    /// Doses logged in Apple Health may wait there for a connected product.
    let hasAppleLink: Bool

    var body: some View {
        LabelSection(tr("pills.section.records")) {
            Button { app.router.push(.doseHistory(nil)) } label: { row(tr("pills.history")) }
                .accessibilityIdentifier("pills.history")
            Rule()
            Button { app.router.push(.nutrientCoverage(DayRange(day: app.today))) } label: { row(tr("coverage.title")) }
                .accessibilityIdentifier("pills.coverage")
            if hasAppleLink {
                Rule()
                Button { app.reminders.sheet = .appleMedications } label: { row(tr("appleMeds.title")) }
                    .accessibilityIdentifier("pills.appleMeds")
            }
        }
        .buttonStyle(.plain)
    }

    private func row(_ title: String) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: Space.s)
            Disclosure()
        }
        .foregroundStyle(.ink)
        .padding(.vertical, Space.m)
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
}

private struct ArchiveSection: View {
    @Environment(AppModel.self) private var app
    let products: [MedicationProduct]

    var body: some View {
        LabelSection(tr("pills.section.archive")) {
            ForEach(products) { product in
                Button { app.router.push(.product(product.id)) } label: {
                    LabelRow(name: product.label.name, value: "", detail: app.display.productDetail(product.label), opens: true)
                }
                .buttonStyle(.plain)
                if product.id != products.last?.id { Rule() }
            }
        }
    }
}

// MARK: - Nothing here yet

private struct EmptyPills: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            EmptyNote(tr("pills.empty"), hint: tr("pills.emptyHint")) {
                Button(tr("pills.add")) { app.router.present(.productEditor(nil)) }
                    .secondaryActionStyle()
                    .accessibilityIdentifier("pills.add")
            }
            LabelSection(tr("pills.starters")) {
                ForEach(["multivitamin", "omega3", "magnesium"], id: \.self) { name in
                    Button(tr("pills.starter.\(name)"), systemImage: "plus") {
                        app.reminders.sheet = .newProduct(name: tr("pills.starter.\(name)"))
                    }
                    .rowActionStyle()
                    .accessibilityIdentifier("pills.starter.\(name)")
                    Rule()
                }
                FootNote(tr("pills.startersHint")).padding(.top, Space.s)
            }
        }
    }
}

// MARK: - Words

extension Display {
    /// "Вечір". When the plan follows another clock, the hour on this phone comes first: "17:00 · вечір (Київ)".
    func plannedHour(_ dose: Occurrence, phone: TimeZone) -> String {
        let hour = hour(of: dose, phone: phone)
        guard !isSameClock(dose.zoneID, phone, at: dose.instant) else { return hour }
        return time(dose.instant, in: phone.identifier) + "\u{00A0}· " + hour.lowercasedFirst
    }

    /// "Сьогодні, вечір", by the date on this phone.
    func planned(_ dose: Occurrence, today: LocalDate, phone: TimeZone) -> String {
        day(dose.instant, in: phone.identifier, today: today).capitalizedFirst + ", " + plannedHour(dose, phone: phone).lowercasedFirst
    }
}

extension String {
    /// "Сьогодні" in the middle of a sentence. English writes "Fri 25 December" with a capital there too, and EPA stays EPA.
    var lowercasedFirst: String {
        let word = String(prefix { $0.isLetter }), isAbbreviation = word.count > 1 && word == word.uppercased()
        let isWeekday = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].contains(word)
        return isWeekday || isAbbreviation ? self : prefix(1).lowercased() + dropFirst()
    }
}
