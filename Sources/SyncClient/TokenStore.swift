import Foundation
import Security

/// Stores the sync token. Tests use an in-memory implementation so the real Keychain is untouched.
public protocol TokenStore: Sendable {
    func save(_ token: String) throws
    func read() throws -> String?
    func delete() throws
}

public struct TokenStoreError: Error, LocalizedError, Sendable, Equatable {
    public let status: Int32
    public var errorDescription: String? { "Keychain error \(status)" }
    public init(status: Int32) { self.status = status }
}

/// Generic password in the login Keychain, this-device-only (never synced to iCloud).
public struct KeychainTokenStore: TokenStore {
    public static let defaultService = "com.dpalfery.workhours.sync"
    public static let defaultAccount = "token"

    public let service: String
    public let account: String

    public init(service: String = defaultService, account: String = defaultAccount) {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }

    public func save(_ token: String) throws {
        try delete()
        var attributes = baseQuery
        attributes[kSecValueData as String] = Data(token.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        // Unlocked-only, this-device-only: background sync must work without a
        // biometric prompt. A user-authentication access control would break it.
        let status = SecItemAdd(attributes as CFDictionary, nil) // nosemgrep: swift.biometrics-and-auth.missing-user-auth.keychain-without-user-auth
        guard status == errSecSuccess else { throw TokenStoreError(status: status) }
    }

    public func read() throws -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw TokenStoreError(status: status) }
        guard let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw TokenStoreError(status: status)
        }
    }
}
