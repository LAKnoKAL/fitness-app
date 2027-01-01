import Foundation
import Testing
import TrackerDomain
@testable import TrackerAdapters

/// Answers requests from memory and remembers what was sent. One host per test keeps parallel tests apart.
final class StubServer: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Data) -> (status: Int, headers: [String: String], body: String)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    nonisolated(unsafe) private static var log: [String: [(request: URLRequest, body: Data)]] = [:]

    static func install(_ handler: @escaping Handler) -> URL {
        let host = UUID().uuidString.lowercased() + ".example"
        lock.withLock { handlers[host] = handler }
        return URL(string: "https://" + host)!
    }

    static func requests(to address: URL) -> [(request: URLRequest, body: Data)] {
        lock.withLock { log[address.host() ?? ""] ?? [] }
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host() ?? ""
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        let handler = Self.lock.withLock { () -> Handler? in
            Self.log[host, default: []].append((request, body))
            return Self.handlers[host]
        }
        guard let handler, let url = request.url else {
            return client!.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
        }
        let answer = handler(request, body)
        let response = HTTPURLResponse(
            url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers
        )!
        if answer.status == 302, let target = answer.headers["Location"].flatMap(URL.init(string:)) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        return data
    }
}

@Suite struct FoodServerClientTests {
    private static let session = #"{"token":"first.token","token_type":"Bearer","expires_in":900}"#

    private func client(_ address: URL, code: String? = "code") throws -> FoodServerClient {
        try #require(FoodServerClient(address: address, configuration: StubServer.configuration) { code })
    }

