import Foundation
import Security

/// Credentials for the optional food server. Readable only on this device while it is unlocked, and never
/// part of a backup, an export or a log.
public struct KeychainStore: Sendable {
    public struct Failure: Error, Sendable, Equatable { public let status: Int32 }

    private let service: String

    public init(service: String) { self.service = service }

    public func value(for account: String) throws -> String? {
        var query = item(account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return String(data: data, encoding: .utf8)
    }

    /// `nil` removes the value.
    public func set(_ value: String?, for account: String) throws {
        let removed = SecItemDelete(item(account) as CFDictionary)
        guard removed == errSecSuccess || removed == errSecItemNotFound else { throw Failure(status: removed) }
        guard let value else { return }
        var added = item(account)
        added[kSecValueData] = Data(value.utf8)
        added[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(added as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    public func removeAll() throws {
        let status = SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }

    private func item(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }
}
