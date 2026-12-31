import Foundation

/// Finds the composition of foods that are not on the phone. Only the search words or the barcode are sent.
///
/// Every snapshot carries a `FoodSource` with the catalogue identifier and the attribution its licence asks for.
/// Implementations throw `FoodLookupError`.
public protocol FoodLookup: Sendable {
    /// Server that receives the words and barcodes.
    var recipient: ProviderDescriptor.Recipient { get }
    /// `nil` when it is not stated.
    var retentionDays: Int? { get }

    /// Generic foods, best match first. No match is an empty list, not an error.
    func searchGeneric(_ text: String, language: AppLanguage, limit: Int) async throws -> [FoodSnapshot]

    /// The whole record of a food that was found, by its catalogue identifier. A list of results may hold less.
    func details(id: String) async throws -> FoodSnapshot?

    /// The product as sold in `market`, an ISO 3166 code such as "UA". `nil` when that exact product is unknown:
    /// the label in hand or manual entry comes next, never a similar product.
    func product(barcode: String, market: String) async throws -> FoodSnapshot?
}

public enum FoodLookupError: Error, Sendable, Hashable {
    /// Nothing was sent, because the person has not agreed to online lookups.
    case consentRequired
    case notConfigured
    case offline
    case timeout
    case rateLimited(retryAfterSeconds: Int?)
    case malformed
    case cancelled
    case providerFailure
}

/// Puts the person's consent in front of a lookup. Hand this to the app instead of the bare one.
public struct ConsentedFoodLookup: FoodLookup {
    private let lookup: any FoodLookup
    private let consents: CloudConsents

    public init(_ lookup: any FoodLookup, consents: CloudConsents) {
        self.lookup = lookup
        self.consents = consents
    }

    public var recipient: ProviderDescriptor.Recipient { lookup.recipient }
    public var retentionDays: Int? { lookup.retentionDays }

    public func searchGeneric(_ text: String, language: AppLanguage, limit: Int) async throws -> [FoodSnapshot] {
        try requireConsent()
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, limit > 0 else { return [] }
        return try await lookup.searchGeneric(words, language: language, limit: limit)
    }

    public func details(id: String) async throws -> FoodSnapshot? {
        try requireConsent()
        // Only a number of the catalogue goes out, never words.
        guard (1...9).contains(id.utf8.count), id.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
        return try await lookup.details(id: id)
    }

    public func product(barcode: String, market: String) async throws -> FoodSnapshot? {
        try requireConsent()
        guard let code = PackageBarcode.normalized(barcode) else { return nil }
        return try await lookup.product(barcode: code, market: market)
    }

    private func requireConsent() throws {
        guard consents.allows(CloudDisclosure(lookup)) else { throw FoodLookupError.consentRequired }
    }
}
