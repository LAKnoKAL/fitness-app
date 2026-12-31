#if DEBUG
import Foundation
import PDFKit
import SwiftUI
import TrackerDomain
import TrackerStore

/// Synthetic reports data and screens for UI tests and screenshots.
enum ReportsDemo {
    private static var start: ReportPage?
    /// Screens longer than the phone are photographed in two parts.
    private static var showsEnd = false

    /// Period the Reports tab opens with, once.
    static func takeStart() -> ReportPage? {
        defer { start = nil }
        return start
    }

    // MARK: Data

    /// Four weeks before the ordinary week of `DemoData`, and goals that change, disagree, end and make exceptions.
    nonisolated static func load(into database: DiaryDatabase, today: LocalDate, calendar: ReportingCalendar, now: Date) async throws {
        let week = calendar.range(.week, containing: today).start
        try await database.update { _ in
            var transaction = DiaryTransaction(action: .logMeal, isUserVisible: false)
            for offset in -34 ... -7 where ![-9, -23, -24].contains(offset) {
                let day = today.adding(days: offset), isPartial = [-12, -19, -27].contains(offset)
                for dish in menus[-offset % menus.count] where !(isPartial && dish.slot == .dinner) {
                    try transaction.create(dish.entry(on: day, calendar))
                }
                if !isPartial { try transaction.create(DayReview(date: day, intakeComplete: true)) }
            }
            let goals: [(GoalMetric, ReportPeriod, GoalTarget?, LocalDate)] = [
                (.energyIntake, .day, GoalTarget(.about, 2400), today.adding(days: -75)),
                (.energyIntake, .day, GoalTarget(.about, 2100), today.adding(days: 11)),
                (.steps, .week, GoalTarget(.atLeast, 45_000), week.adding(days: -28)),
                (.trainingSessions, .week, GoalTarget(.atLeast, 3), week.adding(days: -28)),
                (.nutrient(.salt), .day, GoalTarget(.atMost, 5), today.adding(days: -40)),
                (.nutrient(.sugars), .day, GoalTarget(.atMost, 50), today.adding(days: -60)),
                (.nutrient(.sugars), .day, nil, today.adding(days: -20)),
                // Begins in the middle of last week.
                (.nutrient(.fiber), .day, GoalTarget(.atLeast, 30), today.adding(days: -4)),
                (.adherence(PillsDemo.omega.id), .day, GoalTarget(.atLeast, "0.95"), today.adding(days: -40)),
            ]
            for (metric, period, target, day) in goals {
                try transaction.create(GoalRevision(metric: metric, period: period, target: target, effectiveFrom: day, createdAt: now))
            }
            // The change on 1 January was planned with another number first.
            try transaction.create(GoalRevision(
                metric: .energyIntake, period: .day, target: GoalTarget(.about, 1900), effectiveFrom: today.adding(days: 11),
                createdAt: now.addingTimeInterval(-3600)
            ))
            let oneOffs: [(GoalMetric, Int, GoalTarget, String)] = [
                (.energyIntake, -2, GoalTarget(.about, 2600), "день народження"), (.energyIntake, 3, GoalTarget(.about, 2800), "Святвечір"),
                (.nutrient(.vitaminC), -9, GoalTarget(.atLeast, 100), "застуда"),
            ]
            for (metric, offset, target, note) in oneOffs {
                try transaction.create(GoalOverride(
                    metric: metric, period: .day, start: today.adding(days: offset), target: target, note: note
                ))
            }
            return transaction
        }
    }

    private nonisolated struct Dish: Sendable {
        let slot: MealSlot
        let hour: Int
        let title: String
        let parts: [(slug: String, grams: Rational)]

        func entry(on day: LocalDate, _ calendar: ReportingCalendar, state: MealState = .consumed) -> MealEntry {
            MealEntry(
                title: title, slot: slot, state: state, instant: calendar.instant(on: day, at: LocalTime(hour: hour, minute: 20)!),
                zoneID: calendar.zoneID, components: parts.map {
                    MealComponent(food: ReferenceFoods[$0.slug]!.snapshot(named: .ukrainian), quantity: EnteredQuantity($0.grams, .gram))
                }
            )
        }
    }

