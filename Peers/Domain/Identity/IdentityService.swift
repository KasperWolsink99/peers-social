import CryptoKit
import Foundation

final class IdentityService {
    private let keyStore: PrivateKeyStore

    init(keyStore: PrivateKeyStore = KeychainPrivateKeyStore()) { self.keyStore = keyStore }

    func createIdentity() throws -> SigningIdentity {
        let identity = SigningIdentity(privateKey: Curve25519.Signing.PrivateKey())
        try keyStore.save(identity.privateKey.rawRepresentation)
        return identity
    }

    func loadIdentity() throws -> SigningIdentity? {
        guard let data = try keyStore.load() else { return nil }
        return SigningIdentity(privateKey: try Curve25519.Signing.PrivateKey(rawRepresentation: data))
    }
}

struct SigningIdentity {
    fileprivate let privateKey: Curve25519.Signing.PrivateKey

    init(privateKey: Curve25519.Signing.PrivateKey) {
        self.privateKey = privateKey
    }

    var publicKey: Data { privateKey.publicKey.rawRepresentation }
    var profileId: ProfileID { SHA256.hash(data: publicKey).hexString }
    func sign(_ payload: Data) throws -> Data { try privateKey.signature(for: payload) }
}

#if DEBUG
extension SigningIdentity {
    static func fixture(_ seed: String) throws -> SigningIdentity {
        SigningIdentity(privateKey: try Curve25519.Signing.PrivateKey(
            rawRepresentation: Data(SHA256.hash(data: Data(seed.utf8)))
        ))
    }
}
#endif
