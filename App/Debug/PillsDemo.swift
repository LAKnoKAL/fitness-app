#if DEBUG
import Foundation
import TrackerDomain
import TrackerStore

/// Synthetic pills data and screens for UI tests and screenshots.
enum PillsDemo {
    // MARK: Data

    /// Adds five products and ten days of answers to the ordinary week of `DemoData`. Everything goes through the
    /// same editors as in the app, at the moments it would have happened.
    nonisolated static func load(into database: DiaryDatabase, today: LocalDate, calendar: ReportingCalendar, now: Date) async throws {
        let start = calendar.instant(on: today.adding(days: -10), at: time(6, 0))
        for item in products {
            try await write(database, at: start, calendar) { editor, _ in try editor.save(item.product) }
            if let stock = item.stock {
                try await write(database, at: start, calendar) { editor, _ in
                    try editor.addStock(StockEntry(productID: item.product.id, change: .count, units: stock, instant: start))
                }
            }
            try await write(database, at: start, calendar) { editor, _ in
                try editor.addSchedule(item.plan(from: today.adding(days: -10)), productID: item.product.id).transaction
            }
        }
        try await write(database, at: start, calendar) { editor, _ in try editor.save(archived) }
        try await write(database, at: start, calendar) { editor, _ in try editor.archive(archived.id) }

        let planned = try await database.read { store in
            try store.fetch(Occurrence.self, RecordQuery(instants: start..<now)).map(\.value).sorted { $0.instant < $1.instant }
        }
        for dose in planned { try await answer(dose, in: database, today: today, calendar) }
        try await write(database, at: calendar.instant(on: today.adding(days: -2), at: time(15, 20)), calendar) { _, recorder in
            try recorder.recordAsNeeded(painkiller.id, units: 1, note: "після стоматолога", operationID: UUID())
        }
    }

    /// Mostly taken, with one partial, one skipped and a few doses nobody answered.
    nonisolated private static func answer(
        _ dose: Occurrence, in database: DiaryDatabase, today: LocalDate, _ calendar: ReportingCalendar
    ) async throws {
        let offset = today.days(until: dose.slot.date)
        let moment = dose.instant.addingTimeInterval(7 * 60)
        try await write(database, at: moment, calendar) { _, recorder in
            switch (dose.productID, offset) {
            case (multivitamin.id, 0), (omega.id, 0), (magnesium.id, -1), (vitaminD.id, -8): nil
            case (omega.id, -3): try recorder.record(.taken(units: 1), for: dose.id)
            case (magnesium.id, -4): try recorder.record(.skipped, for: dose.id, reason: "не було з собою")
            default: try recorder.record(.taken(), for: dose.id)
            }
        }
    }

    nonisolated private static func write(
        _ database: DiaryDatabase, at moment: Date, _ calendar: ReportingCalendar,
        _ plan: @escaping @Sendable (MedicationEditor, DoseRecorder) throws -> DiaryTransaction?
    ) async throws {
        try await database.update { store in
            let clock = FixedTimeSource(moment)
            var transaction = try plan(
                MedicationEditor(reader: store, clock: clock, deviceZone: calendar.zone),
                DoseRecorder(reader: store, clock: clock, zoneID: calendar.zoneID)
            )
            transaction?.isUserVisible = false
            return transaction
        }
    }

    // MARK: Products

    private nonisolated struct Item: Sendable {
        let product: MedicationProduct
        let recurrence: Recurrence
        let slots: [DoseSlot]
        var stock: Rational?

        func plan(from day: LocalDate) -> SchedulePlan {
            SchedulePlan(recurrence: recurrence, slots: slots, firstDay: day, zone: .followLocal)
        }
    }

    nonisolated private static func time(_ hour: Int, _ minute: Int) -> LocalTime { LocalTime(hour: hour, minute: minute)! }

    nonisolated private static func id(_ name: String) -> UUID { StableID.make("pills-demo", name) }

