import Foundation
import Testing
@testable import TrackerDomain

@Suite struct CloudConsentTests {
    private typealias Fix = AssistantFixture

    @Test func nothingIsAllowedUntilThePersonAgrees() {
        var consents = CloudConsents()
        #expect(!consents.allows(Fix.cloud) && !consents.allows(Fix.plan))
        #expect(consents.allows(.localOnly) && consents.allows(.mock), "Nothing leaves the phone")
        #expect(!consents.allows(.openAIResponsesNotConfigured), "Nobody can agree to an unnamed recipient")
        #expect(CloudDisclosure(.mock) == nil && CloudDisclosure(.openAIResponsesNotConfigured) == nil)

        consents = Fix.consents(Fix.cloud)
        #expect(consents.allows(Fix.cloud))
        #expect(!consents.allows(Fix.plan), "Each provider has its own consent")
        #expect(consents.current(.openAIResponses)?.grantedAt == Fix.now)

        consents.revoke(.openAIResponses, at: Fix.now.addingTimeInterval(60))
        #expect(!consents.allows(Fix.cloud))
        #expect(consents.history.map(\.revokedAt) == [Fix.now.addingTimeInterval(60)])
    }

    @Test func changedTermsNeedANewConsent() throws {
        let agreed = Fix.consents(Fix.cloud)
        func provider(_ host: String, _ days: Int?) -> ProviderDescriptor {
            .openAIResponses(host: host, model: "other-model", price: nil, retentionDays: days)
        }
        #expect(agreed.allows(provider("tracker.example", 30)), "Another model on the same terms is fine")
        #expect(!agreed.allows(provider("elsewhere.example", 30)))
        #expect(!agreed.allows(provider("tracker.example", 90)))
        #expect(!agreed.allows(provider("tracker.example", nil)))

        let current = try #require(CloudDisclosure(Fix.cloud))
        let older = CloudDisclosure(service: current.service, recipient: current.recipient, retentionDays: 30,
                                    textVersion: current.textVersion - 1)
        var consents = CloudConsents()
        consents.grant(older, at: Fix.now)
        #expect(!consents.allows(Fix.cloud), "They agreed to an older text")
        consents.grant(current, at: Fix.now.addingTimeInterval(1))
        consents.grant(current, at: Fix.now.addingTimeInterval(2))
        #expect(consents.allows(Fix.cloud))
        #expect(consents.history.count == 2, "Agreeing twice is one consent")
        #expect(consents.history[0].revokedAt != nil, "Only one consent per service is in force")
    }

    @Test func consentStaysOnTheDevice() throws {
        let consents = Fix.consents(Fix.cloud)
        #expect((consents as Any) is any DiaryRecord == false)
        #expect((consents.history[0] as Any) is any DiaryRecord == false)
        #expect(!RecordKind.allCases.contains { $0.rawValue.lowercased().contains("consent") })
        #expect(try JSONDecoder().decode(CloudConsents.self, from: JSONEncoder().encode(consents)) == consents)
    }
}

@Suite struct FoodAnalysisServiceTests {
    private typealias Fix = AssistantFixture

    static let providerErrors: [(InterpreterError, AnalysisFailure.Code)] = [
        (.notConfigured, .notConfigured), (.offline, .offline), (.unauthorized, .unauthorized),
        (.planScopeMissing, .planScopeMissing), (.refused, .refused), (.timeout, .timeout),
        (.rateLimited(retryAfterSeconds: 30), .rateLimited), (.malformed, .malformed), (.tooLarge, .tooLarge),
        (.cancelled, .cancelled), (.providerFailure, .providerFailure),
    ]

    private func code(_ outcome: AnalysisOutcome) -> AnalysisFailure.Code? {
        if case .failed(let failure) = outcome { failure.code } else { nil }
    }

    // MARK: Consent, S17

