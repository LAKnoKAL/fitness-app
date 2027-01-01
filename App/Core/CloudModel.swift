import Foundation
import Observation
import TrackerAdapters
import TrackerDomain
import TrackerStore

/// Optional help from the person's own food server. It stays off until there is an address, a pairing code and a
/// separate yes for each kind of data. The diary works the same without it.
@Observable
final class CloudModel: DiaryService {
    enum Connection: Equatable {
        case none
        case checking
        case ready
        case failed(String)
    }

    enum Answer {
        /// `isHeld` when the draft was changed after it was sent. The person's version stays until they ask for the answer.
        case proposals(DraftProposals, AnalysisProvenance, isHeld: Bool)
        /// The entry was saved meanwhile, or somebody asked again. Nobody waits for this answer any more.
        case obsolete
        case failed(AnalysisFailure)
    }

    /// Not part of the diary: agreeing on this phone says nothing about another one, so no export carries it.
    private struct Settings: Codable {
        var address: URL?
        var consents = CloudConsents()
    }

    private(set) var connection = Connection.none
    /// What the server said when it last answered. A check that fails later leaves it, so one broken connection does not
    /// take the help away. No picture goes out on it alone: `OutboundSheet` asks the server again first.
    private(set) var capabilities: FoodServerReply.Capabilities?
    private(set) var address: URL?
    private(set) var consents = CloudConsents()
    private(set) var running: [UUID: Task<Answer, Never>] = [:]
    private var client: FoodServerClient?
    private var check: Task<Void, Never>?
    private let transport: URLSessionConfiguration
    #if DEBUG
    private var isPretending = false
    #endif
    private var directory: URL?
    private var secrets = KeychainStore(service: "food-server")
    private nonisolated static let pairingCode = "pairing-code"

    init(transport: URLSessionConfiguration = .ephemeral) { self.transport = transport }

    // MARK: Service

    func start(in app: AppModel) async {
        directory = app.diaryDirectory.appending(path: "Cloud", directoryHint: .isDirectory)
        // Tests run side by side, and each has its own server.
        if app.usesFakeServices { secrets = KeychainStore(service: "food-server-" + app.diaryDirectory.lastPathComponent) }
        checkAgain()
    }

    func becameActive(in app: AppModel) async { checkAgain() }

    /// For whoever comes back to the app or opens a screen that needs the server: asks again unless it has answered.
    /// Nobody waits for it.
    func checkAgain() {
        load()
        if client != nil, connection != .ready { Task { await refresh() } }
    }

    func erase() async throws { try disconnect() }

    private var file: URL? { directory?.appending(path: "settings.json", directoryHint: .notDirectory) }

    /// An alert can start the app while the phone is locked, when this file cannot be read. It is tried again later.
    private func load() {
        guard address == nil, let file, let data = try? Data(contentsOf: file),
              let settings = try? JSONDecoder().decode(Settings.self, from: data) else { return }
        address = settings.address
        consents = settings.consents
        connect()
    }

    private func save() throws {
        guard let directory, let file else { return }
        try ProtectedDirectory.prepare(directory, protection: .complete)
        try ProtectedDirectory.write(try JSONEncoder().encode(Settings(address: address, consents: consents)), to: file, protection: .complete)
    }

    // MARK: Connection

    /// Who would analyse a picture. `nil` until a server has answered, or when it has no analysis.
    var provider: ProviderDescriptor? { capabilities?.analysis }
    /// Every choice there is, with the reason when one cannot be used.
    var providers: [ProviderDescriptor] { service.providers }

    private var service: FoodAnalysisService {
        guard let client, let capabilities, let provider else { return FoodAnalysisService([]) }
        return FoodAnalysisService([ServerFoodInterpreter(client, descriptor: provider, limits: capabilities.limits)])
    }

    enum Obstacle { case wrongAddress, codeMissing }