    private nonisolated static let menus: [[Dish]] = [
        [
            Dish(slot: .breakfast, hour: 8, title: "Сир із медом і бананом", parts: [("cottage_cheese", 200), ("honey", 15), ("banana_raw", 110)]),
            Dish(slot: .lunch, hour: 13, title: "Сочевиця з рисом", parts: [("lentils_cooked", 250), ("rice_white_cooked", 180), ("carrot_raw", 80), ("olive_oil", 10)]),
            Dish(slot: .dinner, hour: 19, title: "Індичка з кіноа", parts: [("turkey_breast_roasted", 180), ("quinoa_cooked", 200), ("olive_oil", 15)]),
            Dish(slot: .snack, hour: 16, title: "Яблуко й горіхи", parts: [("apple_raw_with_skin", 180), ("walnuts", 35)]),
        ],
        [
            Dish(slot: .breakfast, hour: 8, title: "Хліб із сиром і помідором", parts: [("bread_rye", 90), ("cheddar", 40), ("tomato_raw", 100)]),
            Dish(slot: .lunch, hour: 13, title: "Гречка з яловичиною", parts: [("beef_sirloin_steak_broiled", 180), ("buckwheat_roasted_cooked", 220), ("cabbage_raw", 150)]),
            Dish(slot: .dinner, hour: 19, title: "Макарони з томатним соусом", parts: [("pasta_cooked", 280), ("tomato_sauce", 120), ("parmesan", 25)]),
            Dish(slot: .snack, hour: 16, title: "Йогурт із мигдалем", parts: [("yogurt_plain_whole", 200), ("almonds", 30)]),
        ],
        [
            Dish(slot: .breakfast, hour: 8, title: "Вівсянка з чорницею та яйцями", parts: [("oatmeal_cooked_water", 300), ("blueberries_raw", 100), ("egg_hard_boiled", 100)]),
            Dish(slot: .lunch, hour: 13, title: "Курка з рисом", parts: [("chicken_thigh_roasted", 200), ("rice_white_cooked", 220), ("cucumber_raw", 120)]),
            Dish(slot: .dinner, hour: 19, title: "Тріска з картоплею", parts: [("cod_cooked", 220), ("potatoes_boiled", 280), ("olive_oil", 15)]),
        ],
    ]

    // MARK: Screens

