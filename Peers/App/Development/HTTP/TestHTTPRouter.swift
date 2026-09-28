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
                "/health": ["GET"], "/profile": ["GET", "POST"],
                "/posts": ["POST"], "/feed": ["GET"], "/peers": ["GET"],
                "/peers/connect": ["POST"], "/peers/respond": ["POST"], "/sync": ["POST"]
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
            case ("POST", "/profile"):
                try requireAvailable()
                guard application.currentProfile == nil else {
                    throw failure(409, "profile_exists", "This instance already has a profile.")
                }
                let input: CreateProfile = try decode(request)
                application.clearPostError()
                application.saveProfile(username: input.username, name: input.name,
                                        bio: input.bio ?? "", imageData: input.imageBase64,
                                        postVisibility: input.postVisibility ?? .friends)
                guard let profile = application.currentProfile else {
                    throw failure(500, "profile_creation_failed", profileError ?? "The application could not create the profile.")
                }
                try checkOperationError()
                return try .json(ProfileEnvelope(profile: ProfileDTO(profile)), status: 201)
            case ("POST", "/posts"):
                let profile = try requireProfile()
                let input: CreatePost = try decode(request)
                application.clearPostError()
                guard application.savePost(description: input.description, imageData: input.imageBase64,
                                           posterId: profile.id),
                      let post = application.posts.first else {
                    throw failure(500, "post_creation_failed", application.postErrorMessage ?? "The application could not create the post.")
                }
                // savePost inserts the newly created post at the front, synchronously.
                return try .json(PostEnvelope(post: PostDTO(post, imageData: application.postImages[post.imageId])), status: 201)
            case ("GET", "/feed"):
                _ = try requireProfile()
                application.clearPostError()
                application.reloadPosts()
                try checkOperationError()
                return try .json(FeedEnvelope(posts: application.posts.map {
                    PostDTO($0, imageData: application.postImages[$0.imageId])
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
            return try JSONDecoder().decode(T.self, from: request.body)
        } catch {
            throw failure(400, "invalid_json", "Invalid JSON fields, visibility value, or base64 data.")
        }
    }

    private func failure(_ status: Int, _ code: String, _ message: String) -> TestHTTPFailure {
        TestHTTPFailure(status: status, code: code, message: message)
    }
}

// Explicit DTOs keep the HTTP contract independent of Swift's synthesized wire
// encoding and private signing details. Data uses JSON base64; dates use Unix ms.
private struct CreateProfile: Decodable {
    let username: String
    let name: String
    let bio: String?
    let imageBase64: Data?
    let postVisibility: PostVisibility?
}

private struct CreatePost: Decodable {
    let description: String
    let imageBase64: Data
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
    let imageId: UUID
    let imageBase64: Data?
    let createdAt: Date

    init(_ post: Post, imageData: Data?) {
        id = post.id
        posterId = post.posterId
        description = post.description
        imageId = post.imageId
        imageBase64 = imageData
        createdAt = post.createdAt
    }
}

private struct ProfileEnvelope: Encodable { let profile: ProfileDTO }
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