    /// `nil` once the address is stored, whatever the server then answers. Only HTTPS or this very device will do.
    func connect(to text: String, code: String) async throws -> Obstacle? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed.contains("://") ? trimmed : "https://" + trimmed), FoodServerClient.isAllowed(url) else {
            return .wrongAddress
        }
        // The code of one server is a secret that another server must not get.
        if url != address, code.isEmpty { return .codeMissing }
        if !code.isEmpty { try secrets.set(code, for: Self.pairingCode) }
        if url != address {
            // Another server is another recipient.
            stopAnalyses()
            for service in CloudService.allCases { consents.revoke(service, at: .now) }
            capabilities = nil
        }
        address = url
        try save()
        connect()
        await refresh()
        return nil
    }

    /// Forgets the server and everything that was agreed for it.
    func disconnect() throws {
        stopAnalyses()
        check?.cancel()
        address = nil
        client = nil
        capabilities = nil
        consents = CloudConsents()
        connection = .none
        // One of them failing is no reason to keep the other.
        let file = Result { if let directory { try ProtectedDirectory.remove(directory) } }
        try secrets.removeAll()
        try file.get()
    }

    private func connect() {
        let secrets = secrets
        client = address.flatMap { FoodServerClient(address: $0, configuration: transport) { try secrets.value(for: Self.pairingCode) } }
    }

    /// Asks the server what it can do and what it costs now. Only the newest question counts, and closing the screen that
    /// asked does not stop it: that says nothing about the server.
    func refresh() async {
        #if DEBUG
        if isPretending { return }
        #endif
        guard let client else { return }
        check?.cancel()
        connection = .checking
        let question = Task {
            let answer: Connection
            do {
                let found = try await client.capabilities()
                // Meanwhile the person may have disconnected or named another server.
                guard !Task.isCancelled else { return }
                capabilities = found
                answer = .ready
            } catch let failure as FoodServerClient.Failure {
                answer = .failed(Self.text(for: failure))
            } catch {
                answer = .failed(UserMessage.text(for: error))
            }
            if !Task.isCancelled { connection = answer }
        }
        check = question
        await question.value
    }

    private static func text(for failure: FoodServerClient.Failure) -> String {
        switch failure {
        case .notConfigured: tr("cloud.failure.notConfigured")
        case .offline: tr("cloud.failure.offline")
        case .timeout: tr("cloud.failure.timeout")
        case .cancelled: tr("cloud.failure.cancelled")
        case .malformed: tr("cloud.failure.malformed")
        case .unauthorized: tr("cloud.failure.unauthorized")
        case .refused: tr("cloud.failure.providerFailure")
        }
    }

    // MARK: Consent

    func allows(_ disclosure: CloudDisclosure) -> Bool { consents.allows(disclosure) }

    func set(_ disclosure: CloudDisclosure, isAllowed: Bool, in app: AppModel) throws {
        if isAllowed {
            consents.grant(disclosure, at: app.clock.now)
        } else {
            consents.revoke(disclosure.service, at: app.clock.now)
            // What is on its way was sent with the permission that is gone now.
            if disclosure.service != .foodLookup { stopAnalyses() }
        }
        try save()
    }

    // MARK: Analysis

    /// Sends what the preview showed, once, and keeps the answer with the draft, also when the conversation closes meanwhile.
    func analyse(_ preview: OutboundPreview, for draftID: UUID, in app: AppModel) async -> Answer {
        let service = service, consents = consents, requestID = preview.request.id
        let earlier = running[draftID]
        earlier?.cancel()
        let task = Task { () -> Answer in
            // Asked anew, with other words. The end of the first question must not undo the start of this one.
            _ = await earlier?.value
            await app.drafts.change(draftID, in: app) { try $0.startAnalysis(preview.provenance) }
            switch await service.analyze(preview, consents: consents) {
            case .answered(let answer, let provenance):
                let proposals = DraftMapper.proposals(from: answer)
                await app.drafts.change(draftID, in: app) { $0.receive(proposals, for: requestID, from: provenance) }
                let draft = try? await app.load { try $0.find(AssistantDraft.self, draftID)?.value }
                let isHeld = draft?.comparison?.provenance.requestID == requestID
                guard isHeld || draft?.isOpen == true && draft?.provenance?.requestID == requestID else { return .obsolete }
                return .proposals(proposals, provenance, isHeld: isHeld)
            case .failed(let failure):
                await app.drafts.change(draftID, in: app) { draft in
                    if failure.code == .cancelled { draft.cancelAnalysis() } else { draft.failAnalysis(failure.code, for: requestID) }
                }
                return .failed(failure)
            }
        }
        running[draftID] = task
        let answer = await task.value
        guard running[draftID] == task else { return .obsolete }
        running[draftID] = nil
        // What was spent today changed.
        Task { await refresh() }
        return answer
    }

    /// Also tells the server, which stops the call to the provider.
    func cancel(_ draftID: UUID) { running[draftID]?.cancel() }

    private func stopAnalyses() { for task in running.values { task.cancel() } }

    // MARK: Lookup

    /// Food names and barcodes only. `nil` while the server offers neither.
    func lookup(in app: AppModel) -> ServerFoodLookup? {
        guard let client, let capabilities, capabilities.hasGenericFoods || capabilities.hasProducts else { return nil }
        let today = app.today
        return ServerFoodLookup(client, language: app.preferences.language) { today }
    }

    enum Catalogue { case genericFoods, products }
    enum Search: Equatable { case unavailable, needsConsent, allowed }

    func search(_ catalogue: Catalogue, in app: AppModel) -> Search {
        let isThere = catalogue == .products ? capabilities?.hasProducts : capabilities?.hasGenericFoods
        guard isThere == true, let lookup = lookup(in: app) else { return .unavailable }
        return allows(CloudDisclosure(lookup)) ? .allowed : .needsConsent
    }

    /// `nil` when the server knows no such product, or may not be asked.
    func product(_ barcode: String, in app: AppModel) async throws -> FoodSnapshot? {
        guard search(.products, in: app) == .allowed, let lookup = lookup(in: app) else { return nil }
        return try await ConsentedFoodLookup(lookup, consents: consents).product(barcode: barcode, market: app.preferences.market)
    }

    func foods(_ name: String, in app: AppModel) async throws -> [FoodSnapshot] {
        guard search(.genericFoods, in: app) == .allowed, let lookup = lookup(in: app) else { return [] }
        return try await ConsentedFoodLookup(lookup, consents: consents)
            .searchGeneric(name, language: app.preferences.language, limit: 20)
    }

    /// The whole record behind a search result, or the result itself when it cannot be had.
    func details(of food: FoodSnapshot, in app: AppModel) async -> FoodSnapshot {
        guard let id = food.source.identifier, let lookup = lookup(in: app) else { return food }
        return (try? await ConsentedFoodLookup(lookup, consents: consents).details(id: id)) ?? food
    }
}

#if DEBUG
extension CloudModel {
    /// Shows what a connected server looks like, without one. Nothing can be sent.
    func pretendConnected() {
        let answer = """
            {"food_drafts":{"available":true,"is_sample_data":false,"model":"gpt-6-luna","recipient":"OpenAI","supports_images":true,
            "retention":{"days":30},"spending":{"used_today_usd":0.004,"daily_limit_usd":0.5},
            "price":{"input_per_million_tokens":0.1,"output_per_million_tokens":0.5,"currency":"USD","checked_on":"2026-12-27",
            "at_most":{"request_usd":"0.008365","picture_usd":"0.000306","text_usd":"0.000007","thousand_characters_usd":"0.000050"}}},
            "foods":{"available":true},"products":{"available":true}}
            """
        capabilities = FoodServerReply.capabilities(in: Data(answer.utf8), host: "food.example.com")
        connection = .ready
        address = URL(string: "https://food.example.com")
        isPretending = true
    }
}
#endif