    /// Declining means the provider never hears about the label.
    @Test func declinedConsentNeverCallsTheProvider() async throws {
        let spy = Fix.spy()
        let service = FoodAnalysisService([spy])
        let preview = try OutboundPreview(request: Fix.request(.label), provider: Fix.cloud)
        var revoked = Fix.consents(Fix.cloud)
        revoked.revoke(.openAIResponses, at: Fix.now)
        for consents in [CloudConsents(), Fix.consents(Fix.plan), revoked] {
            #expect(await code(service.analyze(preview, consents: consents)) == .consentRequired)
        }
        #expect(await spy.requests.isEmpty)
        #expect(await code(service.analyze(preview, consents: Fix.consents(Fix.cloud))) == nil)
        #expect(await spy.requests == [preview.request], "Exactly what the preview held")
    }

    @Test func previewForAnotherRecipientIsNotSent() async throws {
        let spy = Fix.spy()
        let outdated = ProviderDescriptor.openAIResponses(host: "old.example", model: "vision-test", price: nil)
        let outcome = try await FoodAnalysisService([spy]).analyze(
            OutboundPreview(request: Fix.request(), provider: outdated), consents: Fix.consents(outdated, Fix.cloud)
        )
        #expect(code(outcome) == .notConfigured)
        #expect(await spy.requests.isEmpty)
    }

    // MARK: Providers

    /// The name in the settings can stand for a newer model tomorrow. An entry names the one that answered.
    @Test func theModelThatReallyAnsweredIsKept() async throws {
        struct Named: FoodInterpreting {
            let descriptor = Fix.cloud
            let model: String?

            func interpret(_ request: FoodAnalysisRequest) async throws -> InterpretedAnswer {
                InterpretedAnswer(Fix.draft([Fix.candidate()], mode: .log, id: request.wireID).json, model: model, extractionVersion: model.map { $0 + "-rules" })
            }
        }
        let preview = try OutboundPreview(request: Fix.request(), provider: Fix.cloud)
        for (model, expected) in [("vision-test-2027-01-04", "vision-test-2027-01-04"), (nil, Fix.cloud.model)] {
            let outcome = await FoodAnalysisService([Named(model: model)]).analyze(preview, consents: Fix.consents(Fix.cloud))
            guard case .answered(_, let provenance) = outcome else {
                Issue.record("\(outcome)")
                return
            }
            #expect(provenance.model == expected && provenance.requestID == preview.request.id && provenance.provider == Fix.cloud.kind)
            #expect(provenance.extractionVersion == (model.map { $0 + "-rules" } ?? Fix.cloud.extractionVersion))
        }
    }

    @Test func planIsListedButNotEligible() async throws {
        let service = FoodAnalysisService([])
        #expect(service.providers.map(\.kind) == [.localOnly, .chatGPTPlan, .openAIResponses])
        #expect(service.providers[1].availability == .unavailable(.notEligible))
        #expect(service.providers[2].availability == .unavailable(.notConfigured))
        #expect(FoodAnalysisService([MockInterpreter()]).providers.map(\.kind) == [.localOnly, .mock, .chatGPTPlan, .openAIResponses])
        let request = try Fix.request()
        for (provider, expected) in [(ProviderDescriptor.chatGPTPlan, AnalysisFailure.Code.notEligible),
                                     (.openAIResponsesNotConfigured, .notConfigured), (.localOnly, .notConfigured)] {
            let outcome = await service.analyze(OutboundPreview(request: request, provider: provider), consents: Fix.consents(provider))
            #expect(code(outcome) == expected)
        }
    }

    @Test func textOnlyModelNeverGetsAPicture() async throws {
        let blind = ProviderDescriptor.openAIResponses(host: "tracker.example", model: "text-only", price: nil, capabilities: [.text])
        let spy = Fix.spy(blind)
        let image = try #require(JPEGImage(SyntheticJPEG.file()))
        let request = try FoodAnalysisRequest(
            mode: .log, language: .english, note: nil, inputs: [.init(id: "img-1", content: .picture(image))]
        )
        let outcome = await FoodAnalysisService([spy]).analyze(
            OutboundPreview(request: request, provider: blind), consents: Fix.consents(blind)
        )
        #expect(code(outcome) == .unsupportedInput)
        #expect(await spy.requests.isEmpty)
    }

