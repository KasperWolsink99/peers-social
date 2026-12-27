import Foundation

protocol ProfilePhotoRepositoryProtocol {
    func loadPhotos() throws -> [ProfilePhoto]
    func save(_ photo: ProfilePhoto, imageData: Data) throws
    func loadImage(profileId: ProfileID) throws -> Data?
}

protocol ProfileRepositoryProtocol {
    func loadCurrentProfile() throws -> Profile?
    func loadProfiles() throws -> [Profile]
    func save(_ profile: Profile) throws
    func saveCurrent(_ profile: Profile) throws
}

protocol ConnectionRepositoryProtocol {
    func loadConnections() throws -> [ProfileConnection]
    func loadConnections(profileId: ProfileID) throws -> [ProfileConnection]
    func save(_ connection: ProfileConnection) throws
}

extension InteractionRepositoryProtocol {
    func loadLikes() throws -> [Like] { try loadLikes(postId: nil) }
    func loadComments() throws -> [Comment] { try loadComments(postId: nil) }
}

protocol InteractionRepositoryProtocol: AnyObject {
    var deletedPosts: Set<UUID> { get set }
    var changedInteractions: Set<UUID> { get set }
    func loadLikes(postId: UUID?) throws -> [Like]
    func save(_ like: Like) throws
    func comment(_ id: UUID) throws -> Comment?
    func loadComments(postId: UUID?) throws -> [Comment]
    func addComment(_ comment: Comment) throws
    func applyDeletion(_ tombstone: DeletionTombstone) throws
    func loadDeletions() throws -> [DeletionTombstone]
}

enum FeedSort: String, Codable, CaseIterable {
    case received, created
    var title: String { self == .received ? "Recently received" : "Recently created" }
}

// Device metadata stays outside the signed and serialized Post.
struct SyncBatch: Equatable {
    let id: String
    let started: Date
}

struct FeedGroup {
    let batch: SyncBatch
    let count: Int
    let rows: [FeedRow]
    let thumbnails: [PostImage]
    let expanded: Bool
}

struct FeedRow {
    let post: Post
    let receivedAt: Date
    var batch: SyncBatch? = nil
    func time(_ sort: FeedSort) -> Date { sort == .received ? (batch?.started ?? receivedAt) : post.createdAt }
}

protocol PostRepositoryProtocol: AnyObject {
    func activity(distances: [ProfileID: Int]) throws -> ActivitySnapshot
    func markActivitySeen(_ id: Int64) throws
    func closePostBatch(_ id: Int64) throws
    var mediaRevision: Int { get }
    var inserted: Set<UUID> { get set }
    func loadSort() throws -> FeedSort
    func saveSort(_ sort: FeedSort) throws
    func row(_ id: UUID) throws -> FeedRow?
    func page(sort: FeedSort, after: FeedRow?, limit: Int, author: ProfileID?, skipBatch: String?) throws -> [FeedRow]
    func stageImage(_ data: Data, for image: PostImage) throws
    func stagedImage(_ image: PostImage) throws -> Data?
    func removeUnusedImages() throws
    func loadPosts() throws -> [Post]
    func loadPosts(for profileIds: Set<ProfileID>) throws -> [Post]
    func save(_ post: Post, receivedAt: Date, batch: SyncBatch?) throws
    func resumeBatch(peer: ProfileID, now: Date) throws -> SyncBatch
    func finishBatch(peer: ProfileID, now: Date) throws
    func progressBatch(id: String, now: Date) throws
    func members(_ id: String, distances: [ProfileID: Int]) throws -> [UUID]
    func saveImage(_ data: Data, for image: PostImage) throws
    func loadImage(_ image: PostImage) throws -> Data?
    func loadDisplayImage(_ image: PostImage) async throws -> Data?
}

struct ApplicationRepositories {
    let profiles: ProfileRepositoryProtocol
    let posts: PostRepositoryProtocol
    let photos: ProfilePhotoRepositoryProtocol
    let interactions: InteractionRepositoryProtocol
    let connections: ConnectionRepositoryProtocol
}
