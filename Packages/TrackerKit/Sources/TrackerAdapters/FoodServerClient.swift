import Foundation
import TrackerDomain

/// Connection to the person's own food server. The phone never talks to OpenAI, USDA or Open Food Facts itself,
/// so no key of theirs is ever on it.
///
/// Requests carry no cookies, are never cached and never follow a redirect to another address.
public actor FoodServerClient {
    public enum Failure: Error, Sendable, Hashable {
        case notConfigured, offline, timeout, cancelled, malformed
        /// The server does not accept the pairing code any more.
        case unauthorized
        case refused(code: String, reason: String? = nil, retryAfterSeconds: Int?)
    }

    public nonisolated let address: URL
    public nonisolated var host: String { address.host() ?? address.absoluteString }

    private let pairingCode: @Sendable () throws -> String?
    private let transport: URLSession
    private var session: (token: String, expires: ContinuousClock.Instant)?

    /// `nil` unless the address is HTTPS. Plain HTTP is accepted only for a server on this very device, which is
    /// how the simulator reaches the Mac.
    public init?(
        address: URL, configuration: URLSessionConfiguration = .ephemeral,
        pairingCode: @escaping @Sendable () throws -> String?
    ) {
        guard Self.isAllowed(address) else { return nil }
        self.address = address
        self.pairingCode = pairingCode
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        transport = URLSession(configuration: configuration, delegate: RedirectBlocker(), delegateQueue: nil)
    }

    public static func isAllowed(_ address: URL) -> Bool {
        guard let host = address.host(), !host.isEmpty, address.user() == nil, address.query() == nil else { return false }
        return address.scheme == "https" || (address.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
    }

    // MARK: Calls

    public func capabilities() async throws -> FoodServerReply.Capabilities {
        let reply = try await send("GET", "v1/capabilities")
        guard let capabilities = FoodServerReply.capabilities(in: reply, host: host) else { throw Failure.malformed }
        return capabilities
    }

    func draft(_ body: Data, answerSeconds: Int) async throws -> InterpretedAnswer {
        // The time the model may take, plus a picture on a slow connection. Giving up earlier would leave a paid call behind.
        let reply = try await send("POST", "v1/food-drafts", body: body, timeout: TimeInterval(answerSeconds + 60))
        guard let answer = FoodServerReply.answer(in: reply) else { throw Failure.malformed }
        return answer
    }

    /// Closing the connection does not stop a paid analysis, because a broken connection looks the same. This does.
    func cancelDraft(_ requestID: String) async {
        _ = try? await send("DELETE", "v1/food-drafts/" + requestID)
    }

    func send(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil, timeout: TimeInterval = 20
    ) async throws -> Data {
        var request = URLRequest(url: address.appending(path: path).appending(queryItems: query), timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        do {
            return try await perform(request, token: try await token())
        } catch Failure.unauthorized where session != nil {
            // The token ran out on the way. Nothing was processed, so asking once more cannot repeat anything.
            session = nil
            return try await perform(request, token: try await token())
        }
    }

    private func token() async throws -> String {
        if let session, session.expires > .now { return session.token }
        guard let code = try pairingCode(), !code.isEmpty else { throw Failure.notConfigured }
        var request = URLRequest(url: address.appending(path: "v1/sessions"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(["pairing_code": code])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let opened = FoodServerReply.session(in: try await perform(request, token: nil)) else {
            throw Failure.malformed
        }
        // Renewed a little early, so a token does not expire during an upload.
        session = (opened.token, .now + .seconds(max(10, opened.lifetimeSeconds - 60)))
        return opened.token
    }

    private func perform(_ request: URLRequest, token: String?) async throws -> Data {
        var request = request
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch let error as URLError {
            throw switch error.code {
            case .timedOut: Failure.timeout
            case .cancelled: Failure.cancelled
            default: Failure.offline
            }
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.malformed }
        if status == 200 { return data }
        if status == 401 { throw Failure.unauthorized }
        guard let failure = FoodServerReply.failure(in: data) else { throw Failure.malformed }
        throw Failure.refused(code: failure.code, reason: failure.reason, retryAfterSeconds: failure.retryAfterSeconds)
    }
}

/// A redirect could hand a food picture to an address nobody agreed to.
private final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}

// MARK: - Food analysis

/// Food analysis through the person's server. One attempt; `FoodAnalysisService` checks consent before and the
/// answer after.
public struct ServerFoodInterpreter: FoodInterpreting {
    public let descriptor: ProviderDescriptor
    private let client: FoodServerClient
    private let answerSeconds: Int

    /// `limits` as the server stated them, for how long an answer may take.
    public init(_ client: FoodServerClient, descriptor: ProviderDescriptor, limits: FoodServerReply.Limits = .init()) {
        self.client = client
        self.descriptor = descriptor
        answerSeconds = limits.answerSeconds
    }

    public func interpret(_ request: FoodAnalysisRequest) async throws -> InterpretedAnswer {
        do {
            let body = try JSONEncoder().encode(request)
            return try await withTaskCancellationHandler {
                try await client.draft(body, answerSeconds: answerSeconds)
            } onCancel: {
                Task { [client] in await client.cancelDraft(request.wireID) }
            }
        } catch let failure as FoodServerClient.Failure {
            throw InterpreterError(failure)
        }
    }
}

extension InterpreterError {
    init(_ failure: FoodServerClient.Failure) {
        self = switch failure {
        case .notConfigured: .notConfigured
        case .offline: .offline
        case .timeout: .timeout
        case .cancelled: .cancelled
        case .malformed: .malformed
        case .unauthorized: .unauthorized
        case .refused(code: "spend_limit", reason: "provider_spend_limit"?, _): .providerSpendLimit
        case .refused(let code, _, let seconds):
            switch code {
            case "not_configured": .notConfigured
            case "refused": .refused
            case "rate_limited": .rateLimited(retryAfterSeconds: seconds)
            case "spend_limit": .spendLimit(retryAfterSeconds: seconds)
            case "too_large": .tooLarge
            case "timeout": .timeout
            case "malformed_output": .malformed
            default: .providerFailure
            }
        }
    }
}

// MARK: - Food lookup

/// Generic foods from USDA and packaged ones from Open Food Facts, through the person's server.
public struct ServerFoodLookup: FoodLookup {
    private let client: FoodServerClient
    /// A product with names in several languages gets the one of the app.
    private let language: AppLanguage
    private let today: @Sendable () -> LocalDate

    public init(_ client: FoodServerClient, language: AppLanguage = .ukrainian, today: @escaping @Sendable () -> LocalDate) {
        self.client = client
        self.language = language
        self.today = today
    }

    public var recipient: ProviderDescriptor.Recipient {
        .init(organization: "USDA FoodData Central, Open Food Facts", host: client.host)
    }

    /// Neither service states how long it keeps its request logs.
    public var retentionDays: Int? { nil }

    public func searchGeneric(_ text: String, language: AppLanguage, limit: Int) async throws -> [FoodSnapshot] {
        try await translatingErrors {
            // The language stays here: the server needs it for nothing the app reads.
            let reply = try await client.send("GET", "v1/foods/search", query: [URLQueryItem(name: "q", value: text)])
            guard let foods = FoodServerReply.genericFoods(in: reply, accessedOn: today()) else {
                throw FoodLookupError.malformed
            }
            return Array(foods.prefix(limit))
        }
    }

    public func details(id: String) async throws -> FoodSnapshot? {
        do {
            return try await translatingErrors {
                FoodServerReply.genericFood(in: try await client.send("GET", "v1/foods/" + id), accessedOn: today())
            }
        } catch FoodServerClient.Failure.refused(code: "not_found", _, _) {
            return nil
        }
    }

    public func product(barcode: String, market: String) async throws -> FoodSnapshot? {
        do {
            return try await translatingErrors {
                let reply = try await client.send(
                    "GET", "v1/products/" + barcode, query: [URLQueryItem(name: "market", value: market)]
                )
                switch FoodServerReply.product(
                    in: reply, barcode: barcode, market: market, language: language, accessedOn: today()
                ) {
                case .found(let food): return food
                case .notUsable: return nil
                case .malformed: throw FoodLookupError.malformed
                }
            }
        } catch FoodServerClient.Failure.refused(code: "not_found", _, _) {
            return nil
        }
    }

    private func translatingErrors<Value>(_ work: () async throws -> Value) async throws -> Value {
        do {
            return try await work()
        } catch let failure as FoodServerClient.Failure {
            throw switch failure {
            case .refused(code: "not_found", _, _): failure as any Error
            case .notConfigured, .unauthorized: FoodLookupError.notConfigured
            case .offline: FoodLookupError.offline
            case .timeout: FoodLookupError.timeout
            case .cancelled: FoodLookupError.cancelled
            case .malformed: FoodLookupError.malformed
            case .refused(code: "rate_limited", _, let seconds): FoodLookupError.rateLimited(retryAfterSeconds: seconds)
            case .refused(code: "not_configured", _, _): FoodLookupError.notConfigured
            case .refused(code: "timeout", _, _): FoodLookupError.timeout
            case .refused: FoodLookupError.providerFailure
            }
        }
    }
}
