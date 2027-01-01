import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// Plays the food server from memory. One host per test keeps parallel tests apart.
private final class StubServer: URLProtocol, @unchecked Sendable {
    /// `nil` never answers, so the request waits until somebody gives up.
    typealias Handler = @Sendable (_ method: String, _ path: String, _ earlier: Int) -> (status: Int, body: String)?

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    nonisolated(unsafe) private static var log: [String: [String]] = [:]

    static func install(_ handler: @escaping Handler) -> String {
        let host = UUID().uuidString.lowercased() + ".example"
        lock.withLock { handlers[host] = handler }
        return host
    }

    /// "GET /v1/capabilities" and so on, in order.
    static func requests(to host: String) -> [String] { lock.withLock { log[host] ?? [] } }

    static var transport: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let host = url.host(), let method = request.httpMethod else { return }
        let line = method + " " + url.path()
        let (handler, earlier) = Self.lock.withLock {
            let earlier = Self.log[host, default: []].count { $0 == line }
            Self.log[host, default: []].append(line)
            return (Self.handlers[host], earlier)
        }
        if line == "POST /v1/sessions" { return answer(200, #"{"token":"a.b","expires_in":900}"#, url) }
        if let reply = handler?(method, url.path(), earlier) { answer(reply.status, reply.body, url) }
    }

    private func answer(_ status: Int, _ body: String, _ url: URL) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Help from the person's own server: it comes back by itself, stops when it is told to, and leaves nothing behind.
@MainActor
@Suite struct CloudModelTests {
    nonisolated private static let ready = """
        {"food_drafts":{"available":true,"recipient":"OpenAI","model":"m-1","supports_images":true,"retention":{"days":30}},
        "foods":{"available":true},"products":{"available":true}}
        """
    nonisolated private static let broken = #"{"error":{"code":"provider_unavailable"}}"#

    private func open(in directory: URL? = nil) async -> AppModel {
        var configuration = LaunchConfiguration(
            storeDirectory: directory
                ?? URL.temporaryDirectory.appending(path: "cloud-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        )
        configuration.usesFakeServices = true
        configuration.serverTransport = StubServer.transport
        let app = AppModel(configuration: configuration)
        await app.open()
        return app
    }

    private func eventually(_ isTrue: () -> Bool) async -> Bool {
        for _ in 0..<200 where !isTrue() { try? await Task.sleep(for: .milliseconds(25)) }
        return isTrue()
    }

    private func preview(_ note: String, _ app: AppModel) throws -> OutboundPreview {
        let provider = try #require(app.cloud.provider)
        try app.cloud.set(try #require(CloudDisclosure(provider)), isAllowed: true, in: app)
        return OutboundPreview(request: try FoodAnalysisRequest(mode: .log, language: .ukrainian, note: note, inputs: []), provider: provider)
    }

    // MARK: Connection

    /// No VPN at breakfast. Later the app comes to the front again, still in memory.
    @Test func helpIsBackOnceTheServerAnswersAgain() async throws {
        let host = StubServer.install { _, _, earlier in earlier == 0 ? (502, Self.broken) : (200, Self.ready) }
        let app = await open()
        #expect(try await app.cloud.connect(to: host, code: "code") == nil)
        #expect(app.cloud.provider == nil && app.cloud.connection == .failed(tr("cloud.failure.providerFailure")))
        await app.becameActive()
        #expect(await eventually { app.cloud.connection == .ready })
        #expect(app.cloud.provider != nil)
        try app.cloud.disconnect()
    }

    @Test func aBrokenConnectionDoesNotTakeTheHelpAway() async throws {
        let host = StubServer.install { _, _, earlier in earlier == 0 ? (200, Self.ready) : (502, Self.broken) }
        let app = await open()
        _ = try await app.cloud.connect(to: host, code: "code")
        await app.cloud.refresh()
        #expect(app.cloud.connection == .failed(tr("cloud.failure.providerFailure")), "Nothing is sent in this state")
        #expect(app.cloud.provider != nil && app.cloud.search(.products, in: app) == .needsConsent)
        try app.cloud.disconnect()
        #expect(app.cloud.provider == nil)
    }

    /// Closing the sheet that asked says nothing about the server.
    @Test func aScreenThatClosesEarlyLeavesTheConnectionAlone() async throws {
        let host = StubServer.install { _, _, _ in (200, Self.ready) }
        let app = await open()
        _ = try await app.cloud.connect(to: host, code: "code")
        let sheet = Task { await app.cloud.refresh() }
        sheet.cancel()
        await sheet.value
        #expect(await eventually { app.cloud.connection == .ready })
        #expect(StubServer.requests(to: host).count { $0 == "GET /v1/capabilities" } == 2)
        try app.cloud.disconnect()
    }

    /// An alert started the app while the phone was locked, when the settings of the server cannot be read.
    @Test func settingsThatCouldNotBeReadAreReadLater() async throws {
        let host = StubServer.install { _, _, _ in (200, Self.ready) }
        let first = await open()
        _ = try await first.cloud.connect(to: host, code: "code")
        let file = first.diaryDirectory.appending(path: "Cloud/settings.json").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        let app = await open(in: first.diaryDirectory)
        #expect(app.cloud.address == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        await app.becameActive()
        #expect(app.cloud.address?.host() == host)
        #expect(await eventually { app.cloud.provider != nil })
        try app.cloud.disconnect()
    }

    /// "Видалити адресу, код і дозволи?" means the name of the server in old permissions too.
    @Test func disconnectingLeavesNoTraceOfTheServer() async throws {
        let host = StubServer.install { _, _, _ in (200, Self.ready) }
        let app = await open()
        _ = try await app.cloud.connect(to: host, code: "code")
        _ = try preview("каша", app)
        try app.cloud.disconnect()
        #expect(app.cloud.consents.history.isEmpty && app.cloud.address == nil && app.cloud.capabilities == nil)
        #expect(!FileManager.default.fileExists(atPath: app.diaryDirectory.appending(path: "Cloud").path(percentEncoded: false)))
    }

    // MARK: Analysis

    @Test func withdrawingThePermissionStopsWhatIsOnItsWay() async throws {
        let host = StubServer.install { method, path, _ in path == "/v1/capabilities" || method == "DELETE" ? (200, Self.ready) : nil }
        let app = await open(), draftID = UUID()
        _ = try await app.cloud.connect(to: host, code: "code")
        let preview = try preview("каша", app)
        let analysis = Task { await app.cloud.analyse(preview, for: draftID, in: app) }
        #expect(await eventually { StubServer.requests(to: host).contains("POST /v1/food-drafts") })
        try app.cloud.set(try #require(CloudDisclosure(preview.provider)), isAllowed: false, in: app)
        guard case .failed(let failure) = await analysis.value else { return #expect(Bool(false), "It went on") }
        #expect(failure.code == .cancelled)
        #expect(await eventually { StubServer.requests(to: host).contains("DELETE /v1/food-drafts/" + preview.request.wireID) })
        try app.cloud.disconnect()
    }

    /// While the answer is on its way, the person describes the food in words and sends that instead.
    @Test func aSecondQuestionReplacesTheFirstAndCanBeCancelled() async throws {
        let host = StubServer.install { method, path, _ in path == "/v1/capabilities" || method == "DELETE" ? (200, Self.ready) : nil }
        let app = await open(), draftID = UUID()
        _ = try await app.cloud.connect(to: host, code: "code")
        await app.drafts.keep(draftID, mode: .log, note: "каша", pictures: [], in: app)
        let earlier = try preview("каша", app), later = try preview("бабусин пиріг", app)
        let first = Task { await app.cloud.analyse(earlier, for: draftID, in: app) }
        #expect(await eventually { StubServer.requests(to: host).contains("POST /v1/food-drafts") })
        let second = Task { await app.cloud.analyse(later, for: draftID, in: app) }
        guard case .obsolete = await first.value else { return #expect(Bool(false), "Nobody waits for the first answer") }
        #expect(await eventually { StubServer.requests(to: host).count { $0 == "POST /v1/food-drafts" } == 2 })
        #expect(app.cloud.running[draftID] != nil)
        #expect(try await app.drafts.content(of: draftID, in: app)?.draft.status == .analysing)
        app.cloud.cancel(draftID)
        guard case .failed(let failure) = await second.value else { return #expect(Bool(false), "It went on") }
        #expect(failure.code == .cancelled && app.cloud.running[draftID] == nil)
        try app.cloud.disconnect()
    }
}
