import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// photos-23: a scanned code belongs to the pack in the next photo. On any other pack it would show the wrong values with
/// every later scan.
@MainActor
@Suite(.serialized) struct ScannedCodeTests {
    private struct Clock: TimeSource { let now: Date }

    private let code = "4820000000017"

    private func open() async -> AppModel {
        var configuration = LaunchConfiguration(
            storeDirectory: .temporaryDirectory.appending(path: "app-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        )
        configuration.clock = Clock(now: ReportingCalendar(zoneID: "Europe/Kyiv").instant(on: LocalDate(iso: "2026-12-21")!, at: .noon))
        configuration.usesFakeServices = true
        let app = AppModel(configuration: configuration)
        await app.open()
        return app
    }

    private func say(_ texts: String..., to model: ConversationModel, in app: AppModel) async {
        for text in texts {
            model.text = text
            await model.send(in: app)
        }
    }

    /// Codes on the label that is photographed next, whose own bars cannot be seen.
    private func codesOfTheNextLabel(_ model: ConversationModel, in app: AppModel) async throws -> [String?] {
        await model.attach([DebugPictures.hardLabel], in: app)
        await model.send(in: app)
        guard case .label(let review) = model.turns.last?.reply else {
            Issue.record("The photo is read as a label")
            return []
        }
        return review.products.map { $0.food?.barcode }
    }

    @Test func theNextPhotoHasTheCode() async throws {
        let app = await open(), model = ConversationModel()
        await model.look(up: code, in: app)
        #expect(try await codesOfTheNextLabel(model, in: app) == [code])
        #expect(try await codesOfTheNextLabel(model, in: app) == [nil], "And only the next one")
    }

    @Test func somethingElseWasLoggedInBetween() async throws {
        let app = await open(), model = ConversationModel()
        await model.look(up: code, in: app)
        await say("рис 50 г", "так", to: model, in: app)
        #expect(try await codesOfTheNextLabel(model, in: app) == [nil])
    }

    /// The server did not answer at first, or the product came into the library in the meantime.
    @Test func aCodeThatWasFoundAfterAllIsUsedUp() async throws {
        let app = await open(), model = ConversationModel(), code = code
        await model.look(up: code, in: app)
        let yogurt = FoodSnapshot(
            name: "Йогурт", barcode: code, nutrients: NutrientVector(energy: 60, protein: 3, fat: 2, carbohydrate: 10)
        )
        if let transaction = try await app.load({ store in
            try DiaryEditor(reader: store, calendar: ReportingCalendar(zoneID: "Europe/Kyiv"), clock: FixedTimeSource(.now))
                .keep([yogurt], operationID: UUID())
        }) { _ = try await app.apply(transaction) }
        await model.lookAgain(try #require(model.turns.last), code, in: app)
        guard case .entries = model.turns.last?.reply else {
            Issue.record("The product is in the library")
            return
        }
        #expect(try await codesOfTheNextLabel(model, in: app) == [nil])
    }
}
