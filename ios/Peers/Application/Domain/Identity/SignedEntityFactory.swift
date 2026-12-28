import CryptoKit
import Foundation

final class SignedEntityFactory {
    private let identity: SigningIdentity

    init(identity: SigningIdentity) { self.identity = identity }

    var profileId: ProfileID { identity.profileId }

    func nearbyProof(for challenge: Data, challengerId: ProfileID) throws -> Data {
        try identity.sign(SignedEntityPayload.nearbyProof(
            challenge: challenge,
            challengerId: challengerId,
            responderId: identity.profileId
        ))
    }

    func profile(username: String, name: String, bio: String,
                 postVisibility: PostVisibility = .newProfileDefault,
                 connectionCount: Int = 0,
                 revision: UInt64 = 1) throws -> Profile {
        let version = EntityFormat.currentVersion
        let signature = try identity.sign(SignedEntityPayload.profile(
            id: identity.profileId, publicKey: identity.publicKey, username: username, name: name,
            bio: bio, postVisibility: postVisibility.rawValue, connectionCount: connectionCount,
            revision: revision, formatVersion: version
        ))
        return Profile(id: identity.profileId, publicKey: identity.publicKey, username: username,
                       name: name, bio: bio, postVisibility: postVisibility,
                       connectionCount: connectionCount,
                       revision: revision, formatVersion: version,
                       signature: signature)
    }

    func post(description: String, imageData: [Data], postVisibility: PostVisibility, id: UUID = UUID(),
              createdAt: Date = Date()) throws -> Post {
        guard (1...Post.maximumImages).contains(imageData.count) else {
            throw PostValidationError.invalidImageCount
        }
        let createdAt = roundedToMilliseconds(createdAt)
        let version = Post.currentFormatVersion
        let images = imageData.map { PostImage(hash: Data(SHA256.hash(data: $0))) }
        let signature = try identity.sign(SignedEntityPayload.post(
            id: id, posterId: identity.profileId, description: description,
            postVisibility: postVisibility, images: images, createdAt: createdAt, formatVersion: version
        ))
        return Post(id: id, posterId: identity.profileId, description: description,
                    postVisibility: postVisibility, images: images, createdAt: createdAt, formatVersion: version,
                    signature: signature)
    }

    func profilePhoto(imageData: Data, revision: UInt64 = 1) throws -> ProfilePhoto {
        let version = EntityFormat.currentVersion
        let imageHash = Data(SHA256.hash(data: imageData))
        let signature = try identity.sign(SignedEntityPayload.profilePhoto(
            profileId: identity.profileId, imageHash: imageHash,
            revision: revision, formatVersion: version
        ))
        return ProfilePhoto(profileId: identity.profileId, imageHash: imageHash,
                            revision: revision, formatVersion: version, signature: signature)
    }

    func comment(postId: UUID, body: String, id: UUID = UUID(), createdAt: Date = Date()) throws -> Comment {
        let createdAt = roundedToMilliseconds(createdAt)
        let version = EntityFormat.currentVersion
        let signature = try identity.sign(SignedEntityPayload.comment(
            id: id, postId: postId, authorId: identity.profileId, body: body,
            createdAt: createdAt, formatVersion: version
        ))
        return Comment(id: id, postId: postId, authorId: identity.profileId, body: body,
                       createdAt: createdAt, formatVersion: version, signature: signature)
    }

    func like(postId: UUID, isLiked: Bool, sequence: UInt64, commentId: UUID? = nil) throws -> Like {
        let version = EntityFormat.currentVersion
        let signature = try identity.sign(SignedEntityPayload.like(
            postId: postId, profileId: identity.profileId, isLiked: isLiked,
            sequence: sequence, formatVersion: version, commentId: commentId
        ))
        return Like(postId: postId, profileId: identity.profileId, isLiked: isLiked,
                    sequence: sequence, formatVersion: version, signature: signature, commentId: commentId)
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

    func deletion(for comment: Comment, deletedAt: Date = Date(), sequence: UInt64 = 1) throws -> DeletionTombstone {
        guard comment.authorId == identity.profileId else { throw IdentityError.missingPrivateKey }
        return try deletion(kind: .comment, id: comment.id, deletedAt: deletedAt, sequence: sequence)
    }

    func deletion(for post: Post, deletedAt: Date = Date(), sequence: UInt64 = 1) throws -> DeletionTombstone {
        guard post.posterId == identity.profileId else { throw IdentityError.missingPrivateKey }
        return try deletion(kind: .post, id: post.id, deletedAt: deletedAt, sequence: sequence)
    }

    private func deletion(kind: DeletedEntityKind, id: UUID, deletedAt: Date,
                          sequence: UInt64) throws -> DeletionTombstone {
        let deletedAt = roundedToMilliseconds(deletedAt)
        let version = DeletionTombstone.currentFormatVersion
        let signature = try identity.sign(SignedEntityPayload.deletion(
            entityKind: kind, entityId: id, authorId: identity.profileId,
            sequence: sequence, deletedAt: deletedAt, formatVersion: version
        ))
        return DeletionTombstone(entityKind: kind, entityId: id,
                                 authorId: identity.profileId, deletedAt: deletedAt, sequence: sequence,
                                 formatVersion: version, signature: signature)
    }

    // Signed date payloads and Android use whole Unix milliseconds.
    private func roundedToMilliseconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1_000).rounded() / 1_000)
    }
}
