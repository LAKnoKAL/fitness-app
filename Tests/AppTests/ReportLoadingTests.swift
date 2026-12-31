import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// What a report collects from the diary. It also reads the time before its period, and none of that may leak into it.
@MainActor
@Suite struct ReportLoadingTests {
    private let kyiv = ReportingCalendar(zoneID: "Europe/Kyiv")

    private func day(_ iso: String) -> LocalDate { LocalDate(iso: iso)! }
    private func at(_ iso: String, _ time: String) -> Date { kyiv.instant(on: day(iso), at: LocalTime(text: time)!) }

    private func open(_ iso: String, _ time: String) async -> AppModel {
        var configuration = LaunchConfiguration(
            storeDirectory: URL.temporaryDirectory.appending(path: "app-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        )
        configuration.clock = FixedTimeSource(at(iso, time))
        configuration.usesFakeServices = true
        let app = AppModel(configuration: configuration)
        await app.open()
        return app
    }

    /// Writes through the editors of the app, at the moment it would have happened.
    private func write(
        _ iso: String, _ time: String, in app: AppModel, _ plan: @escaping @Sendable (MedicationEditor, DoseRecorder) throws -> DiaryTransaction
    ) async throws {
        let clock = FixedTimeSource(at(iso, time)), kyiv = kyiv
        try await app.update { store in
            try plan(
                MedicationEditor(reader: store, clock: clock, deviceZone: kyiv.zone),
                DoseRecorder(reader: store, clock: clock, zoneID: kyiv.zoneID)
            )
        }
    }

    private func product(_ name: String, _ category: ProductLabel.Category) -> MedicationProduct {
        MedicationProduct(label: ProductLabel(category: category, name: name, form: .tablet, unit: .tablet))
    }

    private func answer(_ answer: DoseAnswer, _ product: MedicationProduct, _ iso: String, _ time: String, in app: AppModel) async throws {
        let date = day(iso), id = product.id
        let planned = try await app.load { store in
            try store.fetch(Occurrence.self).map(\.value).first { $0.productID == id && $0.slot.date == date }
        }
        let dose = try #require(planned).id
        try await write(iso, time, in: app) { _, recorder in try #require(try recorder.record(answer, for: dose)) }
    }

    @Test func dosesOutsideThePlanBelongToThePeriodTheyWereTakenIn() async throws {
        let app = await open("2026-12-21", "13:00")
        let painkiller = product("Знеболювальне", .medication), morning = product("Ранкові ліки", .medication)
        let magnesium = product("Магній", .supplement)
        for item in [painkiller, morning, magnesium] {
            try await write("2026-11-01", "08:00", in: app) { editor, _ in try editor.save(item) }
        }
        for (item, hour) in [(morning, 8), (magnesium, 21)] {
            let slot = DoseSlot(time: LocalTime(hour: hour, minute: 0)!, units: 1), first = day("2026-12-19")
            try await write("2026-12-19", "07:00", in: app) { editor, _ in
                try editor.addSchedule(
                    SchedulePlan(recurrence: .daily, slots: [slot], firstDay: first, zone: .followLocal), productID: item.id
                ).transaction
            }
        }
        for (iso, units) in [("2026-11-12", 1), ("2026-11-20", 1), ("2026-12-05", 2)] {
            try await write(iso, "15:00", in: app) { _, recorder in
                try recorder.recordAsNeeded(painkiller.id, units: Rational(units), operationID: UUID())
            }
        }
        try await answer(.taken(), morning, "2026-12-19", "08:05", in: app)
        try await answer(.taken(units: 2), morning, "2026-12-20", "08:05", in: app)
        try await answer(.taken(), magnesium, "2026-12-19", "21:05", in: app)
        try await answer(.skipped, magnesium, "2026-12-20", "21:05", in: app)

        func doses(_ scope: ReportScope, _ iso: String) async throws -> (outside: [String: Rational], medicines: String, vitamins: String) {
            let content = try await app.report(ReportPage(scope: scope, day: day(iso)))
            let outside = content.products.compactMap { item in content.doses.products[item.id].map { (item.label.name, $0.offScheduleUnits) } }
            func counts(_ category: ProductLabel.Category) -> String {
                let counts = content.doses.counts(for: category, among: content.products)
                return "\(counts.taken)/\(counts.eligible)"
            }
            return (Dictionary(uniqueKeysWithValues: outside.filter(\.1.isPositive)), counts(.medication), counts(.supplement))
        }
        // This morning's dose is due and has no answer. The one of this evening is not due yet.
        let december = try await doses(.month, "2026-12-21")
        #expect(december.outside == ["Знеболювальне": 2, "Ранкові ліки": 1])
        #expect(december.medicines == "2/3" && december.vitamins == "1/2")
        let november = try await doses(.month, "2026-11-30")
        #expect(november.outside == ["Знеболювальне": 2] && november.medicines == "0/0")
        let week = try await doses(.week, "2026-12-20")
        #expect(week.outside == ["Ранкові ліки": 1] && week.medicines == "2/2")
        #expect(try await doses(.day, "2026-12-19").outside.isEmpty)
    }
}
