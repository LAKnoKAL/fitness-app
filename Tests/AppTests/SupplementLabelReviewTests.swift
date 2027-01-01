import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// The label scan under "Add" reads food. Capsules and tablets go on to Pills, where their vitamins count once.
@MainActor
@Suite struct SupplementLabelReviewTests {
    private let supplement = "Мультивітаміни\nСклад на 2 капсули\nВітамін D 25 мкг (1000 МО)\nЦинк 10 мг"
    private let milk = "Молоко\nПоживна цінність на 100 мл\nЕнергія 52 ккал\nБілки 3 г\nЖири 2,5 г\nВуглеводи 4,7 г\nКальцій 120 мг"

    private func newApp() -> AppModel {
        var configuration = LaunchConfiguration(
            storeDirectory: URL.temporaryDirectory.appending(path: "label-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        )
        configuration.usesFakeServices = true
        return AppModel(configuration: configuration)
    }

    private func review(_ texts: String...) -> LabelReview {
        let app = newApp()
        return LabelReview(
            texts.enumerated().map { RecognizedImage(id: "img-\($0.offset + 1)", text: $0.element) }, meal: app.blankMeal(),
            message: ConversationMessage(text: "", mode: .label), draftID: nil, today: app.today, market: "UA"
        )
    }

    /// pills-3 and photos-40
    @Test func aLabelForCapsulesBecomesADraftInPillsAndNoFood() throws {
        let review = review(supplement)
        let product = try #require(review.products.first), draft = try #require(product.supplement)
        #expect(review.isReadable && review.isSupplement && !review.hasComposition)
        #expect(product.food == nil && product.questions.isEmpty && review.entry.composer.meal.components.isEmpty, "Nothing can be saved as eaten")
        #expect(draft.category == .supplement && draft.name == "Мультивітаміни" && draft.form == .capsule && draft.unit == .capsule)
        #expect(draft.panel?.servingUnits == 2 && draft.panel?.lines.map(\.nutrient) == [.vitaminD, .zinc])
        #expect(draft.isNew && draft.directions.isEmpty && draft.strength == nil && !draft.tracksStock, "Only what the label says is filled in")
    }

    /// Where "Склад" stands alone above the table, the food reader finds nothing at all.
    @Test func aTableThatFoodRulesMissStillLeadsToPills() {
        #expect(review("Склад\nВміст в 1 таблетці\nВітамін C 80 мг\nЦинк 10 мг").products.first?.supplement != nil)
    }

    @Test func foodStaysFood() {
        let review = review(milk)
        #expect(review.hasComposition && !review.isSupplement && review.products.first?.supplement == nil)
        #expect(review.entry.composer.meal.components.count == 1)
    }

    /// A front without a table belongs to the bottle and is nothing to ask about.
    @Test func theFrontOfTheBottleIsNoFoodEither() {
        let review = review("Комплекс для волосся\nHarmonia Forte", supplement)
        #expect(review.isSupplement && !review.hasComposition && review.products.count { $0.supplement != nil } == 1)
    }

    /// A bottle and a carton in one message: the carton is logged as usual, and the bottle waits next to it.
    @Test func foodNextToASupplementIsStillLogged() {
        let review = review(milk, supplement)
        #expect(review.products.map { $0.supplement == nil } == [true, false])
        #expect(review.hasComposition && !review.isSupplement && review.entry.composer.meal.components.count == 1)
    }

    /// The whole way of a label that was pasted as text. The words about it are not dropped in silence.
    @Test func theConversationLeadsToPillsInsteadOfAMeal() async throws {
        let app = newApp()
        await app.open()
        let model = ConversationModel(mode: .label)
        model.text = supplement
        await model.send(in: app)
        guard case .label(let review) = try #require(model.turns.last?.reply) else {
            Issue.record("The label was not read as one")
            return
        }
        #expect(review.isSupplement && review.correction == nil && model.turns.last?.openReviews.isEmpty == true)
        #expect(!model.hasUnsavedReview)
    }
}
