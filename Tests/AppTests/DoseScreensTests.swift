import Foundation
import Testing
import TrackerDomain
@testable import Tracker

private let kyiv = ReportingCalendar(zoneID: "Europe/Kyiv")
private let slotID = UUID(), scheduleID = UUID()

private func at(_ iso: String, _ time: String) -> Date { kyiv.instant(on: LocalDate(iso: iso)!, at: LocalTime(text: time)!) }

private func plan(_ units: Rational, alerts: Bool = true) -> SchedulePlan {
    SchedulePlan(
        recurrence: .daily, slots: [DoseSlot(id: slotID, .morning, units: units, hours: ReminderPreferences())],
        firstDay: LocalDate(iso: "2026-12-21")!, zone: .fixed("Europe/Kyiv"), remindersEnabled: alerts
    )
}

private let tablets = MedicationProduct(
    label: ProductLabel(category: .medication, name: "Препарат", strength: ProductStrength(500, "мг"), form: .tablet, unit: .tablet),
    stock: StockTracking()
)

private final class Clock: TimeSource, @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

/// An empty diary on the morning of 21 December.
@MainActor
private struct Desk {
    let app: AppModel
    let clock = Clock(at("2026-12-21", "06:00"))

    init() async {
        var configuration = LaunchConfiguration(
            storeDirectory: URL.temporaryDirectory.appending(path: "dose-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        )
        configuration.clock = clock
        configuration.usesFakeServices = true
        app = AppModel(configuration: configuration)
        await app.open()
    }

    func edit(_ change: @escaping @Sendable (MedicationEditor) throws -> DiaryTransaction) async throws {
        let clock = clock
        try await app.update { try change(MedicationEditor(reader: $0, clock: clock, deviceZone: kyiv.zone)) }
    }

    func record(_ change: @escaping @Sendable (DoseRecorder) throws -> DiaryTransaction?) async throws {
        let clock = clock
        try await app.update { try change(DoseRecorder(reader: $0, clock: clock, zoneID: kyiv.zoneID)) }
    }

    func subject(_ id: UUID) async throws -> DoseSubject {
        let clock = clock
        return try await app.load { try DoseSubject.load(id, from: $0, clock: clock, zoneID: kyiv.zoneID) }
    }

    func doses(of product: UUID) async throws -> [Occurrence] {
        try await app.load { try $0.fetch(Occurrence.self).map(\.value).filter { $0.productID == product }.sorted { $0.instant < $1.instant } }
    }

    func draft(of product: UUID) async throws -> ProductDraft {
        let now = clock.now
        let (stored, counted) = try await app.load { store in
            let stored = try store.find(MedicationProduct.self, product)!
            return (stored, try CountedAmounts.load(of: stored.value, from: store, now: now))
        }
        return ProductDraft(stored, counted: counted, decimalSeparator: ",")
    }
}

/// What the dose sheet and the product form know before a person decides, and the words they use for it.
@MainActor
@Suite struct DoseScreensTests {
    /// pills-16
    @Test func aRecordedDoseKeepsTheLabelItWasTakenFrom() async throws {
        let desk = await Desk(), product = tablets
        try await desk.edit { try $0.save(product) }
        try await desk.edit { try $0.addSchedule(plan(2), productID: product.id, scheduleID: scheduleID).transaction }
        let dose = try #require(try await desk.doses(of: product.id).first)
        desk.clock.now = at("2026-12-21", "08:05")
        try await desk.record { try $0.record(.taken(), for: dose.id) }
        var renewed = product
        renewed.label.name = "Препарат Форте"
        renewed.label.strength = ProductStrength(1000, "мг")
        renewed.label.unit = .milliliter
        let newLabel = renewed
        try await desk.edit { try $0.save(newLabel) }

        let old = try await desk.subject(dose.id)
        #expect(old.label == product.label && old.product.label == newLabel.label)
        let next = try #require(try await desk.doses(of: product.id).last)
        #expect(try await desk.subject(next.id).label == newLabel.label)
    }

    /// pills-28: whether a dose can ring again is up to the latest version of its schedule.
    @Test func anAlertThatCannotRingIsNotOffered() async throws {
        let desk = await Desk(), product = tablets
        try await desk.edit { try $0.save(product) }
        try await desk.edit { try $0.addSchedule(plan(1), productID: product.id, scheduleID: scheduleID).transaction }
        let dose = try #require(try await desk.doses(of: product.id).first)
        desk.clock.now = at("2026-12-21", "08:20")
        let due = try await desk.subject(dose.id)
        #expect(due.hasAlerts && due.canSnooze && !due.isPaused)

        try await desk.edit { try $0.editSchedule(scheduleID, to: plan(1, alerts: false)).transaction }
        #expect(try await desk.subject(dose.id).hasAlerts == false, "Planned with alerts, switched off since")
        try await desk.edit { try $0.editSchedule(scheduleID, to: plan(1)).transaction }
        try await desk.edit { try $0.pauseSchedule(scheduleID) }
        let paused = try await desk.subject(dose.id)
        #expect(paused.isPaused && !paused.canSnooze && paused.isInPause == false, "It was due before the pause")

        // Yesterday's dose waits in the review list and rings no more.
        try await desk.edit { try $0.resumeSchedule(scheduleID) }
        desk.clock.now = at("2026-12-22", "09:00")
        #expect(try await desk.subject(dose.id).canSnooze == false)
    }

    /// pills-40
    @Test func onlyAnIntakeFromTheCountedPackageGoesBackIntoStock() async throws {
        let desk = await Desk(), product = tablets
        try await desk.edit { try $0.save(product) }
        try await desk.record { try $0.recordAsNeeded(product.id, units: 1, operationID: UUID()) }
        let early = try #require(try await desk.app.load { try $0.fetch(DoseEvent.self).first?.id })
        #expect(try await desk.subject(early).returnsToStock == false, "Nothing was counted yet")
        desk.clock.now = at("2026-12-21", "07:00")
        let counted = desk.clock.now
        try await desk.edit { try $0.addStock(StockEntry(productID: product.id, change: .count, units: 20, instant: counted)) }
        #expect(try await desk.subject(early).returnsToStock == false, "It was missing from the package when it was counted")

        try await desk.edit { try $0.addSchedule(plan(1), productID: product.id, scheduleID: scheduleID).transaction }
        let dose = try #require(try await desk.doses(of: product.id).first)
        desk.clock.now = at("2026-12-21", "08:05")
        try await desk.record { try $0.record(.skipped, for: dose.id) }
        #expect(try await desk.subject(dose.id).returnsToStock == false)
        let skipped = try #require(try await desk.subject(dose.id).recorded?.id)
        try await desk.record { try $0.correct(skipped, to: .taken()) }
        let taken = try await desk.subject(dose.id)
        #expect(taken.returnsToStock)
        #expect(taken.past.count == 1, "The skipped answer stays readable")
    }

    /// pills-17: one capsule must not become one drop without a question.
    @Test func aNewUnitAsksAboutTheAmountsCountedInTheOldOne() async throws {
        let desk = await Desk()
        var vitamin = tablets
        vitamin.label = ProductLabel(
            category: .supplement, name: "Вітамін D", form: .capsule, unit: .capsule,
            panel: IngredientPanel(servingUnits: 1, lines: [IngredientLine(.vitaminD, StatedAmount(25, .ug))])
        )
        let product = vitamin, now = desk.clock.now
        try await desk.edit { try $0.save(product) }
        #expect(try await desk.draft(of: product.id).amountsInAnotherUnit == nil)
        try await desk.edit { try $0.addStock(StockEntry(productID: product.id, change: .count, units: 50, instant: now)) }
        try await desk.edit { try $0.addSchedule(plan(1), productID: product.id, scheduleID: scheduleID).transaction }

        var draft = try await desk.draft(of: product.id)
        draft.name = "Вітамін D3"
        #expect(draft.amountsInAnotherUnit == nil)
        (draft.form, draft.unit) = (.drops, .drop)
        let amounts = try #require(draft.amountsInAnotherUnit)
        #expect(amounts.planned == [1] && amounts.left == 50 && amounts.serving == 1)
        draft.panel?.servingUnits = 5
        #expect(draft.amountsInAnotherUnit?.serving == nil, "Typed for the new package")

        draft.becomeNewProduct()
        #expect(draft.isNew && draft.id != product.id && draft.amountsInAnotherUnit == nil && draft.panel?.servingUnits == 5)
        draft = try await desk.draft(of: product.id)
        draft.unit = .drop
        draft.becomeNewProduct()
        #expect(draft.panel == nil, "The ingredients of the capsules stay with the capsules")

        // panel-17: a corrected line is no answer to the question about the serving.
        draft = try await desk.draft(of: product.id)
        draft.panel?.lines[0].amount.value = 50
        draft.unit = .drop
        #expect(draft.amountsInAnotherUnit?.serving == 1)
        draft.becomeNewProduct()
        #expect(draft.panel?.lines.count == 1 && draft.panel?.servingUnits == 0, "The form asks for the serving")
        // panel-16: a new product is not in the archive, wherever it comes from.
        try await desk.edit { try $0.archive(product.id) }
        draft = try await desk.draft(of: product.id)
        draft.becomeNewProduct()
        #expect(draft.product.isArchived == false)
    }

    /// pills-4 and pills-42
    @Test func amountsAreShownWithAllTheirDigits() {
        let display = Display(preferences: Preferences())
        func label(_ strength: ProductStrength) -> ProductLabel {
            ProductLabel(category: .medication, name: "Препарат", strength: strength, form: .tablet, unit: .tablet)
        }
        #expect(display.strength(label(ProductStrength("0.0625", "мг"))) == "0,0625\u{00A0}мг")
        #expect(display.strength(label(ProductStrength(875, others: [125], "мг"))) == "875/125\u{00A0}мг")
        let tablet = label(ProductStrength(500, "мг"))
        let shown = [Rational(1, 8), Rational(1, 2), "1.5", "0.0625", 2, Rational(1, 3)].map { display.units($0, of: tablet) }
        #expect(shown.map { $0.replacingOccurrences(of: "\u{00A0}", with: " ") }
            == ["0,125 таблетки", "½ таблетки", "1,5 таблетки", "0,0625 таблетки", "2 таблетки", "⅓ таблетки"])
        // words-6: the space of the thousands stands inside the number.
        #expect([1000, 2, 1].map { display.unitWord(for: $0, of: tablet) } == ["таблеток", "таблетки", "таблетка"])
        #expect(display.stated(StatedAmount("0.0025", .mg), .equals) == "0,0025\u{00A0}мг")
        #expect(display.stated(StatedAmount(1000, .iu), .equals) == "1000\u{00A0}МО")
        #expect(display.stated(StatedAmount(80, .mg), .lessThan) == "<\u{00A0}80\u{00A0}мг")
        #expect(display.stated(StatedAmount(80, .mg), .approximate) == "≈\u{00A0}80\u{00A0}мг")
    }

    /// "< 80 mg" of a label stood in the form as a plain 80, so a person confirmed a number that is not printed.
    @Test func theSignOfALabelStaysWithItsNumber() {
        let line = IngredientLine(.vitaminC, StatedAmount(80, .mg), qualifier: .lessThan)
        var draft = IngredientDraft(line, decimalSeparator: ",")
        #expect(draft.qualifier == .lessThan && draft.line == line)
        draft.text = "100"
        #expect(draft.qualifier == .equals && draft.line?.qualifier == .equals, "A number somebody typed is what it says")
    }

    /// Nobody typed a clock time, so none is shown. The moment of a tap costs nothing and stays.
    @Test func anIntakeByPartOfTheDayShowsThePart() async throws {
        let desk = await Desk(), product = tablets, today = LocalDate(iso: "2026-12-22")!
        try await desk.edit { try $0.save(product) }
        try await desk.edit { try $0.addSchedule(plan(1), productID: product.id, scheduleID: scheduleID).transaction }
        let dose = try #require(try await desk.doses(of: product.id).first)
        #expect(desk.app.display.planned(dose, today: today, phone: kyiv.zone) == "Вчора, ранок")
        desk.clock.now = at("2026-12-22", "09:00")
        try await desk.record { try $0.record(.taken(), for: dose.id, at: at("2026-12-21", "13:00"), part: .midday) }
        let event = try #require(try await desk.subject(dose.id).recorded?.value)
        #expect(desk.app.display.state(of: event) == "прийнято в обід")
        #expect(desk.app.display.hour(planned: event, phone: kyiv.zone) == "Ранок")
        #expect(desk.app.display.moment(of: event, today: today, phone: kyiv.zone) == "Вчора, обід")
        try await desk.record { try $0.correct(event.id, at: at("2026-12-21", "13:10")) }
        let tapped = try #require(try await desk.subject(dose.id).recorded?.value)
        #expect(desk.app.display.state(of: tapped) == "прийнято о\u{00A0}13:10")
    }

    /// pills-37. A moment is a value on its own and begins with a capital. In a sentence it does not, except where English
    /// writes one.
    @Test func aMomentBeginsWithACapitalAndASentenceGoesOnWithoutIt() {
        let display = Display(preferences: Preferences()), today = LocalDate(iso: "2026-12-21")!
        func moment(_ iso: String) -> String { display.moment(at(iso, "08:05"), in: "Europe/Kyiv", today: today, phone: kyiv.zone) }
        #expect(moment("2026-12-20") == "Вчора, 08:05" && moment("2026-12-20").lowercasedFirst == "вчора, 08:05")
        #expect(moment("2026-12-19") == "Сб, 19\u{00A0}грудня, 08:05" && moment("2026-12-19").lowercasedFirst.hasPrefix("сб"))
        Localizer.use(.english)
        defer { Localizer.use(.ukrainian) }
        #expect(moment("2026-12-20").lowercasedFirst == "yesterday, 08:05" && moment("2026-12-19").lowercasedFirst.hasPrefix("Sat"))
    }

    /// words-3. The alert of a dose after the pause is planned, so the sheet must not deny it.
    @Test func onlyADoseInsideThePauseHasNoReminder() async throws {
        let desk = await Desk(), product = tablets
        try await desk.edit { try $0.save(product) }
        try await desk.edit { try $0.addSchedule(plan(1), productID: product.id, scheduleID: scheduleID).transaction }
        try await desk.edit { try $0.pauseSchedule(scheduleID, until: at("2026-12-25", "00:00")) }
        let doses = try await desk.doses(of: product.id)
        func subject(_ iso: String) async throws -> DoseSubject {
            try await desk.subject(try #require(doses.first { $0.slot.date == LocalDate(iso: iso)! && $0.standing == .active }).id)
        }
        let inside = try await subject("2026-12-22"), after = try await subject("2026-12-25")
        #expect(inside.isInPause && inside.isPaused && !after.isPaused && after.canSnooze)
    }

    /// The dose of this hour was "now" on the Pills tab and "no answer" in the history. And two products of one evening stood in
    /// another order every day.
    @Test func theHistorySaysTheSameAsTheListOfToday() async throws {
        let desk = await Desk(), names = ["Вітамін D3", "Магній"], today = LocalDate(iso: "2026-12-21")!
        for name in names.reversed() {
            var product = tablets
            product.id = UUID()
            product.label.name = name
            let saved = product
            try await desk.edit { try $0.save(saved) }
            try await desk.edit { try $0.addSchedule(plan(1), productID: saved.id, scheduleID: UUID()).transaction }
        }
        func shown(at time: String, on iso: String) async throws -> (names: [String], states: [DoseState]) {
            let now = at(iso, time)
            desk.clock.now = now
            let items = try await desk.app.load {
                try DoseHistory.load(
                    DayRange(start: today, end: today.adding(days: 3)), productID: nil, now: now, overdueAfterMinutes: 60, calendar: kyiv, from: $0
                ).sections.flatMap(\.items)
            }
            return (items.map(\.name), items.compactMap { if case .unanswered(_, _, let state) = $0 { state } else { nil } })
        }
        let hour = try #require(try await desk.app.load { try $0.fetch(ScheduleRevision.self).first?.value.plan.slots.first?.time.text })
        let soon = try await shown(at: String(hour.prefix(3)) + "20", on: "2026-12-22")
        #expect(soon.states.prefix(2) == [.due, .due])
        let later = try await shown(at: "23:30", on: "2026-12-23")
        #expect(Set(later.states) == [.overdue] || Set(later.states) == [.overdue, .unlogged])
        #expect(later.names == names + names + names)
    }

    /// dose-1, dose-11: the tablet of tomorrow is swallowed tonight. It has to be somewhere, and to say when it was.
    @Test func aDoseOfAnotherDayIsInTheHistoryWithItsDay() async throws {
        let desk = await Desk(), product = tablets, display = desk.app.display
        try await desk.edit { try $0.save(product) }
        try await desk.edit { try $0.addSchedule(plan(1), productID: product.id, scheduleID: scheduleID).transaction }
        let dose = try #require(try await desk.doses(of: product.id).first { $0.slot.date == LocalDate(iso: "2026-12-22")! })
        desk.clock.now = at("2026-12-21", "22:10")
        try await desk.record { try $0.record(.taken(), for: dose.id) }
        let now = desk.clock.now, today = LocalDate(iso: "2026-12-21")!
        let history = try await desk.app.load {
            try DoseHistory.load(
                DayRange(start: today.adding(days: -6), end: today.adding(days: 1)), productID: nil, now: now, overdueAfterMinutes: 60,
                calendar: kyiv, from: $0
            )
        }
        let event = try #require(try await desk.subject(dose.id).recorded?.value)
        #expect(history.sections.first?.items.map(\.id) == [event.id])
        #expect(display.state(of: event, today: today, phone: kyiv.zone) == "прийнято: сьогодні, 22:10")
        #expect(display.state(of: event, today: today.adding(days: 1), phone: kyiv.zone) == "прийнято: вчора, 22:10")
        // The clock of the diary is named when the phone goes by another one.
        try await desk.record { try $0.correct(event.id, at: at("2026-12-21", "08:05")) }
        let first = try #require(try await desk.doses(of: product.id).first)
        desk.clock.now = at("2026-12-21", "22:20")
        try await desk.record { try $0.record(.taken(), for: first.id, at: at("2026-12-21", "08:07")) }
        let taken = try #require(try await desk.subject(first.id).recorded?.value)
        #expect(display.state(of: taken, today: today, phone: TimeZone(identifier: "Europe/London")!) == "прийнято о\u{00A0}08:07 (Київ)")
        #expect(display.state(of: taken, today: today, phone: kyiv.zone) == "прийнято о\u{00A0}08:07")
    }

    /// dose-3. "In the morning" is stored as 08:00. After a count at ten it takes nothing from the package, and that is said.
    @Test func aDoseBeforeTheCountOfItsDayIsPointedOut() async throws {
        let desk = await Desk(), product = tablets
        try await desk.edit { try $0.save(product) }
        try await desk.edit { try $0.addSchedule(plan(1), productID: product.id, scheduleID: scheduleID).transaction }
        let dose = try #require(try await desk.doses(of: product.id).first), counted = at("2026-12-21", "10:00")
        #expect(try await desk.subject(dose.id).isBeforeCount(dose.instant, kyiv) == false, "Nothing was counted")
        desk.clock.now = counted
        try await desk.edit { try $0.addStock(StockEntry(productID: product.id, change: .count, units: 30, instant: counted)) }
        desk.clock.now = at("2026-12-21", "14:00")
        let subject = try await desk.subject(dose.id)
        #expect(subject.isBeforeCount(dose.instant, kyiv) && !subject.isBeforeCount(desk.clock.now, kyiv))
        #expect(!subject.isBeforeCount(at("2026-12-20", "19:00"), kyiv), "Yesterday's dose was missing from the package for sure")
    }

    /// panel-14: what does not count is marked on the page of the product too.
    @Test func aLineThatDoesNotCountSaysWhy() {
        let display = Display(preferences: Preferences())
        let lines = [
            IngredientLine.unstated(.zinc, visibleText: "Цинк l0 мг"), IngredientLine(.magnesium, StatedAmount(1200, .mg), form: .compound),
            IngredientLine(.vitaminA, StatedAmount(800, .ug), form: .supplementalBetaCarotene), IngredientLine(.vitaminC, StatedAmount(80, .mg)),
        ]
        let panel = IngredientPanel(servingUnits: 1, lines: lines)
        let issues = lines.map { display.issue(of: $0, in: panel) }
        #expect(issues[0]?.contains("Цинк l0 мг") == true && issues[1]?.contains("вагу сполуки") == true)
        #expect(issues[2]?.contains("бета-каротину") == true && issues[3] == nil)
    }

    /// panel-18 and words-21. A photo nobody saw says nothing about the ingredients.
    @Test func photosThatCannotBeReadAreCounted() async {
        let label = DebugPictures.table(title: "Склад на 2 капсули", rows: [("Вітамін C", "80 мг"), ("Цинк", "10 мг")])
        let some = await SupplementLabel.read([label, nil, Data("no picture".utf8)])
        #expect(some.label != nil && some.missing == 2)
        let none = await SupplementLabel.read([nil])
        #expect(none.label == nil && none.missing == 1)
    }

    /// pills-3. A new product has no form until somebody has looked at the package, and the form decides what is counted.
    @Test func aNewProductIsNotCalledATablet() {
        var draft = ProductDraft(category: .supplement, name: "Омега-3")
        #expect(draft.form == nil && draft.label.unit == .other && draft.label.customUnit == nil)
        let display = Display(preferences: Preferences()), label = draft.label
        #expect([1, 2, 5].map { display.units($0, of: label) } == ["1\u{00A0}одиниця", "2\u{00A0}одиниці", "5\u{00A0}одиниць"])
        #expect(display.unitWord(for: nil, of: label) == "одиниць", "Something neutral stands next to a number until then")
        (draft.unit, draft.customUnit) = (.other, "ампула")
        #expect(display.units(2, of: draft.label) == "2\u{00A0}×\u{00A0}ампула")
    }

    /// The label names the form, and a form that somebody chose stays.
    @Test func aPhotographedLabelFillsInTheForm() throws {
        let label = try #require(SupplementLabel([
            RecognizedImage(id: "img-1", text: "Вітамін D3 краплі\nВміст в 1 краплі: вітамін D3 12,5 мкг (500 МО)"),
        ]))
        let read = ProductDraft(label)
        #expect(read.form == .drops && read.unit == .drop && read.panel?.lines.map(\.nutrient) == [.vitaminD])
        var draft = ProductDraft(category: .supplement, name: "")
        (draft.form, draft.unit) = (.liquid, .milliliter)
        draft.takeForm(from: label)
        #expect(draft.form == .liquid && draft.unit == .milliliter)
    }

    /// A changed schedule goes on as before today and begins tomorrow, although its plan is older.
    @Test func aScheduleThatBeginsTomorrowSaysSo() {
        let display = Display(preferences: Preferences()), london = TimeZone(identifier: "Europe/London")!
        func period(from effective: Date, now: Date) -> String? {
            display.period(
                ScheduleRevision(scheduleID: scheduleID, revision: 2, productID: tablets.id, effectiveFrom: effective, plan: plan(1)),
                now: now, phone: london
            )
        }
        // The plan goes by Kyiv, where the day begins two hours earlier than on the phone in London.
        #expect(period(from: at("2026-12-23", "00:00"), now: at("2026-12-22", "20:00")) == "З 23\u{00A0}грудня")
        #expect(period(from: at("2026-12-23", "00:30"), now: at("2026-12-23", "00:30")) == nil, "It has begun, whatever date the phone has")
    }

    /// Fat, starch and the like come from food labels and have a place of their own. What the label of a product adds stays.
    @Test func theOverviewOfVitaminsHoldsNothingElse() async throws {
        let desk = await Desk(), clock = desk.clock, now = desk.clock.now
        var capsules = tablets
        capsules.label = ProductLabel(
            category: .supplement, name: "Кофермент", form: .capsule, unit: .capsule, panel: IngredientPanel(servingUnits: 1, lines: [
                IngredientLine(.custom("Кофермент Q10"), StatedAmount(100, .mg)), IngredientLine(.vitaminE, StatedAmount(12, .mg)),
                IngredientLine(.fiber, StatedAmount(1, .g)),
            ])
        )
        let product = capsules
        try await desk.edit { try $0.save(product) }
        try await desk.record { try $0.recordAsNeeded(product.id, units: 1, operationID: UUID()) }
        var nutrients = NutrientVector()
        for id in NutrientID.labelCore + [.totalCarbohydrate, .polyols, .alcohol, .custom("starch"), .vitaminC, .iron, .dha] {
            nutrients[id] = NutrientAmount(1)
        }
        var meal = desk.app.blankMeal()
        meal.components = [MealComponent(
            food: FoodSnapshot(name: "Каша", basis: Measure(1, .serving), nutrients: nutrients), quantity: EnteredQuantity(1, .serving)
        )]
        let eaten = meal
        try await desk.app.update { try DiaryEditor(reader: $0, calendar: kyiv, clock: clock).add(eaten, as: .consumed).transaction }
        let coverage = try await desk.app.load {
            try NutrientCoverage.load(DayRange(day: LocalDate(iso: "2026-12-21")!), calendar: kyiv, now: now, from: $0)
        }
        #expect(coverage.groups.map(\.id) == ["vitamins", "minerals", "fattyAcids", "other"])
        #expect(coverage.groups.map(\.nutrients) == [[.vitaminC, .vitaminE], [.iron], [.dha], [.custom("Кофермент Q10")]])
    }
}
