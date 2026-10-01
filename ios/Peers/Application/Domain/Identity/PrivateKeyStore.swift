import Foundation

protocol PrivateKeyStore {
    func save(_ data: Data) throws
    func load() throws -> Data?
}

enum IdentityError: LocalizedError {
    case keychain(Int32)
    case missingPrivateKey

    var errorDescription: String? {
        switch self {
        case .keychain(let status): "Unable to access the signing key (\(status))."
        case .missingPrivateKey: "The profile signing key is unavailable."
        }
    }
}
