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
        guard profile.formatVersion == EntityFormat.currentVersion,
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
        if key.isValidSignature(profile.signature, for: payload) { return true }
        guard profile.connectionCount == 0 else { return false }
        return key.isValidSignature(profile.signature, for: SignedEntityPayload.legacyProfile(
            id: profile.id, publicKey: profile.publicKey, username: profile.username,
            name: profile.name, bio: profile.bio,
            postVisibility: profile.postVisibility.rawValue, revision: profile.revision,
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

    static func verify(_ photo: ProfilePhoto, author: Profile, imageData: Data) -> Bool {
        photo.formatVersion == EntityFormat.currentVersion && photo.profileId == author.id &&
        Data(SHA256.hash(data: imageData)) == photo.imageHash &&
        verifies(photo.signature, payload: SignedEntityPayload.profilePhoto(
            profileId: photo.profileId, imageHash: photo.imageHash,
            revision: photo.revision, formatVersion: photo.formatVersion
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
        guard deletion.authorId == author.id,
              deletion.sequence > 0, deletion.sequence <= UInt64(Int64.max) else { return false }
        switch deletion.formatVersion {
        case 2:
            guard deletion.entityKind == .comment, deletion.deletedAt == nil else { return false }
        case DeletionTombstone.currentFormatVersion:
            guard let date = deletion.deletedAt,
                  date.timeIntervalSince1970.isFinite,
                  abs(date.timeIntervalSince1970) < 1_000_000_000_000 else { return false }
        default: return false
        }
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
