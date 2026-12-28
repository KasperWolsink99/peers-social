#if DEBUG
import Foundation

/// HTTP translation only: application actions, signing, storage and visibility
/// are handled by the same PeersApplication instance used by SwiftUI.
@MainActor
final class TestHTTPRouter {
    private let application: PeersApplication
    private let configuration: TestModeConfiguration

    init(application: PeersApplication, configuration: TestModeConfiguration) {
        self.application = application
        self.configuration = configuration
    }

    func handle(_ request: TestHTTPRequest) -> TestHTTPResponse {
        do {
            let allowed: [String: [String]] = [
                "/health": ["GET"], "/profile": ["GET", "POST"], "/profile/visibility": ["POST"],
                "/posts": ["POST"], "/test/posts": ["POST"], "/test/activity": ["POST"], "/test/feed": ["POST"], "/feed": ["GET"], "/peers": ["GET"],
                "/peers/connect": ["POST"], "/peers/respond": ["POST"], "/sync": ["POST"],
                "/posts/delete": ["POST"], "/comments": ["POST"],
                "/comments/delete": ["POST"], "/likes/toggle": ["POST"],
                "/test/storage": ["GET"], "/test/images": ["POST"],
                "/test/sync/export": ["POST"], "/test/sync/import": ["POST"],
                "/test/sync/inventory": ["GET"], "/test/sync/events": ["GET"]
            ]
            guard let methods = allowed[request.path] else {
                throw failure(404, "not_found", "No endpoint exists at this path.")
            }
            guard methods.contains(request.method) else {
                var response = TestHTTPResponse.failure(failure(405, "method_not_allowed", "Unsupported method for this endpoint."))
                response.headers["Allow"] = methods.joined(separator: ", ")
                return response
            }
            switch (request.method, request.path) {
            case ("GET", "/test/sync/events"):
                return try .json(configuration.syncEvents.events)
            case ("GET", "/health"):
                return try health()
            case ("GET", "/peers"):
                _ = try requireProfile()
                return try .json(PeersDTO(application: application))
            case ("POST", "/peers/connect"):
                _ = try requireProfile()
                let input: ConnectPeer = try decode(request)
                guard let peer = application.nearbyPeers.first(where: { $0.endpointId == input.endpointId }) else {
                    throw failure(404, "peer_not_found", "The endpoint is not discovered.")
                }
                switch peer.status {
                case .available, .connected, .failed: break
                default:
                    throw failure(409, "peer_busy", "The peer is not available for a connection request.")
                }
                application.requestNearbyConnection(to: peer)
                return try .json(ActionAccepted(), status: 202)
            case ("POST", "/peers/respond"):
                _ = try requireProfile()
                let input: RespondPeer = try decode(request)
                guard application.incomingNearbyRequest?.endpointId == input.endpointId else {
                    throw failure(409, "request_not_found", "No incoming request matches this endpoint.")
                }
                application.respondToNearbyRequest(accept: input.accept)
                return try .json(ActionAccepted(), status: 202)
            case ("POST", "/sync"):
                _ = try requireProfile()
                let _: EmptyInput = try decode(request)
                application.requestSync()
                return try .json(ActionAccepted(), status: 202)
            case ("GET", "/profile"):
                return try .json(ProfileEnvelope(profile: ProfileDTO(try requireProfile())))
            case ("POST", "/profile/visibility"):
                _ = try requireProfile()
                let input: UpdateVisibility = try decode(request)
                application.clearPostError()
                application.updatePostVisibility(input.postVisibility)
                try checkOperationError()
                return try .json(ProfileEnvelope(profile: ProfileDTO(try requireProfile())))
            case ("POST", "/profile"):
                try requireAvailable()
                guard application.currentProfile == nil else {
                    throw failure(409, "profile_exists", "This instance already has a profile.")
                }
                let input: CreateProfile = try decode(request)
                application.clearPostError()
                guard TextLimit.username.accepts(input.username), TextLimit.name.accepts(input.name),
                      TextLimit.bio.accepts(input.bio ?? "") else {
                    throw failure(400, "invalid_profile", "Provide a username and name within the profile text limits.")
                }
                let preparedImage = try input.imageBase64.map {
                    try prepareImage($0, crop: input.imageCrop, frame: .profile)
                }
                application.saveProfile(username: input.username, name: input.name,
                                        bio: input.bio ?? "", imageData: preparedImage,
                                        postVisibility: input.postVisibility ?? .newProfileDefault)
                guard let profile = application.currentProfile else {
                    throw failure(profileError == ImagePolicy.invalidMessage ? 400 : 500, profileError == ImagePolicy.invalidMessage ? "invalid_image" : "profile_creation_failed", profileError ?? "The application could not create the profile.")
                }
                try checkOperationError()
                return try .json(ProfileEnvelope(profile: ProfileDTO(profile)), status: 201)
            case ("POST", "/posts"), ("POST", "/test/posts"):
                let profile = try requireProfile()
                let input: CreatePost = try decode(request)
                guard (1...Post.maximumImages).contains(input.imagesBase64.count) else {
                    throw failure(400, "invalid_json", "Choose between one and five pictures.")
                }
                let crops = input.imageCrops ?? []
                guard crops.count == input.imagesBase64.count else {
                    throw failure(400, "invalid_image", ImagePolicy.invalidMessage)
                }
                application.clearPostError()
                guard TextLimit.description.accepts(input.description) else {
                    throw failure(400, "invalid_description", "Description is too long.")
                }
                var time: Date?
                if request.path == "/test/posts" {
                    let timestamp: TestTimestamp = try decode(request)
                    time = Date(timeIntervalSince1970: Double(timestamp.createdAt) / 1000)
                }
                let preparedImages = try zip(input.imagesBase64, crops).map {
                    try prepareImage($0.0, crop: $0.1, frame: .post)
                }
                guard application.savePost(description: input.description, imageData: preparedImages,
                                           posterId: profile.id, createdAt: time),
                      let post = application.lastCreated else {
                    throw failure(application.postErrorMessage == ImagePolicy.invalidMessage ? 400 : 500, application.postErrorMessage == ImagePolicy.invalidMessage ? "invalid_image" : "post_creation_failed", application.postErrorMessage ?? "The application could not create the post.")
                }
                return try .json(PostEnvelope(post: PostDTO(post, image: application.testImage)), status: 201)
            case ("POST", "/posts/delete"):
                let profile = try requireProfile()
                let input: EntityID = try decode(request)
                guard let post = application.visiblePost(input.id) else {
                    throw failure(404, "not_found", "Post not found.")
                }
                guard post.posterId == profile.id else {
                    throw failure(409, "not_author", "Only the author can delete this post.")
                }
                application.clearPostError()
                application.deletePost(post)
                try checkOperationError()
                return try .json(["deleted": true])
            case ("POST", "/comments"):
                let profile = try requireProfile()
                let input: CreateComment = try decode(request)
                guard application.visiblePost(input.postId) != nil else {
                    throw failure(404, "not_found", "Post not found.")
                }
                application.clearPostError()
                guard application.addComment(to: input.postId, body: input.body, authorId: profile.id),
                      let comment = application.commentsByPost[input.postId]?.last else {
                    try checkOperationError()
                    throw failure(400, "invalid_comment", "Enter 1 to \(TextLimit.comment.rawValue) characters.")
                }
                return try .json(["comment": comment], status: 201)
            case ("POST", "/comments/delete"):
                let profile = try requireProfile()
                let input: EntityID = try decode(request)
                guard let comment = try application.testComment(input.id) else {
                    throw failure(404, "not_found", "Comment not found.")
                }
                guard comment.authorId == profile.id else {
                    throw failure(409, "not_author", "Only the author can delete this comment.")
                }
                application.clearPostError()
                application.deleteComment(comment, currentProfileId: profile.id)
                try checkOperationError()
                return try .json(["deleted": true])
            case ("POST", "/likes/toggle"):
                let profile = try requireProfile()
                let input: LikeTarget = try decode(request)
                guard application.visiblePost(input.id) != nil else {
                    throw failure(404, "not_found", "Post not found.")
                }
                if let id = input.commentId, try application.testComment(id)?.postId != input.id {
                    throw failure(404, "not_found", "Comment not found.")
                }
                application.clearPostError()
                let liked = application.toggleLike(postId: input.id, profileId: profile.id, commentId: input.commentId)
                try checkOperationError()
                return try .json(["liked": liked])
            case ("GET", "/test/storage"):
                _ = try requireProfile()
                return try .json(application.testStorageSnapshot())
            case ("POST", "/test/images"):
                _ = try requireProfile()
                let input: PostImage = try decode(request)
                guard input.hash.count == 32 else { throw failure(400, "invalid_json", "Invalid image hash.") }
                let file = configuration.directory.appendingPathComponent("Images")
                    .appendingPathComponent(input.fileName)
                return try .json(["exists": FileManager.default.fileExists(atPath: file.path)])
            case ("GET", "/test/sync/inventory"):
                _ = try requireProfile()
                return try .json(application.testInventory())
            case ("POST", "/test/sync/export"):
                _ = try requireProfile()
                let input: ExportBundle = try decode(request)
                return try .json(application.exportTestBundle(for: input.recipientId,
                                                              inventory: input.inventory ?? NearbySyncInventory()))
            case ("POST", "/test/sync/import"):
                _ = try requireProfile()
                let bundle: NearbySyncBundle = try decode(request)
                application.clearPostError()
                guard application.importTestBundle(bundle) else {
                    try checkOperationError()
                    throw failure(500, "sync_failed", "Could not apply sync bundle.")
                }
                try checkOperationError()
                return try .json(["applied": true])
            case ("POST", "/test/activity"):
                _ = try requireProfile()
                let input: ActivityInput = try decode(request)
                switch input.action {
                case .snapshot: break
                case .visit: try application.markActivitySeen(application.activity.latest)
                case .feed: try application.closePostBatch()
                }
                let snapshot = application.activity
                return try .json(ActivityResponse(unseen: snapshot.unseen, items: snapshot.items.map {
                    ActivityResponse.Item(kind: $0.latest.kind, count: $0.count)
                }))
            case ("POST", "/test/feed"):
                _ = try requireProfile()
                let input: FeedInput = try decode(request)
                application.clearPostError()
                let previousFailure = application.feedFailureID
                switch input.action {
                case .snapshot: break
                case .failNextRead: try Data().write(to: configuration.feedFailure, options: .atomic)
                case .retry: application.retryFeed()
                case .dismiss: application.dismissFeedFailure()
                case .more: application.more()
                case .moreGroups: application.more(grouped: true)
                case .expand, .collapse:
                    guard let group = application.groups.values.first(where: { $0.batch.id == input.batchId }) else {
                        throw failure(400, "invalid_json", "Unknown batch.")
                    }
                    application.expandBatch(group.batch.id, limit: input.action == .collapse ? 3 : group.rows.count + 10)
                case .reading: application.trackReading(true)
                case .top: application.trackReading(false)
                case .showNew: application.showNewPosts()
                case .received: application.sortFeed(.received)
                case .created: application.sortFeed(.created)
                }
                try checkFeedError(since: previousFailure)
                guard application.feed.map({ $0.post.id }) == application.posts.map(\.id) else {
                    throw failure(500, "application_error", "Cursor and visible posts disagree.")
                }
                let entries = application.feed.map { row in
                    let id = row.post.id
                    return FeedSnapshot.Entry(id: id, batchId: row.batch?.id ?? "", createdAt: row.post.createdAt, receivedAt: row.receivedAt,
                                              likeCount: application.likeCounts[id] ?? 0,
                                              commentCount: application.commentsByPost[id]?.count ?? 0)
                }
                let timeline = application.timeline.map { row in
                    let group = application.groups[row.post.id]
                    return FeedSnapshot.Card(id: row.post.id, batchId: group?.batch.id ?? "",
                                             count: group?.count ?? 1, thumbnails: group?.thumbnails.count ?? 0)
                }
                return try .json(FeedSnapshot(timeline: timeline, sort: application.feedSort, hasNewPosts: application.hasNewPosts,
                                              canRetry: application.feedFailureMessage != nil, posts: entries))
            case ("GET", "/feed"):
                _ = try requireProfile()
                application.clearPostError()
                let previousFailure = application.feedFailureID
                application.reloadPosts()
                try checkFeedError(since: previousFailure)
                return try .json(FeedEnvelope(posts: application.posts.map {
                    PostDTO($0, image: application.testImage)
                }))
            default:
                throw failure(404, "not_found", "No endpoint exists at this path.")
            }
        } catch let error as TestHTTPFailure {
            return .failure(error)
        } catch {
            return .failure(failure(500, "internal_error", "Could not encode the application result."))
        }
    }

