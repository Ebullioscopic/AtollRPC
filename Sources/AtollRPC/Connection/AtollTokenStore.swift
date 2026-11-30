import Foundation
import Security
import AtollRPCServerKit

/// Where a client keeps the token Atoll issues after the user approves it.
public protocol AtollTokenStore: Sendable {
    func token(for key: String) -> String?
    func setToken(_ token: String?, for key: String)
}

/// Stores tokens as generic passwords in the app's own keychain (service "AtollRPC").
public struct AtollKeychainTokenStore: AtollTokenStore {
    public let service: String

    public init(service: String = "AtollRPC") { self.service = service }

    public func token(for key: String) -> String? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setToken(_ token: String?, for key: String) {
        SecItemDelete(baseQuery(key) as CFDictionary)
        guard let token else { return }
        var attributes = baseQuery(key)
        attributes[kSecValueData as String] = Data(token.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attributes as CFDictionary, nil)
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }
}

/// Keeps tokens in memory only (tests, short-lived tools).
public final class AtollMemoryTokenStore: AtollTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]
    public init() {}
    public func token(for key: String) -> String? { lock.withLock { tokens[key] } }
    public func setToken(_ token: String?, for key: String) { lock.withLock { tokens[key] = token } }
}

enum AtollTokenKey {
    static func make(bundleIdentifier: String, edition: AtollEdition?) -> String {
        "\(bundleIdentifier)@\((edition ?? .openSource).rawValue)"
    }
}
