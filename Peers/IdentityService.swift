import CryptoKit
import Foundation
import Security

enum SignedEntityPayload {
    static func profile(id: ProfileID, publicKey: Data, username: String, name: String,
                        bio: String, revision: UInt64, formatVersion: Int) -> Data {
        CanonicalEncoder(domain: "peers:profile:v\(formatVersion)").append(id).append(publicKey)
            .append(username).append(name).append(bio).append(revision).data
    }

    static func post(id: UUID, posterId: ProfileID, description: String, imageId: UUID,
                     imageHash: Data, createdAt: Date, formatVersion: Int) -> Data {
        CanonicalEncoder(domain: "peers:post:v\(formatVersion)").append(id).append(posterId)
            .append(description).append(imageId).append(imageHash).append(createdAt).data
    }

    static func comment(id: UUID, postId: UUID, authorId: ProfileID, body: String,
                        createdAt: Date, formatVersion: Int) -> Data {
        CanonicalEncoder(domain: "peers:comment:v\(formatVersion)").append(id).append(postId)
            .append(authorId).append(body).append(createdAt).data
    }

    static func like(postId: UUID, profileId: ProfileID, isLiked: Bool,
                     sequence: UInt64, formatVersion: Int) -> Data {
        CanonicalEncoder(domain: "peers:like:v\(formatVersion)").append(postId).append(profileId)
            .append(isLiked).append(sequence).data
    }

    static func connection(profileId: ProfileID, connectedProfileId: ProfileID, isConnected: Bool,
                           sequence: UInt64, formatVersion: Int) -> Data {
        CanonicalEncoder(domain: "peers:connection:v\(formatVersion)").append(profileId)
            .append(connectedProfileId).append(isConnected).append(sequence).data
    }

    static func deletion(entityKind: DeletedEntityKind, entityId: UUID, authorId: ProfileID,
                         sequence: UInt64, formatVersion: Int) -> Data {
        CanonicalEncoder(domain: "peers:deletion:v\(formatVersion)").append(entityKind.rawValue)
            .append(entityId).append(authorId).append(sequence).data
    }
}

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
    var publicKey: Data { privateKey.publicKey.rawRepresentation }
    var profileId: ProfileID { SHA256.hash(data: publicKey).hexString }
    fileprivate func sign(_ payload: Data) throws -> Data { try privateKey.signature(for: payload) }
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

final class SignedEntityFactory {
    private let identity: SigningIdentity

    init(identity: SigningIdentity) { self.identity = identity }

    func profile(username: String, name: String, bio: String, revision: UInt64 = 1) throws -> Profile {
        let version = EntityFormat.currentVersion
        let signature = try identity.sign(SignedEntityPayload.profile(
            id: identity.profileId, publicKey: identity.publicKey, username: username, name: name,
            bio: bio, revision: revision, formatVersion: version
        ))
        return Profile(id: identity.profileId, publicKey: identity.publicKey, username: username,
                       name: name, bio: bio, revision: revision, formatVersion: version,
                       signature: signature)
    }

    func post(description: String, imageData: Data, id: UUID = UUID(), imageId: UUID = UUID(),
              createdAt: Date = Date()) throws -> Post {
        let version = EntityFormat.currentVersion
        let imageHash = Data(SHA256.hash(data: imageData))
        let signature = try identity.sign(SignedEntityPayload.post(
            id: id, posterId: identity.profileId, description: description, imageId: imageId,
            imageHash: imageHash, createdAt: createdAt, formatVersion: version
        ))
        return Post(id: id, posterId: identity.profileId, description: description, imageId: imageId,
                    imageHash: imageHash, createdAt: createdAt, formatVersion: version,
                    signature: signature)
    }

    func comment(postId: UUID, body: String, id: UUID = UUID(), createdAt: Date = Date()) throws -> Comment {
        let version = EntityFormat.currentVersion
        let signature = try identity.sign(SignedEntityPayload.comment(
            id: id, postId: postId, authorId: identity.profileId, body: body,
            createdAt: createdAt, formatVersion: version
        ))
        return Comment(id: id, postId: postId, authorId: identity.profileId, body: body,
                       createdAt: createdAt, formatVersion: version, signature: signature)
    }

    func like(postId: UUID, isLiked: Bool, sequence: UInt64) throws -> Like {
        let version = EntityFormat.currentVersion
        let signature = try identity.sign(SignedEntityPayload.like(
            postId: postId, profileId: identity.profileId, isLiked: isLiked,
            sequence: sequence, formatVersion: version
        ))
        return Like(postId: postId, profileId: identity.profileId, isLiked: isLiked,
                    sequence: sequence, formatVersion: version, signature: signature)
    }

    func connection(to profileId: ProfileID, isConnected: Bool = true,
                    sequence: UInt64 = 1) throws -> ProfileConnection {
        let version = EntityFormat.currentVersion
        let signature = try identity.sign(SignedEntityPayload.connection(
            profileId: identity.profileId, connectedProfileId: profileId,
            isConnected: isConnected, sequence: sequence, formatVersion: version
        ))
        return ProfileConnection(profileId: identity.profileId, connectedProfileId: profileId,
                                 isConnected: isConnected, sequence: sequence,
                                 formatVersion: version, signature: signature)
    }