    private func health() throws -> TestHTTPResponse {
        let state: String
        let ready: Bool
        switch application.profileState {
        case .loading: state = "loading"; ready = false
        case .needsProfile: state = "needsProfile"; ready = true
        case .ready: state = "ready"; ready = true
        case .failed: state = "failed"; ready = false
        }
        return try .json(HealthResponse(apiVersion: 1, runID: configuration.runID,
                                        ready: ready, profileState: state, error: profileError,
                                        peerTransport: configuration.peerTransport), status: ready ? 200 : 503)
    }

    private var profileError: String? {
        switch application.profileState {
        case .failed(let message): return message
        case .needsProfile(let message): return message
        default: return nil
        }
    }

    private func requireAvailable() throws {
        switch application.profileState {
        case .loading: throw failure(503, "not_ready", "The application is loading.")
        case .failed(let message): throw failure(503, "application_failed", message)
        default: break
        }
    }

    private func requireProfile() throws -> Profile {
        try requireAvailable()
        guard let profile = application.currentProfile else {
            throw failure(409, "profile_required", "Create a profile first.")
        }
        return profile
    }

    private func checkFeedError(since previousFailure: UUID?) throws {
        try checkOperationError()
        if application.feedFailureID != previousFailure, let message = application.feedFailureMessage {
            throw failure(500, "application_error", message)
        }
    }

