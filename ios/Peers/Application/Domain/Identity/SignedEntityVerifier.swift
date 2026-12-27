import CryptoKit
import Foundation

enum SignedEntityVerifier {
    static func verifyNearbyProof(_ signature: Data, challenge: Data,
                                  challengerId: ProfileID, responder: Profile) -> Bool {
        verifies(signature, payload: SignedEntityPayload.nearbyProof(
            challenge: challenge,
            challengerId: challengerId,
            responderId: responder.id
        ), publicKey: responder.publicKey)
    }

    static func verify(_ profile: Profile) -> Bool {
        guard TextLimit.username.acceptsSigned(profile.username),
              TextLimit.name.acceptsSigned(profile.name), TextLimit.bio.acceptsSigned(profile.bio),
              profile.formatVersion == EntityFormat.currentVersion,
              profile.connectionCount >= 0,
              profile.id == SHA256.hash(data: profile.publicKey).hexString,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: profile.publicKey)
        else { return false }
        let payload = SignedEntityPayload.profile(
            id: profile.id, publicKey: profile.publicKey, username: profile.username,
            name: profile.name, bio: profile.bio,
            postVisibility: profile.postVisibility.rawValue, connectionCount: profile.connectionCount,
            revision: profile.revision,
            formatVersion: profile.formatVersion
        )
        return key.isValidSignature(profile.signature, for: payload)
    }

    static func verify(_ post: Post, author: Profile, imageData: [Data: Data]? = nil) -> Bool {
        guard TextLimit.description.acceptsSigned(post.description),
              (1...Post.maximumImages).contains(post.images.count),
              post.images.allSatisfy({ $0.hash.count == 32 }),
              post.formatVersion == Post.currentFormatVersion,
              post.posterId == author.id,
              imageData.map({ data in post.images.allSatisfy { image in
                  data[image.hash].map(image.matches) ?? false
              } }) ?? true
        else { return false }
        return verifies(post.signature, payload: SignedEntityPayload.post(
            id: post.id, posterId: post.posterId, description: post.description,
            postVisibility: post.postVisibility, images: post.images, createdAt: post.createdAt,
            formatVersion: post.formatVersion
        ), publicKey: author.publicKey)
    }

    static func verify(_ photo: ProfilePhoto, author: Profile, imageData: Data) -> Bool {
        photo.formatVersion == EntityFormat.currentVersion && photo.profileId == author.id &&
        Data(SHA256.hash(data: imageData)) == photo.imageHash &&
        verifies(photo.signature, payload: SignedEntityPayload.profilePhoto(
            profileId: photo.profileId, imageHash: photo.imageHash,
            revision: photo.revision, formatVersion: photo.formatVersion
        ), publicKey: author.publicKey)
    }

    static func verify(_ comment: Comment, author: Profile) -> Bool {
        TextLimit.comment.acceptsSigned(comment.body) &&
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
            sequence: like.sequence, formatVersion: like.formatVersion, commentId: like.commentId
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
        guard deletion.formatVersion == DeletionTombstone.currentFormatVersion,
              deletion.authorId == author.id,
              deletion.sequence > 0, deletion.sequence <= UInt64(Int64.max),
              deletion.deletedAt.timeIntervalSince1970.isFinite,
              abs(deletion.deletedAt.timeIntervalSince1970) < 1_000_000_000_000
        else { return false }
        return verifies(deletion.signature, payload: SignedEntityPayload.deletion(
            entityKind: deletion.entityKind, entityId: deletion.entityId,
            authorId: deletion.authorId, sequence: deletion.sequence, deletedAt: deletion.deletedAt,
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