    /// Opens a screen by name. "reportsWeek.end" shows the end of it. Returns false when the name belongs to somebody else.
    static func open(_ name: String, in app: AppModel) async -> Bool {
        let yesterday = app.today.adding(days: -1)
        showsEnd = name.hasSuffix(".end")
        switch name.replacingOccurrences(of: ".end", with: "") {
        case "reportsWeek": showReports(ReportPage(scope: .week, day: yesterday), in: app)
        case "reportsRunning": showReports(ReportPage(scope: .week, day: app.today), in: app)
        case "reportCharts":
            // A week above a month. At the largest text size nothing else would leave them on the first screen.
            var reports: [Report] = []
            for page in [ReportPage(scope: .week, day: yesterday), ReportPage(scope: .month, day: app.today)] {
                await app.health.show(app.healthDays(behind: page))
                if let content = try? await app.report(page) { reports.append(content.report) }
            }
            present(LabelPage { ForEach(reports, id: \.range) { EnergyChart(report: $0) } }, in: app)
        case "reportsPills":
            // Somebody who logs pills and no food, with a medicine of every day among the vitamins.
            let medicine = MedicationProduct(label: ProductLabel(category: .medication, name: "Ранкові ліки", form: .tablet, unit: .tablet))
            let plan = SchedulePlan(
                recurrence: .daily, slots: [DoseSlot(time: LocalTime(hour: 8, minute: 0)!, units: 1)], firstDay: app.today.adding(days: -4),
                zone: .followLocal
            )
            let start = FixedTimeSource(app.calendar.interval(of: plan.firstDay).lowerBound), zone = app.calendar.zone
            let steps: [@Sendable (MedicationEditor) throws -> DiaryTransaction] = [
                { try $0.save(medicine) }, { try $0.addSchedule(plan, productID: medicine.id).transaction },
            ]
            for step in steps {
                _ = try? await app.update { store in
                    var transaction = try step(MedicationEditor(reader: store, clock: start, deviceZone: zone))
                    transaction.isUserVisible = false
                    return transaction
                }
            }
            _ = try? await app.update { [today = app.today, now = app.clock.now] store in
                var transaction = DiaryTransaction(action: .voidMeal, isUserVisible: false)
                for meal in try store.fetch(MealEntry.self) { try transaction.delete(meal) }
                for review in try store.fetch(DayReview.self) { try transaction.delete(review) }
                try transaction.create(GoalRevision(
                    metric: .nutrient(.vitaminD), period: .day, target: GoalTarget(.atLeast, 20), effectiveFrom: today.adding(days: -40), createdAt: now
                ))
                return transaction
            }
            showReports(ReportPage(scope: .week, day: yesterday), in: app)
        case "reportsEstimate":
            // Nobody has connected Health, and a number of one's own stands in for the burn.
            try? await app.health.disconnectActivity(in: app)
            try? await app.changePreferences { $0.expenditure = .manual(kilocalories: 2450) }
            showReports(ReportPage(scope: .week, day: yesterday), in: app)
        case "reportsCharging", "metricCharging":
            // A watch that spends an hour and a half of every evening on its charger.
            let reader = FakeHealthReader()
            for offset in -14 ... -1 {
                let day = app.calendar.interval(of: app.today.adding(days: offset)), off = day.lowerBound.addingTimeInterval(20 * 3600)
                reader.add(.init(.restingEnergy, 1650, over: day.lowerBound...off))
                reader.add(.init(.restingEnergy, 200, over: off.addingTimeInterval(5400)...day.upperBound))
                reader.add(.init(.activeEnergy, Rational(420 - offset * 10), over: off.addingTimeInterval(-7200)...off))
            }
            ActivityDemo.reader = reader
            try? await app.health.disconnectActivity(in: app)
            try? await app.health.connectActivity(in: app)
            let page = ReportPage(scope: .week, day: yesterday)
            if name.hasPrefix("reports") { showReports(page, in: app) } else { present(MetricView(metric: .totalBurn, page: page), in: app) }
        case "reportsToday": showReports(ReportPage(scope: .day, day: app.today), in: app)
        case "reportsPatchy": showReports(ReportPage(scope: .day, day: app.today.adding(days: -4)), in: app)
        case "reportsMonth": showReports(ReportPage(scope: .month, day: app.today), in: app)
        case "reportsDay": showReports(ReportPage(scope: .day, day: yesterday), in: app)
        case "reports7": showReports(ReportPage(scope: .last7Days, day: app.today), in: app)
        case "reportsEmpty": showReports(ReportPage(scope: .week, day: app.today.adding(days: -200)), in: app)
        case "metric": present(MetricView(metric: .energyIntake, page: ReportPage(scope: .week, day: yesterday)), in: app)
        case "metricMonth": present(MetricView(metric: .energyIntake, page: ReportPage(scope: .month, day: app.today)), in: app)
        case "metricFiber": present(MetricView(metric: .nutrient(.fiber), page: ReportPage(scope: .week, day: yesterday)), in: app)
        case "metricBurn":
            _ = try? await app.update { [today = app.today, now = app.clock.now] _ in
                var transaction = DiaryTransaction(action: .setGoal, isUserVisible: false)
                try transaction.create(GoalRevision(
                    metric: .totalBurnReference, period: .day, target: GoalTarget(.about, 2600), effectiveFrom: today.adding(days: -40), createdAt: now
                ))
                return transaction
            }
            present(MetricView(metric: .totalBurn, page: ReportPage(scope: .week, day: yesterday)), in: app)
        case "metricBalance": present(MetricView(metric: .balance, page: ReportPage(scope: .week, day: yesterday)), in: app)
        case "metricSteps": present(MetricView(metric: .steps, page: ReportPage(scope: .week, day: yesterday)), in: app)
        case "metricWeight": present(MetricView(metric: .weight, page: ReportPage(scope: .month, day: app.today)), in: app)
        case "metricOmega": present(MetricView(metric: .adherence(PillsDemo.omega.id), page: ReportPage(scope: .week, day: yesterday)), in: app)
        case "metricDoses": present(MetricView(metric: .adherence(nil), page: ReportPage(scope: .week, day: yesterday)), in: app)
        case "goals": present(GoalsView(), in: app)
        case "goalHistory": present(GoalDetailView(key: GoalKey(metric: .energyIntake, period: .day)), in: app)
        case "goalWeek": present(GoalDetailView(key: GoalKey(metric: .steps, period: .week)), in: app)
        case "goalEdit": present(GoalEditorSheet(start: .change(.energyIntake, .day)), hasBar: true, in: app)
        case "goalNew": present(GoalEditorSheet(start: .new), hasBar: true, in: app)
        case "goalOneOff": present(GoalEditorSheet(start: .oneOff(nil)), hasBar: true, in: app)
        case "goalTraining": present(GoalEditorSheet(start: .change(.trainingSessions, .week)), hasBar: true, in: app)
        case "goalWeight": present(GoalEditorSheet(start: .change(.weight, .month)), hasBar: true, in: app)
        case "transferLinks": present(LabelList { Section { TransferLinks() } header: { ListTitle(tr("settings.data")) } }, in: app)
        case "export", "exportPdf", "exportCsv":
            let format: ExportFormat = name == "export" ? .archive : name == "exportPdf" ? .pdf : .csv
            present(ExportView(page: ReportPage(scope: .week, day: yesterday), format: format), in: app)
        case "import": present(ImportView(), in: app)
        case "importReview":
            guard let archive = try? await archiveOfAnotherPhone(app) else { return true }
            present(ImportView(archive: archive), in: app)
        case let name where name.hasPrefix("pdf"):
            var request = ExportRequest(format: .pdf, page: ReportPage(scope: .week, day: yesterday))
            request.parts = Set(ExportPart.allCases)
            guard let file = try? await ExportMaker(app: app).files(for: request).first, let pdf = PDFDocument(data: file.data) else { return true }
            present(PdfSheet(pdf: pdf, page: (Int(name.dropFirst(3)) ?? 1) - 1), in: app)
        default: return false
        }
        return true
    }