    private func checkOperationError() throws {
        if let message = application.postErrorMessage {
            throw failure(500, "application_error", message)
        }
    }

    private func decode<T: Decodable>(_ request: TestHTTPRequest) throws -> T {
        let type = request.headers["content-type"]?.split(separator: ";").first?
            .trimmingCharacters(in: .whitespaces).lowercased()
        guard type == "application/json" else {
            throw failure(415, "json_required", "Use Content-Type: application/json.")
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            return try decoder.decode(T.self, from: request.body)
        } catch {
            throw failure(400, "invalid_json", "Invalid JSON fields, visibility value, or base64 data.")
        }
    }

    private func failure(_ status: Int, _ code: String, _ message: String) -> TestHTTPFailure {
        TestHTTPFailure(status: status, code: code, message: message)
    }

    private func prepareImage(_ data: Data, crop: CropDTO?, frame: ImagePolicy.Frame) throws -> Data {
        guard let crop else { throw failure(400, "invalid_image", ImagePolicy.invalidMessage) }
        do {
            return try ImagePolicy.prepare(data, frame: frame, crop: ImagePolicy.Crop(
                left: crop.left, top: crop.top, width: crop.width, height: crop.height))
        } catch {
            throw failure(400, "invalid_image", ImagePolicy.invalidMessage)
        }
    }
}

