import CryptoKit
import XCTest
@testable import Peers

final class CommentLikeTests: XCTestCase {
    private let signer = SignedEntityFactory(identity: SigningIdentity(privateKey: Curve25519.Signing.PrivateKey()))
    private let post = UUID()
    private let comment = UUID()

    func testSignatureBindsCommentAndPostAcrossWireRoundTrip() throws {
        let author = try signer.profile(username: "alice", name: "Alice", bio: "")
        let like = try signer.like(postId: post, isLiked: true, sequence: 1, commentId: comment)
        var decoded = try JSONDecoder().decode(Like.self, from: JSONEncoder().encode(like))
        XCTAssertEqual(decoded.commentId, comment)
        XCTAssertTrue(SignedEntityVerifier.verify(decoded, author: author))
        decoded.commentId = nil
        XCTAssertFalse(SignedEntityVerifier.verify(decoded, author: author))
        decoded.commentId = UUID()
        XCTAssertFalse(SignedEntityVerifier.verify(decoded, author: author))
        let moved = Like(postId: UUID(), profileId: author.id, isLiked: true, sequence: 1,
                         formatVersion: like.formatVersion, signature: like.signature, commentId: comment)
        XCTAssertFalse(SignedEntityVerifier.verify(moved, author: author))
    }

    func testUnlikeSupersedesOnlyTheSameCommentAndProfile() throws {
        let unlike = try signer.like(postId: post, isLiked: false, sequence: 2, commentId: comment)
        var local = NearbySyncInventory()
        local.likes[NearbySyncInventory.likeKey(unlike)] = 2
        func missing(_ like: Like) -> Bool { SyncRecord.like(like).info.missing(from: local) }
        XCTAssertFalse(try missing(signer.like(postId: post, isLiked: true, sequence: 1, commentId: comment)))
        XCTAssertFalse(missing(unlike))
        XCTAssertTrue(try missing(signer.like(postId: post, isLiked: true, sequence: 3, commentId: comment)))
        XCTAssertTrue(try missing(signer.like(postId: post, isLiked: true, sequence: 1)))
        XCTAssertTrue(try missing(signer.like(postId: post, isLiked: true, sequence: 1, commentId: UUID())))
        let other = SignedEntityFactory(identity: SigningIdentity(privateKey: Curve25519.Signing.PrivateKey()))
        XCTAssertTrue(try missing(other.like(postId: post, isLiked: true, sequence: 1, commentId: comment)))
    }
}
