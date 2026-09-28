import CryptoKit
import Foundation

enum SignedEntityPayload {
    static func nearbyProof(challenge: Data, challengerId: ProfileID,
                            responderId: ProfileID) -> Data {
        CanonicalEncoder(domain: "peers:nearby-proof:v1").append(challenge)
            .append(challengerId).append(responderId).data
    }

    static func profile(id: ProfileID, publicKey: Data, username: String, name: String,
                        bio: String, postVisibility: Int, connectionCount: Int, revision: UInt64,
                        formatVersion: Int) -> Data {
        CanonicalEncoder(domain: "peers:profile:v\(formatVersion)").append(id).append(publicKey)
            .append(username).append(name).append(bio).append(UInt64(postVisibility))
            .append(UInt64(connectionCount)).append(revision).data
    }

    static func legacyProfile(id: ProfileID, publicKey: Data, username: String, name: String,
                              bio: String, postVisibility: Int, revision: UInt64,
                              formatVersion: Int) -> Data {
        CanonicalEncoder(domain: "peers:profile:v\(formatVersion)").append(id).append(publicKey)
            .append(username).append(name).append(bio).append(UInt64(postVisibility))
            .append(revision).data
    }

    static func post(id: UUID, posterId: ProfileID, description: String, imageId: UUID,
                     imageHash: Data, createdAt: Date, formatVersion: Int) -> Data {
        CanonicalEncoder(domain: "peers:post:v\(formatVersion)").append(id).append(posterId)
            .append(description).append(imageId).append(imageHash).append(createdAt).data
    }

    static func profilePhoto(profileId: ProfileID, imageHash: Data, revision: UInt64,
                             formatVersion: Int) -> Data {
        CanonicalEncoder(domain: "peers:profile-photo:v\(formatVersion)").append(profileId)
            .append(imageHash).append(revision).data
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
                         sequence: UInt64, deletedAt: Date? = nil, formatVersion: Int) -> Data {
        let encoder = CanonicalEncoder(domain: "peers:deletion:v\(formatVersion)").append(entityKind.rawValue)
            .append(entityId).append(authorId).append(sequence)
        return deletedAt.map { encoder.append($0).data } ?? encoder.data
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

extension Digest {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