    private static func showReports(_ page: ReportPage, in app: AppModel) {
        start = page
        if showsEnd { present(ReportsView(), in: app) } else { app.router.tab = .reports }
    }

    /// Shows something that is normally reached by tapping.
    private static func present(_ view: some View, hasBar: Bool = false, in app: AppModel) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let content = Group { if hasBar { view } else { NavigationStack { view } } }.defaultScrollAnchor(showsEnd ? .bottom : nil)
        let host = UIHostingController(rootView: content.labelStyles().environment(app).environment(\.locale, Localizer.locale))
        host.modalPresentationStyle = .fullScreen
        scenes.first?.keyWindow?.rootViewController?.present(host, animated: false)
    }

    /// The same diary as another phone would have exported it: mostly equal, with two edits, a few records more and one
    /// that has been deleted here since.
    static func archiveOfAnotherPhone(_ app: AppModel) async throws -> DiaryArchive {
        let calendar = app.calendar, clock = app.clock, today = app.today
        let mine = try await app.load { try DiaryArchive(exporting: Set(ArchiveSection.allCases), from: $0, calendar: calendar, at: clock.now) }
        let other = try await DiaryDatabase.open(.inMemory, clock: clock)
        try await other.update { try ImportPreview(of: mine, against: $0, calendar: calendar).transaction() }
        try await other.update { store in
            var transaction = DiaryTransaction(action: .logMeal)
            let interval = calendar.interval(of: DayRange(day: today.adding(days: -1)))
            let meals = try store.fetch(MealEntry.self, RecordQuery(instants: interval)).sorted { $0.value.instant < $1.value.instant }
            if let lunch = meals.first(where: { $0.value.slot == .lunch }) {
                var changed = lunch.value
                changed.components.removeLast()
                try transaction.update(changed, expecting: lunch.revision)
            }
            if let weight = try store.fetch(WeightEntry.self).first {
                var changed = weight.value
                changed.kilograms -= 1
                try transaction.update(changed, expecting: weight.revision)
            }
            for offset in [-40, -39] { for dish in menus[-offset % 2] { try transaction.create(dish.entry(on: today.adding(days: offset), calendar)) } }
            return transaction
        }
        let product = MedicationProduct(label: ProductLabel(category: .supplement, name: "Вітамін B12", form: .tablet, unit: .tablet))
        let plan = SchedulePlan(
            recurrence: .daily, slots: [DoseSlot(time: LocalTime(hour: 9, minute: 0)!, units: 1)], firstDay: today, zone: .followLocal
        )
        try await other.update { try MedicationEditor(reader: $0, clock: clock, deviceZone: calendar.zone).save(product) }
        try await other.update { try MedicationEditor(reader: $0, clock: clock, deviceZone: calendar.zone).addSchedule(plan, productID: product.id).transaction }
        try await app.update { store in
            guard let entry = try store.fetch(WeightEntry.self).last else { return nil }
            var transaction = DiaryTransaction(action: .deleteWeight, isUserVisible: false)
            try transaction.delete(entry)
            return transaction
        }
        return try await other.read { try DiaryArchive(exporting: Set(ArchiveSection.allCases), from: $0, calendar: calendar, at: clock.now) }
    }
}

/// One page of the finished file, as a printer would get it.
private struct PdfSheet: View {
    let pdf: PDFDocument
    let page: Int

    var body: some View {
        ScrollView {
            if let sheet = pdf.page(at: page) {
                let size = sheet.bounds(for: .mediaBox).size
                Image(uiImage: sheet.thumbnail(of: CGSize(width: size.width * 2, height: size.height * 2), for: .mediaBox))
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel(sheet.string ?? "")
                    .accessibilityIdentifier("pdf.page")
            }
        }
        .navigationTitle("\(page + 1) / \(pdf.pageCount)")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