// Explicit DTOs keep the HTTP contract independent of Swift's synthesized wire
// encoding and private signing details. Data uses JSON base64; dates use Unix ms.
private struct LikeTarget: Decodable { let id: UUID; let commentId: UUID? }
private struct EntityID: Decodable { let id: UUID }
private struct CreateComment: Decodable { let postId: UUID; let body: String }
private struct ExportBundle: Decodable {
    let recipientId: ProfileID
    let inventory: NearbySyncInventory?
}

private struct UpdateVisibility: Decodable { let postVisibility: PostVisibility }

private struct CropDTO: Decodable {
    let left: Double
    let top: Double
    let width: Double
    let height: Double
}

private struct CreateProfile: Decodable {
    let username: String
    let name: String
    let bio: String?
    let imageBase64: Data?
    let imageCrop: CropDTO?
    let postVisibility: PostVisibility?
}

private struct CreatePost: Decodable {
    let description: String
    let imagesBase64: [Data]
    let imageCrops: [CropDTO]?
}

private struct HealthResponse: Encodable {
    let apiVersion: Int
    let runID: String
    let ready: Bool
    let profileState: String
    let error: String?
    let peerTransport: String
}

private struct ProfileDTO: Encodable {
    let id: String
    let username: String
    let name: String
    let bio: String
    let postVisibility: Int