    nonisolated private static let products: [Item] = [
        Item(product: vitaminD, recurrence: .daily, slots: [slot(.morning, "d-slot", units: 1)], stock: 60),
        Item(product: multivitamin, recurrence: .daily, slots: [slot(.midday, "m-slot", units: 1)]),
        Item(product: omega, recurrence: .daily, slots: [slot(.evening, "o-slot", units: 2)], stock: 120),
        Item(product: magnesium, recurrence: .daily, slots: [slot(.evening, "g-slot", units: 2)], stock: 24),
        Item(product: painkiller, recurrence: .asNeeded, slots: []),
    ]

    nonisolated private static func slot(_ part: DosePart, _ name: String, units: Rational) -> DoseSlot {
        DoseSlot(id: id(name), part, units: units, hours: ReminderPreferences())
    }

    nonisolated static let vitaminD = MedicationProduct(
        id: id("vitamin-d"),
        label: ProductLabel(
            category: .supplement, name: "Вітамін D3", strength: ProductStrength(25, "мкг"), form: .softgel, unit: .softgel,
            panel: IngredientPanel(servingUnits: 1, lines: [
                IngredientLine(.vitaminD, StatedAmount(25, .ug), restated: StatedAmount(1000, .iu)),
            ])
        ),
        directions: "Вранці, під час їжі", stock: StockTracking(refillThreshold: 10)
    )
    nonisolated static let multivitamin = MedicationProduct(
        id: id("multivitamin"),
        label: ProductLabel(
            category: .supplement, name: "Мультивітаміни", form: .tablet, unit: .tablet,
            panel: IngredientPanel(servingUnits: 1, lines: [
                IngredientLine(.vitaminA, StatedAmount(800, .ug), form: .retinol),
                IngredientLine(.vitaminC, StatedAmount(80, .mg)),
                IngredientLine(.vitaminD, StatedAmount(5, .ug)),
                IngredientLine(.vitaminE, StatedAmount(18, .iu)),
                IngredientLine(.folicAcid, StatedAmount(200, .ug)),
                IngredientLine(.vitaminB12, StatedAmount(100, .percentDV, reference: .europeanUnion)),
                IngredientLine(.zinc, StatedAmount(10, .mg), form: .elemental),
                .unstated(.iodine),
            ])
        )
    )
    nonisolated static let omega = MedicationProduct(
        id: id("omega"),
        label: ProductLabel(
            category: .supplement, name: "Омега-3", strength: ProductStrength(1000, "мг"), form: .softgel, unit: .softgel,
            panel: IngredientPanel(servingUnits: 2, lines: [
                IngredientLine(.fishOil, StatedAmount(2000, .mg)), IngredientLine(.omega3, StatedAmount(600, .mg)),
                IngredientLine(.epa, StatedAmount(360, .mg)), IngredientLine(.dha, StatedAmount(240, .mg)),
            ])
        ),
        stock: StockTracking(refillThreshold: 20)
    )
    nonisolated static let magnesium = MedicationProduct(
        id: id("magnesium"),
        label: ProductLabel(
            category: .supplement, name: "Магній цитрат", form: .tablet, unit: .tablet,
            panel: IngredientPanel(servingUnits: 2, lines: [
                IngredientLine(.magnesium, StatedAmount(1200, .mg), form: .compound),
                IngredientLine(.magnesium, StatedAmount(190, .mg), form: .elemental),
            ])
        ),
        stock: StockTracking(refillThreshold: 10)
    )
    nonisolated static let painkiller = MedicationProduct(
        id: id("painkiller"),
        label: ProductLabel(category: .medication, name: "Ібупрофен", strength: ProductStrength(200, "мг"), form: .tablet, unit: .tablet),
        directions: "За потреби, після їжі"
    )
    nonisolated private static let archived = MedicationProduct(
        id: id("vitamin-c"), label: ProductLabel(category: .supplement, name: "Вітамін C", form: .powder, unit: .sachet)
    )

    // MARK: Apple Health

