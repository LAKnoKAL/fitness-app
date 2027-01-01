import Foundation
import Testing
@testable import TrackerDomain

@Suite struct AssistantDraftTests {
    private typealias Fix = AssistantFixture

    private func newDraft(_ mode: AssistantMode = .log, note: String? = "риба") throws -> AssistantDraft {
        AssistantDraft(
            origin: .photo,
            content: .init(mode: mode, note: note, assets: [try #require(DraftAsset(id: "img-1", fileName: "a1.jpg"))]),
            createdAt: Fix.now
        )
    }

    private func provenance(_ id: UUID = UUID()) -> AnalysisProvenance {
        AnalysisProvenance(requestID: id, provider: .openAIResponses, model: "vision-test")
    }

    private let answer = DraftProposals(items: [
        DraftProposal(MealComponent(food: Sample.fish, quantity: EnteredQuantity(300, .gram))),
    ])
    private let ownWork = DraftProposal(MealComponent(food: Sample.milk, quantity: EnteredQuantity(250, .milliliter)))

    // MARK: Life of a draft

    /// The settings name an alias. What is stored is the model that answered, in a held answer as well.
    @Test func theModelThatAnsweredIsStored() throws {
        for isEdited in [false, true] {
            var draft = try newDraft()
            let asked = provenance()
            try draft.startAnalysis(asked)
            if isEdited { try draft.edit { $0.note = "риба 200 г" } }
            let answered = AnalysisProvenance(requestID: asked.requestID, provider: asked.provider, model: "vision-test-2027-01-04")
            draft.receive(answer, for: asked.requestID, from: answered)
            #expect((isEdited ? draft.comparison?.provenance : draft.provenance) == answered)
        }
        // Whatever claims to answer another request says nothing about this one.
        var draft = try newDraft()
        let asked = provenance()
        try draft.startAnalysis(asked)
        draft.receive(answer, for: asked.requestID, from: provenance())
        #expect(draft.provenance == asked)
    }

    @Test func answerFillsAnUntouchedDraft() throws {
        var draft = try newDraft()
        #expect(draft.status == .editing && draft.isOpen)
        let source = provenance()
        try draft.startAnalysis(source)
        #expect(draft.status == .analysing)
        // Text recognition finishing meanwhile is evidence, not an edit.
        try draft.attach(RecognizedImage(id: "img-1", text: "Ryba"))
        try draft.attach(RecognizedImage(id: "img-1", text: "Ryba po grecku"))
        #expect(draft.recognized.map(\.lines.count) == [1])
        #expect(draft.receive(answer, for: source.requestID) == .accepted)
        #expect(draft.status == .ready && draft.content.proposals == answer && draft.provenance == source)
        #expect(draft.receive(DraftProposals(), for: source.requestID) == .ignored, "Delivered twice")
        #expect(draft.content.proposals == answer)
        #expect(draft.entryOrigin == EntryOrigin(
            .cloudAnalysis, requestID: source.requestID, provider: "openAIResponses", model: "vision-test",
            extractionVersion: FoodExtraction.version
        ))
    }

    @Test func cancellingLeavesTheDraftAsItWas() throws {
        var draft = try newDraft()
        let before = draft.content
        let source = provenance()
        try draft.startAnalysis(source)
        draft.cancelAnalysis()
        #expect(draft.status == .editing && draft.content == before)
        #expect(draft.receive(answer, for: source.requestID) == .ignored, "Cancelled means cancelled")
        #expect(draft.content == before && draft.comparison == nil)
        try draft.edit { $0.note = "риба 200 г" }
        #expect(draft.content.note == "риба 200 г")
    }

    @Test(arguments: AnalysisFailure.Code.allCases) func failureLeavesTheDraftEditable(_ code: AnalysisFailure.Code) throws {
        var draft = try newDraft()
        let before = draft.content
        let source = provenance()
        try draft.startAnalysis(source)
        draft.failAnalysis(code, for: UUID())
        #expect(draft.status == .analysing, "A failure of another request changes nothing")
        draft.failAnalysis(code, for: source.requestID)
        #expect(draft.status == .failed(code) && draft.isOpen && draft.content == before)
        try draft.edit { $0.proposals.items.append(ownWork) }
        #expect(draft.status == .ready && draft.content.proposals.eaten.count == 1)
    }