    init(_ profile: Profile) {
        id = profile.id
        username = profile.username
        name = profile.name
        bio = profile.bio
        postVisibility = profile.postVisibility.rawValue
    }
}

private struct PostDTO: Encodable {
    let id: UUID
    let posterId: String
    let description: String
    let postVisibility: PostVisibility
    struct ImageDTO: Encodable {
        let hash: Data
        let imageBase64: Data?
    }
    let images: [ImageDTO]
    let createdAt: Date

    init(_ post: Post, image: (PostImage) -> Data?) {
        id = post.id
        posterId = post.posterId
        description = post.description
        postVisibility = post.postVisibility
        images = post.images.map { ImageDTO(hash: $0.hash, imageBase64: image($0)) }
        createdAt = post.createdAt
    }
}

private struct ProfileEnvelope: Encodable { let profile: ProfileDTO }
private struct TestTimestamp: Decodable { let createdAt: Int64 }
private struct ActivityInput: Decodable {
    enum Action: String, Decodable { case snapshot, visit, feed }
    let action: Action
}

private struct ActivityResponse: Encodable {
    struct Item: Encodable {
        let kind: String
        let count: Int
    }
    let unseen: Bool
    let items: [Item]
}

private struct FeedInput: Decodable {
    enum Action: String, Decodable { case snapshot, more, moreGroups, expand, collapse, received, created, reading, top, showNew, failNextRead, retry, dismiss }
    let action: Action
    let batchId: String?
}
private struct FeedSnapshot: Encodable {
    struct Card: Encodable {
        let id: UUID
        let batchId: String
        let count: Int
        let thumbnails: Int
    }
    let timeline: [Card]
    struct Entry: Encodable {
        let id: UUID
        let batchId: String
        let createdAt: Date
        let receivedAt: Date
        let likeCount: Int
        let commentCount: Int
    }
    let sort: FeedSort
    let hasNewPosts: Bool
    let canRetry: Bool
    let posts: [Entry]
}
private struct PostEnvelope: Encodable { let post: PostDTO }
private struct FeedEnvelope: Encodable { let posts: [PostDTO] }
private struct ConnectPeer: Decodable { let endpointId: String }
private struct RespondPeer: Decodable { let endpointId: String; let accept: Bool }
private struct EmptyInput: Decodable {}
private struct ActionAccepted: Encodable { let accepted = true }

private struct PeersDTO: Encodable {
    let peers: [PeerDTO]
    let incomingRequest: IncomingDTO?
    let error: String?

    @MainActor init(application: PeersApplication) {
        peers = application.nearbyPeers.map { PeerDTO(peer: $0, lastSyncAt: application.lastSyncDate(for: $0.profileId)) }
        incomingRequest = application.incomingNearbyRequest.map {
            IncomingDTO(endpointId: $0.endpointId, profileId: $0.profileId, username: $0.username)
        }
        error = application.nearbyErrorMessage
    }
}
private struct IncomingDTO: Encodable { let endpointId: String; let profileId: String; let username: String }
private struct PeerDTO: Encodable {
    let endpointId: String
    let profileId: String
    let username: String
    let status: String
    let error: String?
    let lastSyncAt: Date?

    init(peer: NearbyPeer, lastSyncAt: Date?) {
        endpointId = peer.endpointId; profileId = peer.profileId; username = peer.username
        self.lastSyncAt = lastSyncAt
        var message: String?
        switch peer.status {
        case .available: status = "available"
        case .requesting: status = "requesting"
        case .authenticating: status = "authenticating"
        case .syncing: status = "syncing"
        case .connected: status = "connected"
        case .failed(let value): status = "failed"; message = value
        }
        error = message
    }
}
#endif