    /// Medications as Apple Health might share them: one similar name, one unknown, and doses of the linked one.
    static func appleMedications(now: Date) -> any AppleMedicationReading {
        FakeAppleMedications(
            found: [
                AppleMedication(id: "apple-d", name: "Вітамін D3 25 мкг", hasSchedule: true),
                AppleMedication(id: "apple-other", name: "Цетиризин", hasSchedule: false),
            ],
            logged: [
                AppleDose(
                    id: "apple-dose-1", medicationID: "apple-d", status: .taken, scheduledAt: nil,
                    instant: now.addingTimeInterval(-11.6 * 3600), units: 1
                ),
                AppleDose(
                    id: "apple-dose-2", medicationID: "apple-d", status: .taken, scheduledAt: nil,
                    instant: now.addingTimeInterval(-3 * 3600), units: nil
                ),
            ]
        )
    }

    private nonisolated struct FakeAppleMedications: AppleMedicationReading {
        let found: [AppleMedication]
        let logged: [AppleDose]
        var isSupported: Bool { true }
        func requestAccess() async throws {}
        func medications() async throws -> [AppleMedication] { found }
        func doses(in interval: Range<Date>) async throws -> [AppleDose] { logged.filter { interval.contains($0.instant) } }
    }

    // MARK: Screens

    /// Opens a screen by name. Returns false when the name belongs to somebody else.
    static func open(_ name: String, in app: AppModel) async -> Bool {
        let router = app.router, today = app.today
        await app.reminders.synchronize()
        switch name {
        case "pillsEmpty":
            await removeAll(in: app)
            router.tab = .pills
        case "pillsDenied":
            await app.reminders.fake.deny()
            await app.reminders.synchronize()
            router.tab = .pills
        case "dose": await openDose(of: omega, in: app) { $0.instant <= app.clock.now }
        case "doseEarly": await openDose(of: magnesium, in: app) { $0.instant > app.clock.now }
        case "doseTaken": await openDose(of: vitaminD, in: app) { $0.doseID != nil }
        case "doseAsNeeded": router.present(.dose(painkiller.id))
        case "product", "productPage": router.show(.pills, .product(vitaminD.id))
        case "productLow": router.show(.pills, .product(magnesium.id))
        case "productEdit": router.present(.productEditor(multivitamin.id))
        case "productNew":
            router.tab = .pills
            app.reminders.sheet = .newProduct(name: tr("pills.starter.magnesium"))
        case "schedule", "scheduleNew", "scheduleExact":
            if name == "scheduleExact" { await addExactTime(in: app) }
            router.tab = .pills
            app.reminders.sheet = .schedule(
                product: magnesium.id, schedule: name == "scheduleNew" ? nil : await scheduleID(of: magnesium, in: app)
            )
        case "scheduleTaken":
            router.tab = .pills
            app.reminders.sheet = .schedule(product: vitaminD.id, schedule: await scheduleID(of: vitaminD, in: app))
        case "panel":
            router.tab = .pills
            app.reminders.sheet = .panel(multivitamin.label)
        case "doseHistory": router.show(.pills, .doseHistory(nil))
        case "doseHistoryOne": router.show(.pills, .doseHistory(magnesium.id))
        case "coverage": router.show(.pills, .nutrientCoverage(DayRange(day: today)))
        case "diagnostics", "appleMeds", "reminderSettings":
            router.tab = .pills
            app.reminders.sheet = name == "appleMeds" ? .appleMedications : name == "diagnostics" ? .diagnostics : .settings
        case "travel", "travelEast":
            await app.reminders.pretendTravel(to: TimeZone(identifier: name == "travel" ? "Europe/London" : "Asia/Tokyo")!)
            router.tab = .pills
            app.reminders.sheet = .travel
        case "alertTaken": await answerAlert(.taken, of: omega, in: app)
        case "alertSnooze": await answerAlert(.snooze, of: omega, in: app)
        case "alertDirect":
            try? await app.changePreferences {
                $0.reminders.recordsFromNotification = true
                $0.reminders.showsNamesOnLockScreen = true
            }
            await answerAlert(.taken, of: omega, in: app)
        // The alert of one product is tapped while something else is open: a form of the router, a form of a screen below,
        // or a sheet that holds nothing.
        case "alertDuringProduct", "alertDuringSchedule", "alertDuringCheck":
            let below = ["alertDuringProduct": "productEdit", "alertDuringSchedule": "schedule", "alertDuringCheck": "diagnostics"]
            _ = await open(below[name] ?? "", in: app)
            try? await Task.sleep(for: .seconds(1))
            await answerAlert(.open, of: omega, in: app)
        // A form stands on a sheet that holds nothing by itself. The test opens the form, and only then the alert comes.
        case "alertAboveAppleMeds", "alertAboveSettings":
            if name == "alertAboveSettings" { router.present(.settings) } else { _ = await open("appleMeds", in: app) }
            while app.reminders.openSheets < 2 { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .seconds(1))
            await answerAlert(.open, of: omega, in: app)
        default: return false
        }
        return true
    }