    func deletion(for comment: Comment, sequence: UInt64 = 1) throws -> DeletionTombstone {
        let version = EntityFormat.currentVersion
        let signature = try identity.sign(SignedEntityPayload.deletion(
            entityKind: .comment, entityId: comment.id, authorId: identity.profileId,
            sequence: sequence, formatVersion: version
        ))
        return DeletionTombstone(entityKind: .comment, entityId: comment.id,
                                 authorId: identity.profileId, sequence: sequence,
                                 formatVersion: version, signature: signature)
    }
}

enum SignedEntityVerifier {
    static func verify(_ profile: Profile) -> Bool {
        guard profile.formatVersion == EntityFormat.currentVersion,
              profile.id == SHA256.hash(data: profile.publicKey).hexString,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: profile.publicKey)
        else { return false }
        return key.isValidSignature(profile.signature, for: SignedEntityPayload.profile(
            id: profile.id, publicKey: profile.publicKey, username: profile.username,
            name: profile.name, bio: profile.bio, revision: profile.revision,
            formatVersion: profile.formatVersion
        ))
    }

    static func verify(_ post: Post, author: Profile, imageData: Data? = nil) -> Bool {
        guard post.formatVersion == EntityFormat.currentVersion,
              post.posterId == author.id,
              imageData.map({ Data(SHA256.hash(data: $0)) == post.imageHash }) ?? true
        else { return false }
        return verifies(post.signature, payload: SignedEntityPayload.post(
            id: post.id, posterId: post.posterId, description: post.description,
            imageId: post.imageId, imageHash: post.imageHash, createdAt: post.createdAt,
            formatVersion: post.formatVersion
        ), publicKey: author.publicKey)
    }

    static func verify(_ comment: Comment, author: Profile) -> Bool {
        comment.formatVersion == EntityFormat.currentVersion && comment.authorId == author.id &&
        verifies(comment.signature, payload: SignedEntityPayload.comment(
            id: comment.id, postId: comment.postId, authorId: comment.authorId,
            body: comment.body, createdAt: comment.createdAt,
            formatVersion: comment.formatVersion
        ), publicKey: author.publicKey)
    }

    static func verify(_ like: Like, author: Profile) -> Bool {
        like.formatVersion == EntityFormat.currentVersion && like.profileId == author.id &&
        verifies(like.signature, payload: SignedEntityPayload.like(
            postId: like.postId, profileId: like.profileId, isLiked: like.isLiked,
            sequence: like.sequence, formatVersion: like.formatVersion
        ), publicKey: author.publicKey)
    }

    static func verify(_ connection: ProfileConnection, author: Profile) -> Bool {
        connection.formatVersion == EntityFormat.currentVersion && connection.profileId == author.id &&
        verifies(connection.signature, payload: SignedEntityPayload.connection(
            profileId: connection.profileId, connectedProfileId: connection.connectedProfileId,
            isConnected: connection.isConnected, sequence: connection.sequence,
            formatVersion: connection.formatVersion
        ), publicKey: author.publicKey)
    }

    static func verify(_ deletion: DeletionTombstone, author: Profile) -> Bool {
        deletion.formatVersion == EntityFormat.currentVersion && deletion.authorId == author.id &&
        verifies(deletion.signature, payload: SignedEntityPayload.deletion(
            entityKind: deletion.entityKind, entityId: deletion.entityId,
            authorId: deletion.authorId, sequence: deletion.sequence,
            formatVersion: deletion.formatVersion
        ), publicKey: author.publicKey)
    }

    private static func verifies(_ signature: Data, payload: Data, publicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else {
            return false
        }
        return key.isValidSignature(signature, for: payload)
    }
}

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

private struct CanonicalEncoder {
    private(set) var data = Data()
    init(domain: String) { appendBytes(Data(domain.utf8)) }

    func append(_ value: String) -> Self { appending(Data(value.utf8)) }
    func append(_ value: Data) -> Self { appending(value) }
    func append(_ value: UUID) -> Self { appending(withUnsafeBytes(of: value.uuid) { Data($0) }) }
    func append(_ value: Bool) -> Self { appending(Data([value ? 1 : 0])) }
    func append(_ value: UInt64) -> Self { appendingInteger(value) }
    func append(_ value: Date) -> Self {
        appendingInteger(UInt64(bitPattern: Int64((value.timeIntervalSince1970 * 1_000).rounded())))
    }

    private func appending(_ bytes: Data) -> Self {
        var copy = self
        copy.appendBytes(bytes)
        return copy
    }

    private func appendingInteger(_ value: UInt64) -> Self {
        var copy = self
        var bigEndian = value.bigEndian
        copy.data.append(Data(bytes: &bigEndian, count: MemoryLayout<UInt64>.size))
        return copy
    }

    private mutating func appendBytes(_ bytes: Data) {
        var length = UInt64(bytes.count).bigEndian
        data.append(Data(bytes: &length, count: MemoryLayout<UInt64>.size))
        data.append(bytes)
    }
}

private extension Digest {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