    /// The server goes on when a connection just breaks, so stopping needs a request of its own.
    @Test func cancellingAnAnalysisTellsTheServer() async throws {
        let address = StubServer.install { request, _ in
            if request.url?.path == "/v1/sessions" { return (200, [:], Self.session) }
            if request.httpMethod == "POST" { Thread.sleep(forTimeInterval: 0.3) }
            return (200, [:], #"{"cancelled":true}"#)
        }
        let client = try client(address), request = try analysis()
        let provider = provider
        let work = Task { try await ServerFoodInterpreter(client, descriptor: provider).interpret(request) }
        while StubServer.requests(to: address).allSatisfy({ $0.request.url?.path != "/v1/food-drafts" }) { try await Task.sleep(for: .milliseconds(10)) }
        work.cancel()
        await #expect(throws: InterpreterError.self) { try await work.value }
        for _ in 0..<200 where !StubServer.requests(to: address).contains(where: { $0.request.httpMethod == "DELETE" }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(StubServer.requests(to: address).last { $0.request.httpMethod == "DELETE" }?.request.url?.path == "/v1/food-drafts/" + request.wireID)
    }

    private func analysis() throws -> FoodAnalysisRequest {
        try FoodAnalysisRequest(mode: .log, language: .ukrainian, note: "200 г риби", inputs: [])
    }

    private let provider = ProviderDescriptor.openAIResponses(host: "food.example", model: "m", price: nil)

    @Test func onlyHTTPSOrThisDeviceIsAccepted() {
        for allowed in ["https://food.example", "https://food.example:8443/api", "http://localhost:8787", "http://127.0.0.1:8787"] {
            #expect(FoodServerClient.isAllowed(URL(string: allowed)!), "\(allowed)")
        }
        for refused in ["http://food.example", "http://192.168.0.5:8787", "ftp://food.example", "https://me:pw@food.example",
                        "https://food.example?key=1", "food.example", "http://localhost.evil.example"] {
            #expect(!FoodServerClient.isAllowed(URL(string: refused)!), "\(refused)")
        }
    }

    @Test func pairsOnceAndSendsTheTokenNotTheCode() async throws {
        let address = StubServer.install { request, _ in
            request.url!.path() == "/v1/sessions" ? (200, [:], Self.session) : (200, [:], #"{"draft":{"a":1}}"#)
        }
        let interpreter = ServerFoodInterpreter(try client(address), descriptor: provider)
        #expect(try await interpreter.interpret(analysis()).draft == Data(#"{"a":1}"#.utf8))
        _ = try await interpreter.interpret(analysis())
        let sent = StubServer.requests(to: address)
        #expect(sent.map { $0.request.url!.path() } == ["/v1/sessions", "/v1/food-drafts", "/v1/food-drafts"])
        #expect(sent[1].request.value(forHTTPHeaderField: "Authorization") == "Bearer first.token")
        #expect(!sent[1].body.contains(Data("code".utf8)))
        #expect(sent.allSatisfy { $0.request.value(forHTTPHeaderField: "Cookie") == nil })
        // Exactly the documented fields, and nothing about the person.
        let body = try #require(try JSONSerialization.jsonObject(with: sent[1].body) as? [String: Any])
        #expect(Set(body.keys) == ["request_id", "mode", "locale", "note", "inputs"])
    }

    @Test func anExpiredTokenIsRenewedOnce() async throws {
        let address = StubServer.install { request, _ in
            if request.url!.path() == "/v1/sessions" {
                let count = StubServer.requests(to: URL(string: "https://" + request.url!.host()!)!).count
                return (200, [:], #"{"token":"t\#(count).x","expires_in":900}"#)
            }
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer t1.x"
                ? (401, [:], #"{"error":{"code":"unauthorized","reason":"expired_token"}}"#)
                : (200, [:], #"{"draft":{}}"#)
        }
        let interpreter = ServerFoodInterpreter(try client(address), descriptor: provider)
        #expect(try await interpreter.interpret(analysis()).draft == Data("{}".utf8))
        #expect(StubServer.requests(to: address).count == 4)
    }

    @Test func aWrongCodeIsNotTriedAgain() async throws {
        let address = StubServer.install { _, _ in (401, [:], #"{"error":{"code":"unauthorized"}}"#) }
        let interpreter = ServerFoodInterpreter(try client(address), descriptor: provider)
        await #expect(throws: InterpreterError.unauthorized) { try await interpreter.interpret(analysis()) }
        #expect(StubServer.requests(to: address).count == 1)
    }

    @Test func withoutACodeNothingIsSent() async throws {
        let address = StubServer.install { _, _ in (200, [:], "{}") }
        let interpreter = ServerFoodInterpreter(try client(address, code: nil), descriptor: provider)
        await #expect(throws: InterpreterError.notConfigured) { try await interpreter.interpret(analysis()) }
        #expect(StubServer.requests(to: address).isEmpty)
    }

    @Test func aRedirectIsNotFollowed() async throws {
        let elsewhere = StubServer.install { _, _ in (200, [:], #"{"draft":{}}"#) }
        let address = StubServer.install { request, _ in
            request.url!.path() == "/v1/sessions"
                ? (200, [:], Self.session) : (302, ["Location": elsewhere.absoluteString], "")
        }
        let interpreter = ServerFoodInterpreter(try client(address), descriptor: provider)
        await #expect(throws: InterpreterError.self) { try await interpreter.interpret(analysis()) }
        #expect(StubServer.requests(to: elsewhere).isEmpty)
    }

    @Test(arguments: [
        ("refused", 422, InterpreterError.refused), ("spend_limit", 402, .spendLimit(retryAfterSeconds: 60)),
        ("rate_limited", 429, .rateLimited(retryAfterSeconds: 60)), ("too_large", 413, .tooLarge),
        ("timeout", 504, .timeout), ("malformed_output", 502, .malformed), ("not_configured", 501, .notConfigured),
        ("provider_unavailable", 503, .providerFailure), ("internal_error", 500, .providerFailure),
    ])
    func serverErrorsBecomeAppErrors(code: String, status: Int, expected: InterpreterError) async throws {
        let address = StubServer.install { request, _ in
            request.url!.path() == "/v1/sessions"
                ? (200, [:], Self.session) : (status, [:], #"{"error":{"code":"\#(code)","retry_after_seconds":60}}"#)
        }
        let interpreter = ServerFoodInterpreter(try client(address), descriptor: provider)
        await #expect(throws: expected) { try await interpreter.interpret(analysis()) }
        // One attempt. Trying again is the person's decision, because it may cost money.
        #expect(StubServer.requests(to: address).count == 2)
    }

    @Test func aMissingProductIsNotAnError() async throws {
        let address = StubServer.install { request, _ in
            request.url!.path() == "/v1/sessions" ? (200, [:], Self.session) : (404, [:], #"{"error":{"code":"not_found"}}"#)
        }
        let lookup = ServerFoodLookup(try client(address)) { LocalDate(iso: "2026-12-27")! }
        #expect(try await lookup.product(barcode: "4820000000017", market: "UA") == nil)
        let sent = try #require(StubServer.requests(to: address).last?.request.url)
        #expect(sent.path() == "/v1/products/4820000000017" && sent.query() == "market=UA")
    }

    @Test func aProductIsNamedInTheLanguageOfTheApp() async throws {
        let product = """
            {"barcode":"4820000000017","source":"open_food_facts","name":"Ryba","names":{"uk":"Риба","en":"Fish"},"market":{"match":"yes"},
            "facts":[{"basis_value":100,"basis_unit":"g","values":[{"nutrient":"energy","value":120,"unit":"kcal"}]}]}
            """
        let address = StubServer.install { request, _ in (200, [:], request.url!.path() == "/v1/sessions" ? Self.session : product) }
        for (language, name) in [(AppLanguage.ukrainian, "Риба"), (.english, "Fish")] {
            let lookup = ServerFoodLookup(try client(address), language: language) { LocalDate(iso: "2026-12-27")! }
            #expect(try await lookup.product(barcode: "4820000000017", market: "UA")?.name == name)
        }
    }

    /// Both have the same code. One is over at midnight, the other when somebody pays.
    @Test func anEmptyAccountAtTheProviderIsNotTheLimitOfTheDay() async throws {
        let address = StubServer.install { request, _ in
            request.url!.path() == "/v1/sessions"
                ? (200, [:], Self.session) : (402, [:], #"{"error":{"code":"spend_limit","reason":"provider_spend_limit"}}"#)
        }
        let interpreter = ServerFoodInterpreter(try client(address), descriptor: provider)
        await #expect(throws: InterpreterError.providerSpendLimit) { try await interpreter.interpret(analysis()) }
    }

    /// Giving up earlier would leave a paid call running for nobody.
    @Test func theAppWaitsAsLongAsTheServerMayTake() async throws {
        let address = StubServer.install { request, _ in (200, [:], request.url!.path() == "/v1/sessions" ? Self.session : #"{"draft":{}}"#) }
        var limits = FoodServerReply.Limits()
        limits.answerSeconds = 300
        _ = try await ServerFoodInterpreter(try client(address), descriptor: provider, limits: limits).interpret(analysis())
        #expect(StubServer.requests(to: address).last?.request.timeoutInterval == 360)
    }

    /// "Надсилаються лише слова пошуку або штрихкід."
    @Test func aSearchSendsNothingButTheWords() async throws {
        let address = StubServer.install { request, _ in (200, [:], request.url!.path() == "/v1/sessions" ? Self.session : #"{"foods":[]}"#) }
        let lookup = ServerFoodLookup(try client(address)) { LocalDate(iso: "2026-12-27")! }
        #expect(try await lookup.searchGeneric("rice", language: .ukrainian, limit: 20).isEmpty)
        #expect(StubServer.requests(to: address).last?.request.url?.query() == "q=rice")
    }

    @Test func aPageInsteadOfJSONIsMalformed() async throws {
        let address = StubServer.install { _, _ in (200, [:], "<html>Sign in to the hotel network</html>") }
        let interpreter = ServerFoodInterpreter(try client(address), descriptor: provider)
        await #expect(throws: InterpreterError.malformed) { try await interpreter.interpret(analysis()) }
    }
}
