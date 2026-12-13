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

protocol InteractionRepositoryProtocol {
    func loadLikes() throws -> [Like]
    func save(_ like: Like) throws
    func loadComments() throws -> [Comment]
    func addComment(_ comment: Comment) throws
    func applyDeletion(_ tombstone: DeletionTombstone) throws
    func loadDeletions() throws -> [DeletionTombstone]
}

protocol PostRepositoryProtocol {
    func stageImage(_ data: Data, for image: PostImage) throws
    func stagedImage(_ image: PostImage) throws -> Data?
    func removeUnusedImages() throws
    func loadPosts() throws -> [Post]
    func loadPosts(for profileIds: Set<ProfileID>) throws -> [Post]
    func save(_ post: Post) throws
    func saveImage(_ data: Data, for image: PostImage) throws
    func loadImage(_ image: PostImage) throws -> Data?
}

struct ApplicationRepositories {
    let profiles: ProfileRepositoryProtocol
    let posts: PostRepositoryProtocol
    let photos: ProfilePhotoRepositoryProtocol
    let interactions: InteractionRepositoryProtocol
    let connections: ConnectionRepositoryProtocol
}