    /// The button on an alert, reported the way the system does it. UI tests cannot reach a real alert.
    private static func answerAlert(_ action: ReminderAction, of product: MedicationProduct, in app: AppModel) async {
        app.router.tab = .pills
        guard let dose = await dose(of: product, in: app, where: { $0.instant <= app.clock.now }) else { return }
        // Planned the minute before it was due, as the system would still hold it.
        let clock = FixedTimeSource(dose.instant.addingTimeInterval(-60)), zone = app.reminders.deviceZone, preferences = app.preferences
        let alerts = try? await app.load {
            try ReminderPlanner(reader: $0, clock: clock, deviceZone: zone, preferences: preferences).plan().requests
        }
        guard let alert = alerts?.first(where: { $0.id.hasSuffix(dose.id.uuidString) }) else { return }
        let response = ReminderResponse(id: alert.id, fingerprint: alert.fingerprint, action: action.rawValue)
        await app.reminders.answer(response, givenAt: app.clock.now, in: app)
    }

    /// An exact time next to a part of the day, the way it comes with a diary from another app version.
    private static func addExactTime(in app: AppModel) async {
        guard let id = await scheduleID(of: magnesium, in: app) else { return }
        let clock = app.clock, zone = app.reminders.deviceZone, extra = DoseSlot(id: self.id("g-exact"), time: time(22, 30), units: 1)
        _ = try? await app.update { store in
            guard var plan = try store.fetch(ScheduleRevision.self, RecordQuery(linkedTo: id)).first?.value.plan else { return nil }
            plan.slots.append(extra)
            return try MedicationEditor(reader: store, clock: clock, deviceZone: zone).editSchedule(id, to: plan).transaction
        }
    }

    private static func openDose(of product: MedicationProduct, in app: AppModel, where isWanted: (Occurrence) -> Bool) async {
        if let dose = await dose(of: product, in: app, where: isWanted) { app.router.present(.dose(dose.id)) }
    }

    private static func dose(
        of product: MedicationProduct, in app: AppModel, where isWanted: (Occurrence) -> Bool
    ) async -> Occurrence? {
        let range = DayRange(start: app.today, end: app.today.adding(days: 3))
        let doses = (try? await app.load { try $0.fetch(Occurrence.self, RecordQuery(days: range)).map(\.value) }) ?? []
        return doses.sorted { $0.instant < $1.instant }.first { $0.productID == product.id && isWanted($0) }
    }

    private static func scheduleID(of product: MedicationProduct, in app: AppModel) async -> UUID? {
        let id = product.id
        return (try? await app.load { try $0.fetch(ScheduleRevision.self, RecordQuery(group: id)).first?.value.scheduleID }) ?? nil
    }

    private static func removeAll(in app: AppModel) async {
        _ = try? await app.update { store in
            var transaction = DiaryTransaction(action: .archiveProduct, isUserVisible: false)
            for item in try store.fetch(MedicationProduct.self) { try transaction.delete(item) }
            for item in try store.fetch(ScheduleRevision.self) { try transaction.delete(item) }
            for item in try store.fetch(Occurrence.self) { try transaction.delete(item) }
            for item in try store.fetch(DoseEvent.self) { try transaction.delete(item) }
            for item in try store.fetch(StockEntry.self) { try transaction.delete(item) }
            return transaction
        }
    }
}
#endif