    // MARK: Late answers

    /// The heart of it: work done after the request started is never replaced.
    @Test func lateAnswerNeverReplacesNewerEdits() throws {
        let edits: [@Sendable (inout AssistantDraft.Content) -> Void] = [
            { [ownWork] in $0.proposals.items.append(ownWork) },
            { $0.note = "ні, це була курка" },
            { $0.mode = .label },
            { $0.assets = [] },
        ]
        for edit in edits {
            for failsFirst in [false, true] {
                var draft = try newDraft()
                let source = provenance()
                try draft.startAnalysis(source)
                try draft.edit(edit)
                if failsFirst { draft.failAnalysis(.timeout, for: source.requestID) }
                let mine = draft.content
                #expect(draft.receive(answer, for: source.requestID) == .heldForComparison)
                #expect(draft.content == mine)
                #expect(draft.comparison?.proposals == answer && draft.provenance == nil)
                #expect(draft.status == (mine.proposals.items.isEmpty ? .editing : .ready))

                var kept = draft
                kept.dismissComparison()
                #expect(kept.content == mine && kept.comparison == nil)

                try draft.useComparison()
                #expect(draft.content.proposals == answer && draft.provenance == source && draft.comparison == nil)
                #expect(draft.content.note == mine.note, "Only the proposals are taken over")
            }
        }
    }

    @Test func workDoneBeforeAskingIsAlsoSafe() throws {
        var draft = try newDraft()
        try draft.edit { $0.proposals.items = [ownWork] }
        let source = provenance()
        try draft.startAnalysis(source)
        #expect(draft.receive(answer, for: source.requestID) == .heldForComparison)
        #expect(draft.content.proposals.items == [ownWork])
        // Taken over by choice, the answer is no longer the person's own work and may be refreshed.
        try draft.useComparison()
        let second = provenance()
        try draft.startAnalysis(second)
        #expect(draft.receive(DraftProposals(items: [ownWork]), for: second.requestID) == .accepted)
    }

    @Test func nothingToCompareChangesNothing() throws {
        var draft = try newDraft()
        let before = draft
        try draft.useComparison()
        draft.dismissComparison()
        #expect(draft == before)
    }

    /// Sample data must stay recognisable in the diary and must not look like a cloud answer.
    @Test func mockAnswersAreLabelledInTheMeal() throws {
        var draft = try newDraft()
        let source = AnalysisProvenance(requestID: UUID(), provider: .mock, model: "mock")
        try draft.startAnalysis(source)
        #expect(draft.receive(answer, for: source.requestID) == .accepted)
        #expect(draft.entryOrigin.kind == .photo && draft.entryOrigin.provider == "mock" && draft.entryOrigin.model == "mock")
    }

    @Test func onlyTheNewestRequestCounts() throws {
        var draft = try newDraft()
        let first = provenance(), second = provenance()
        try draft.startAnalysis(first)
        try draft.startAnalysis(second)
        #expect(draft.receive(DraftProposals(), for: first.requestID) == .ignored)
        #expect(draft.status == .analysing)
        draft.failAnalysis(.timeout, for: second.requestID)
        // The app gave up waiting, but nothing changed since, so the answer is still welcome.
        #expect(draft.receive(answer, for: second.requestID) == .accepted)
        #expect(draft.status == .ready)
    }

    @Test func editsThatChangeNothingAreNotEdits() throws {
        var draft = try newDraft()
        let source = provenance()
        try draft.startAnalysis(source)
        try draft.edit { $0.note = "риба" }
        #expect(draft.receive(answer, for: source.requestID) == .accepted)
    }

    @Test func closedDraftsStayClosed() throws {
        var draft = try newDraft()
        let source = provenance()
        try draft.startAnalysis(source)
        try draft.discard()
        #expect(draft.status == .discarded && !draft.isOpen)
        #expect(draft.receive(answer, for: source.requestID) == .ignored)
        let closed = draft
        draft.failAnalysis(.timeout, for: source.requestID)
        draft.cancelAnalysis()
        #expect(draft == closed)
        #expect(throws: AssistantDraftError.closed) { try draft.edit { $0.note = "x" } }
        #expect(throws: AssistantDraftError.closed) { try draft.startAnalysis(provenance()) }
        #expect(throws: AssistantDraftError.closed) { try draft.discard() }
        #expect(throws: AssistantDraftError.closed) { try draft.useComparison() }
        #expect(throws: AssistantDraftError.closed) { try draft.attach(RecognizedImage(id: "img-1", text: "x")) }
        #expect(throws: AssistantDraftError.closed) { try draft.rebase(.init(key: RecordKey(.meal, UUID()), revision: 1)) }
    }

