import Foundation
import Security

protocol PrivateKeyStore {
    func save(_ data: Data) throws
    func load() throws -> Data?
}

final class KeychainPrivateKeyStore: PrivateKeyStore {
    private let service = "nl.kasperwolsink.peers.identity"
    private let account = "current-profile-signing-key"

    func save(_ data: Data) throws {
        let query = baseQuery
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw IdentityError.keychain(status) }
    }

    func load() throws -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw IdentityError.keychain(status)
        }
        return data
    }

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}

enum IdentityError: LocalizedError {
    case keychain(OSStatus)
    case missingPrivateKey

    var errorDescription: String? {
        switch self {
        case .keychain(let status): "Unable to access the signing key (\(status))."
        case .missingPrivateKey: "The profile signing key is unavailable."
        }
    }
}
