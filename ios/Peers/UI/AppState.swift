import Combine
import Foundation

/// SwiftUI observation adapter. All application decisions live in PeersApplication.
@MainActor
final class AppState: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    private let application: PeersApplication
    private var observation: AnyCancellable?

    init(application: PeersApplication) {
        self.application = application
        observation = application.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    var activity: ActivitySnapshot { application.activity }
    func activityPost(_ id: UUID) -> Post? { application.visiblePost(id) }
    func markActivitySeen(_ id: Int64) throws { try application.markActivitySeen(id) }
    func closePostBatch() throws { try application.closePostBatch() }

    var profileState: ProfileState { application.profileState }
    var posts: [Post] { application.posts }
    var feed: [FeedRow] { application.timeline }
    var groups: [UUID: FeedGroup] { application.groups }
    func expandBatch(_ id: String, limit: Int) { application.expandBatch(id, limit: limit) }
    var profiles: [ProfileID: Profile] { application.profiles }
    var feedSort: FeedSort { application.feedSort }
    var mediaRevision: Int { application.mediaRevision }
    var postRevision: Int { application.postRevision }
    func sortFeed(_ sort: FeedSort) { application.sortFeed(sort) }
    var hasNewPosts: Bool { application.hasNewPosts }
    var feedGeneration: Int { application.feedGeneration }
    func setReading(_ reading: Bool) { application.trackReading(reading) }
    func showNewPosts() { application.showNewPosts() }
    func more() { application.more(grouped: true) }
    func image(_ image: PostImage) async -> Data? { await application.image(image) }
    func profilePosts(_ id: ProfileID) -> [FeedRow] { application.profilePosts(id) }
    func closeGrid(_ id: ProfileID) { application.closeGrid(id) }
    func showDetail(_ id: UUID?) { application.showDetail(id) }
    func visible(_ id: UUID) -> Bool { application.visiblePost(id) != nil }
    var profilePhotoData: [ProfileID: Data] { application.profilePhotoData }
    var likeCounts: [UUID: Int] { application.likeCounts }
    var commentLikers: [UUID: Set<ProfileID>] { application.commentLikers }
    var likedPostIds: Set<UUID> { application.likedPostIds }
    var commentsByPost: [UUID: [Comment]] { application.commentsByPost }
    var connectedProfileIds: Set<ProfileID> { application.connectedProfileIds }
    var connectionIdsByProfile: [ProfileID: Set<ProfileID>] { application.connectionIdsByProfile }
    var profileDistances: [ProfileID: Int] { application.profileDistances }
    var profileIntroducers: [ProfileID: Set<ProfileID>] { application.profileIntroducers }
    var postErrorMessage: String? { application.postErrorMessage }
    var currentProfile: Profile? { application.currentProfile }
    var recentPeers: [NearbyPeer] { application.recentPeers }
    var radioStatus: [RadioService: String] { application.radioStatus }
    var nearbyEvents: [String] { application.nearbyEvents }
    func refreshNearby() { application.refreshNearby() }
    func setNearbyVisible(_ visible: Bool) { application.setNearbyVisible(visible) }

    var nearbyPeers: [NearbyPeer] { application.nearbyPeers }
    var incomingNearbyRequest: IncomingNearbyRequest? { application.incomingNearbyRequest }
    var nearbyErrorMessage: String? { application.transportError }
    func lastSyncDate(for profileId: ProfileID) -> Date? {
        application.lastSyncDate(for: profileId)
    }

    func requestSync() {
        application.requestSync()
    }

    func isConnected(to profileId: ProfileID) -> Bool {
        application.isConnected(to: profileId)
    }

    func connections(for profileId: ProfileID) -> [Profile] {
        application.connections(for: profileId)
    }

    func introducers(for profileId: ProfileID) -> [Profile] {
        application.introducers(for: profileId)
    }

    func profilePhoto(for profileId: ProfileID) -> Data? {
        application.profilePhoto(for: profileId)
    }

    func requestNearbyConnection(to peer: NearbyPeer) {
        application.requestNearbyConnection(to: peer)
    }

    func respondToNearbyRequest(accept: Bool) {
        application.respondToNearbyRequest(accept: accept)
    }

    func saveProfile(username: String, name: String, bio: String, imageData: Data?,
                     postVisibility: PostVisibility = .newProfileDefault) {
        application.saveProfile(username: username, name: name, bio: bio, imageData: imageData, postVisibility: postVisibility)
    }

    func updatePostVisibility(_ visibility: PostVisibility) {
        application.updatePostVisibility(visibility)
    }

    @discardableResult
    func updateProfile(bio: String, newImageData: Data?) -> Bool {
        application.updateProfile(bio: bio, newImageData: newImageData)
    }

    func retryLoading() {
        application.retryLoading()
    }

    @discardableResult
    func savePost(description: String, imageData: [Data], posterId: ProfileID) -> Bool {
        application.savePost(description: description, imageData: imageData, posterId: posterId)
    }

    var feedFailureMessage: String? { application.feedFailureMessage }
    var paginationFailed: Bool { application.paginationFailed }
    func retryFeed() { application.retryFeed() }
    func dismissFeedFailure() { application.dismissFeedFailure() }

    func reloadPosts() {
        application.reloadPosts()
    }

    func clearPostError() {
        application.clearPostError()
    }

    func toggleLike(postId: UUID, profileId: ProfileID, commentId: UUID? = nil) {
        application.toggleLike(postId: postId, profileId: profileId, commentId: commentId)
    }

    @discardableResult
    func addComment(to postId: UUID, body: String, authorId: ProfileID) -> Bool {
        application.addComment(to: postId, body: body, authorId: authorId)
    }

    func deletePost(_ post: Post) {
        application.deletePost(post)
    }

    func deleteComment(_ comment: Comment, currentProfileId: ProfileID) {
        application.deleteComment(comment, currentProfileId: currentProfileId)
    }

#if DEBUG
    func loadSampleData() {
        application.loadSampleData()
    }
#endif
}