    // MARK: Expiry and assets

    @Test func picturesAreTemporary() throws {
        var draft = try newDraft()
        #expect(draft.expiresAt == Fix.now.addingTimeInterval(AssistantDraft.lifetime))
        #expect(draft.needsAssets(at: Fix.now))
        #expect(draft.needsAssets(at: draft.expiresAt.addingTimeInterval(-1)))
        #expect(!draft.needsAssets(at: draft.expiresAt) && draft.isExpired(at: draft.expiresAt))
        try draft.discard()
        #expect(!draft.needsAssets(at: Fix.now))
    }

    @Test func assetNamesCannotLeaveTheirFolder() throws {
        for name in ["../secret", "a/b.jpg", "..", ".hidden", "", "a\\b", "a\0b", "/etc/passwd"] {
            #expect(DraftAsset(id: "img-1", fileName: name) == nil, "\(name)")
        }
        let good = try #require(DraftAsset(id: "img-1", fileName: "A1B2.jpg"))
        let coded = try JSONEncoder().encode(good)
        #expect(try JSONDecoder().decode(DraftAsset.self, from: coded) == good)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(DraftAsset.self, from: Data(#"{"id":"img-1","fileName":"../../diary.store"}"#.utf8))
        }
    }

    // MARK: Storage

    private func roundTrip(_ draft: AssistantDraft) throws -> AssistantDraft {
        try RecordCoding.decoder().decode(AssistantDraft.self, from: RecordCoding.encoder().encode(draft))
    }

    @Test func everyStateSurvivesStorage() throws {
        let plain = try newDraft()
        var states = [plain]
        func add(_ change: (inout AssistantDraft) throws -> Void) rethrows {
            var copy = plain
            try change(&copy)
            states.append(copy)
        }
        let source = provenance()
        try add { try $0.startAnalysis(source) }
        for code in AnalysisFailure.Code.allCases {
            try add {
                try $0.startAnalysis(source)
                $0.failAnalysis(code, for: source.requestID)
            }
        }
        try add {
            try $0.attach(RecognizedImage(id: "img-1", text: "Ryba\n500 g"))
            try $0.rebase(.init(key: RecordKey(.meal, UUID()), revision: 4))
            try $0.startAnalysis(source)
            $0.receive(try Fix.proposals([Fix.candidate()]), for: source.requestID)
        }
        try add {
            try $0.startAnalysis(source)
            try $0.edit { $0.note = "інше" }
            $0.receive(answer, for: source.requestID)
        }
        try add { try $0.discard() }
        try add {
            try $0.edit { ($0.laterWords, $0.day) = (["300 г", "вчора"], LocalDate(iso: "2026-12-20")) }
            var notes = AssistantDraft.OrderNotes()
            notes.declined = [DeclinedOption(name: "Сібас на грилі", said: "сібас")]
            (notes.size, notes.hoursToNextMeal, notes.proteinGoal) = (OrderSize.allCases.last, 4, 30)
            try $0.remember(notes)
        }
        for draft in states { #expect(try roundTrip(draft) == draft, "\(draft.status)") }

        // The rule about late answers holds across a relaunch.
        var waiting = try newDraft()
        try waiting.startAnalysis(source)
        var untouched = try roundTrip(waiting)
        #expect(untouched.receive(answer, for: source.requestID) == .accepted)
        try waiting.edit { $0.note = "інше" }
        var edited = try roundTrip(waiting)
        #expect(edited.receive(answer, for: source.requestID) == .heldForComparison)
    }

    /// Turning a dish down with a tap says nothing about the pictures, so the answer to them is still wanted.
    @Test func decisionsAboutAMenuAreNoEdit() throws {
        var draft = try newDraft()
        let source = provenance()
        try draft.startAnalysis(source)
        try draft.remember(AssistantDraft.OrderNotes())
        #expect(draft.receive(answer, for: source.requestID) == .accepted && draft.order != nil)
        try draft.discard()
        #expect(throws: AssistantDraftError.closed) { try draft.remember(AssistantDraft.OrderNotes()) }
    }

    /// Payloads from an older app version miss newer fields. The proposals in them count as the person's work.
    @Test func olderPayloadsStillOpen() throws {
        var draft = try newDraft()
        try draft.edit { $0.proposals = answer }
        var object = try #require(try JSONSerialization.jsonObject(with: RecordCoding.encoder().encode(draft)) as? [String: Any])
        for key in ["recognized", "baseRevisions", "provenance", "comparison", "order", "attempt", "editCount", "hasEditedProposals"] {
            object[key] = nil
        }
        var content = try #require(object["content"] as? [String: Any])
        for key in ["assets", "laterWords", "day"] { content[key] = nil }
        var proposals = try #require(content["proposals"] as? [String: Any])
        proposals["issues"] = nil
        proposals["remarks"] = nil
        var items = try #require(proposals["items"] as? [[String: Any]])
        for key in ["evidence", "assumptions", "labelWarnings"] { items[0][key] = nil }
        proposals["items"] = items
        content["proposals"] = proposals
        object["content"] = content
        object["addedInAFutureVersion"] = ["x": 1]

        var opened = try RecordCoding.decoder().decode(AssistantDraft.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(opened.content.proposals.eaten == answer.eaten && opened.content.assets.isEmpty)
        let source = provenance()
        try opened.startAnalysis(source)
        #expect(opened.receive(DraftProposals(), for: source.requestID) == .heldForComparison)

        content["proposals"] = nil
        object["content"] = content
        #expect(try RecordCoding.decoder().decode(AssistantDraft.self, from: JSONSerialization.data(withJSONObject: object))
            .content.proposals.items.isEmpty)
    }

    @Test func picturesAndConsentsAreNotInTheRecord() throws {
        let text = String(decoding: try RecordCoding.encoder().encode(try newDraft()), as: UTF8.self)
        #expect(text.contains("a1.jpg"))
        for word in ["consent", "retention", "base64", "data"] { #expect(!text.lowercased().contains(word)) }
    }

    @Test func draftsAreFoundByStatusAndByMeal() throws {
        let bench = Workbench(now: Fix.now)
        let mealID = UUID()
        var closed = try newDraft()
        try closed.discard()
        var transaction = DiaryTransaction(action: .saveDraft, isUserVisible: false)
        let open = AssistantDraft(origin: .shared, content: .init(mode: .correction, note: "молоко 0,2%"),
                                  baseRevisions: [.init(key: RecordKey(.meal, mealID), revision: 3)], createdAt: Fix.now)
        try transaction.create(open)
        try transaction.create(closed)
        try bench.engine.apply(transaction)
        #expect(try bench.engine.fetch(AssistantDraft.self, RecordQuery(statuses: AssistantDraft.openStatuses)).map(\.id) == [open.id])
        #expect(try bench.engine.fetch(AssistantDraft.self, RecordQuery(linkedTo: mealID)).map(\.id) == [open.id])
        #expect(open.expectedRevision(of: RecordKey(.meal, mealID)) == 3)
        #expect(open.expectedRevision(of: RecordKey(.batch, mealID)) == nil)
    }

    @Test func messagesBelongToTheirDraft() throws {
        let bench = Workbench(now: Fix.now)
        let draftID = UUID()
        let question = AssistantMessage(role: .assistant, text: "Скільки грамів?", draftID: draftID, createdAt: Fix.now)
        let answer = AssistantMessage(role: .person, text: "200 г", draftID: draftID, createdAt: Fix.now.addingTimeInterval(5))
        let other = AssistantMessage(role: .person, text: "Підбери обід", createdAt: Fix.now)
        var transaction = DiaryTransaction(action: .saveMessage, isUserVisible: false)
        for message in [question, answer, other] { try transaction.create(message) }
        try bench.engine.apply(transaction)
        let thread = try bench.engine.fetch(AssistantMessage.self, RecordQuery(group: draftID)).map(\.value)
            .sorted { $0.createdAt < $1.createdAt }
        #expect(thread == [question, answer])
        #expect(try bench.engine.fetch(AssistantMessage.self).count == 3)
    }
}