    // MARK: Failures, S15

    /// One provider fails, a second one is ready, paid for and allowed. It must stay untouched.
    @Test(arguments: providerErrors.indices) func failureNeverSwitchesProvider(_ index: Int) async throws {
        let (error, expected) = Self.providerErrors[index]
        for (first, second) in [(Fix.plan, Fix.cloud), (Fix.cloud, Fix.plan)] {
            let failing = Fix.Spy(first) { _ in throw error }
            let other = Fix.spy(second)
            let service = FoodAnalysisService([failing, other, MockInterpreter()])
            let outcome = try await service.analyze(
                OutboundPreview(request: Fix.request(), provider: first), consents: Fix.consents(first, second)
            )
            #expect(code(outcome) == expected)
            if case .rateLimited = error, case .failed(let failure) = outcome { #expect(failure.retryAfterSeconds == 30) }
            #expect(await failing.requests.count == 1, "No silent retry")
            #expect(await other.requests.isEmpty, "No silent switch")
        }
    }

    @Test func unexpectedErrorsAreStillFailures() async throws {
        struct Surprise: Error {}
        let spy = Fix.Spy(Fix.cloud) { _ in throw Surprise() }
        let outcome = try await FoodAnalysisService([spy]).analyze(
            OutboundPreview(request: Fix.request(), provider: Fix.cloud), consents: Fix.consents(Fix.cloud)
        )
        #expect(code(outcome) == .providerFailure)
    }

    @Test func unusableAnswersAreDiscarded() async throws {
        let good = String(decoding: Fix.draft().json, as: UTF8.self)
        let answers: [(String, AnalysisFailure.Code)] = [
            ("", .malformed), ("<html>502</html>", .malformed), (String(good.dropLast(20)), .malformed), (good + good, .malformed),
            (good.replacingOccurrences(of: "\"warnings\"", with: "\"log_now\":true,\"warnings\""), .malformed),
            (good, .invalidAnswer),  // somebody else's request
            (String(repeating: " ", count: FoodAnalysisService.maxAnswerBytes + 1), .tooLarge),
        ]
        for (answer, expected) in answers {
            let spy = Fix.Spy(Fix.cloud) { _ in Data(answer.utf8) }
            let outcome = try await FoodAnalysisService([spy]).analyze(
                OutboundPreview(request: Fix.request(), provider: Fix.cloud), consents: Fix.consents(Fix.cloud)
            )
            #expect(code(outcome) == expected, "\(answer.prefix(40))")
        }
        for (mode, expected) in [(FoodDraft.Mode.outOfScope, AnalysisFailure.Code.outOfScope), (.log, .nothingFound)] {
            let outcome = try await FoodAnalysisService([Fix.spy(mode: mode, finding: [])]).analyze(
                OutboundPreview(request: Fix.request(), provider: Fix.cloud), consents: Fix.consents(Fix.cloud)
            )
            #expect(code(outcome) == expected)
        }
    }

    @Test func cancellationWinsOverALateAnswer() async throws {
        let stubborn = Fix.Spy(Fix.cloud) { request in
            // Ignores the cancellation and answers anyway.
            while !Task.isCancelled { await Task.yield() }
            return Fix.draft(id: request.wireID).json
        }
        let preview = try OutboundPreview(request: Fix.request(), provider: Fix.cloud)
        let task = Task { await FoodAnalysisService([stubborn]).analyze(preview, consents: Fix.consents(Fix.cloud)) }
        while await stubborn.requests.isEmpty { await Task.yield() }
        task.cancel()
        #expect(await code(task.value) == .cancelled)
    }

    // MARK: What leaves the phone

    /// The request is made from a draft that knows about a meal, next to a diary with weight and goals.
    @Test func diaryNeverReachesTheProvider() async throws {
        let bench = Workbench()
        let secret = MealComponent(food: Sample.food("Секретний сніданок", [777, 1, 2, 3]), quantity: EnteredQuantity(100, .gram))
        let meal = Sample.meal([secret], at: at("2026-12-21", "09:00"))
        try bench.commit(try bench.editor.add(meal, as: .consumed))
        let draft = AssistantDraft(
            origin: .photo, content: .init(mode: .correction, note: "молоко було 0,2%",
                                           proposals: DraftProposals(items: [DraftProposal(meal.components[0])])),
            baseRevisions: [.init(key: meal.key, revision: 1)], createdAt: Fix.now
        )
        let spy = Fix.spy()
        let request = try FoodAnalysisRequest(
            mode: draft.content.mode, language: .ukrainian, note: draft.content.note,
            inputs: [.init(RecognizedImage(id: "img-1", text: "Mleko bez laktozy 0,2%"))]
        )
        let preview = OutboundPreview(request: request, provider: Fix.cloud)
        _ = await FoodAnalysisService([spy]).analyze(preview, consents: Fix.consents(Fix.cloud))
        let sent = try JSONEncoder().encode(#require(await spy.requests.first))
        let text = String(decoding: sent, as: UTF8.self)
        for secret in ["Секретний", "777", meal.id.uuidString, meal.id.uuidString.lowercased(), draft.id.uuidString.lowercased()] {
            #expect(!text.contains(secret))
        }
        #expect(text.contains("Mleko bez laktozy"))
    }
}

@Suite struct ConsentedFoodLookupTests {
    private typealias Fix = AssistantFixture

    private actor Catalogue: FoodLookup {
        nonisolated let recipient = ProviderDescriptor.Recipient(organization: "USDA, Open Food Facts", host: "tracker.example")
        nonisolated let retentionDays: Int? = nil
        private(set) var asked: [String] = []

        func searchGeneric(_ text: String, language: AppLanguage, limit: Int) async throws -> [FoodSnapshot] {
            asked.append(text)
            return [Sample.fish]
        }

        func details(id: String) async throws -> FoodSnapshot? {
            asked.append(id)
            return Sample.fish
        }

        func product(barcode: String, market: String) async throws -> FoodSnapshot? {
            asked.append(barcode)
            return Sample.milk
        }
    }

    @Test func lookupIsSilentWithoutConsent() async throws {
        let catalogue = Catalogue()
        let closed = ConsentedFoodLookup(catalogue, consents: Fix.consents(Fix.cloud))
        await #expect(throws: FoodLookupError.consentRequired) { try await closed.searchGeneric("рис", language: .ukrainian, limit: 5) }
        await #expect(throws: FoodLookupError.consentRequired) { try await closed.product(barcode: "4820000000017", market: "UA") }
        await #expect(throws: FoodLookupError.consentRequired) { try await closed.details(id: "169704") }
        #expect(await catalogue.asked.isEmpty)

        var consents = CloudConsents()
        consents.grant(CloudDisclosure(catalogue), at: Fix.now)
        let open = ConsentedFoodLookup(catalogue, consents: consents)
        #expect(try await open.searchGeneric(" рис ", language: .ukrainian, limit: 5) == [Sample.fish])
        #expect(try await open.product(barcode: "4820000000017", market: "UA") == Sample.milk)
        #expect(try await open.searchGeneric("  ", language: .ukrainian, limit: 5).isEmpty)
        // A QR code on a ticket is not a product, so it goes nowhere.
        #expect(try await open.product(barcode: "https://ticket.example/Olena", market: "UA") == nil)
        #expect(try await open.details(id: "169704") == Sample.fish)
        for id in ["", "1234567890", "rice", "../v1/sessions"] { #expect(try await open.details(id: id) == nil, "\(id)") }
        #expect(await catalogue.asked == ["рис", "4820000000017", "169704"])
    }

    @Test func onlyProductCodesAreLookedUp() {
        for code in ["4006381333931", "5901234123457", "96385074", "036000291452", "10614141000415"] {
            #expect(PackageBarcode.normalized(code) != nil, "\(code)")
        }
        for code in ["4006381333932", "https://ticket.example/Olena", "", "123", "40063813339310", "٤٠٠٦٣٨١٣٣٣٩٣١"] {
            #expect(PackageBarcode.normalized(code) == nil, "\(code)")
        }
    }
}
