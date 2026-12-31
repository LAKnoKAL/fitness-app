import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// What happens to pictures between the camera and the diary. The pictures are drawn, and the phone's own text
/// recognition reads them.
@MainActor
@Suite(.serialized) struct ConversationModelTests {
    private struct Clock: TimeSource { let now: Date }

    private let kyiv = ReportingCalendar(zoneID: "Europe/Kyiv")

    private func open(_ iso: String, _ time: String, store: URL? = nil) async -> AppModel {
        var configuration = LaunchConfiguration(
            storeDirectory: store ?? .temporaryDirectory.appending(path: "app-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        )
        configuration.clock = Clock(now: kyiv.instant(on: LocalDate(iso: iso)!, at: LocalTime(text: time)!))
        configuration.usesFakeServices = true
        let app = AppModel(configuration: configuration)
        await app.open()
        return app
    }

    private func label(in model: ConversationModel) throws -> LabelReview {
        guard case .label(let review)? = model.turns.last?.reply else {
            throw Missing(what: "a label, got \(String(describing: model.turns.last?.reply))")
        }
        return review
    }

    private struct Missing: Error { let what: String }

    /// Each picture of a paste arrives on its own, while the ones before it are still being prepared.
    @Test func picturesThatArriveTogetherKeepTheirOwnNames() async {
        let app = await open("2026-12-21", "13:00"), model = ConversationModel()
        async let first: Void = model.attach([DebugPictures.plate], in: app)
        async let second: Void = model.attach([DebugPictures.plate], in: app)
        async let third: Void = model.attach([DebugPictures.plate], in: app)
        #expect(!model.canSend, "Half of the pictures must not be sent alone")
        _ = await (first, second, third)
        #expect(model.attachments.map(\.id) == ["img-1", "img-2", "img-3"])
        #expect(model.preparing == 0 && model.canSend)
    }

    /// "Записати їжу" says what the photo is for, not that it shows a plate.
    @Test func aLabelIsReadWhateverItIsFor() async throws {
        let app = await open("2026-12-21", "13:00"), model = ConversationModel(mode: .log)
        await model.attach(DebugPictures.label, in: app)
        model.text = "200 г"
        await model.send(in: app)
        #expect(try label(in: model).entry.composer.meal.totals[.energy].knownValue == 260)
    }

    /// "Записати вручну" under a label that cannot be read must lead somewhere else.
    @Test func theWayThePersonChoosesIsFinal() async throws {
        let app = await open("2026-12-21", "13:00"), model = ConversationModel(mode: .log)
        await model.attach(DebugPictures.label, in: app)
        await model.send(in: app)
        await model.ask(try #require(model.turns.last), as: .log, in: app)
        guard case .plate? = model.turns.last?.reply else { throw Missing(what: "the question what is on the plate") }
    }

    /// Shared at lunch and opened the next morning: the food belongs to lunch. Words that name a meal win.
    @Test func anOldPictureBelongsToItsOwnDay() async throws {
        let first = UUID(), second = UUID(), monday = await open("2026-12-21", "13:00")
        await monday.drafts.keep(first, mode: .label, note: "200 г", pictures: named(DebugPictures.label), in: monday)
        await monday.drafts.keep(second, mode: .log, note: nil, pictures: named([DebugPictures.plate]), in: monday)
        let tuesday = await open("2026-12-22", "09:00", store: monday.diaryDirectory)

        let model = ConversationModel()
        await model.open(draft: first, in: tuesday)
        await model.send(in: tuesday)
        let meal = try label(in: model).entry.composer.meal
        #expect(kyiv.localDate(of: meal.instant).iso == "2026-12-21" && meal.slot == .lunch)

        for (words, day, slot) in [("гречка 200 г", "2026-12-21", MealSlot.lunch), ("на сніданок гречка 200 г", "2026-12-22", .breakfast)] {
            let plate = ConversationModel()
            await plate.open(draft: second, in: tuesday)
            plate.text = words
            await plate.send(in: tuesday)
            let proposed = try #require(plate.turns.last?.reviews.first?.composer.meal)
            #expect(kyiv.localDate(of: proposed.instant).iso == day && proposed.slot == slot, "\(words)")
        }
    }

    /// The code was scanned before the photo, and the app promised that it would be enough next time.
    @Test func aScannedCodeStaysWithThePack() async throws {
        let app = await open("2026-12-21", "13:00"), model = ConversationModel()
        await model.look(up: "4820000000017", in: app)
        guard case .unknownBarcode? = model.turns.last?.reply else { throw Missing(what: "an unknown code") }
        await model.attach(DebugPictures.label, in: app)
        await model.send(in: app)
        let review = try label(in: model)
        review.regroup(asOne: true)
        #expect(review.products.map { $0.food?.barcode } == ["4820000000017"])

        // The next pack is another one.
        await model.attach([DebugPictures.hardLabel], in: app)
        await model.send(in: app)
        #expect(try label(in: model).products.allSatisfy { $0.food?.barcode == nil && $0.form?.barcode == nil })
    }

    /// Two dishes are few for a menu, but the person said that it is one.
    @Test func aShortMenuIsOneWhenThePersonSaysSo() async {
        let app = await open("2026-12-21", "13:00"), menu = "Скляна курка 350 г 239 ₴\nБорщ український 300 г 145 ₴"
        let model = ConversationModel(mode: .menu)
        model.text = menu
        await model.send(in: app)
        #expect(model.turns.last?.order?.session.dishes.count == 2)
    }

    private func named(_ pictures: [Data]) -> [(id: String, data: Data)] {
        pictures.enumerated().map { ("img-\($0.offset + 1)", $0.element) }
    }
}
