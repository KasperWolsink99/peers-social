#if DEBUG
import Foundation
import SQLite

struct TestModeConfiguration {
    let port: UInt16
    let runID = UUID().uuidString
    let directory: URL
    let socket: SocketTransportConfiguration?
    var peerTransport: String { socket == nil ? "disabled" : "socket" }

    init() throws {
        let value = ProcessInfo.processInfo.environment["PEERS_TEST_HTTP_PORT"] ?? "8765"
        guard let port = UInt16(value), port > 0 else {
            throw NSError(domain: "PeersTestMode", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "PEERS_TEST_HTTP_PORT must be 1...65535"])
        }
        self.port = port
        let environment = ProcessInfo.processInfo.environment
        let relayKeys = ["PEERS_TEST_RELAY_HOST", "PEERS_TEST_RELAY_PORT",
                         "PEERS_TEST_RELAY_TOKEN", "PEERS_TEST_ENDPOINT"]
        if relayKeys.contains(where: { environment[$0] != nil }) {
            guard let host = environment[relayKeys[0]], !host.isEmpty,
                  let rawPort = environment[relayKeys[1]], let relayPort = UInt16(rawPort), relayPort > 0,
                  let token = environment[relayKeys[2]], !token.isEmpty,
                  let endpoint = environment[relayKeys[3]], !endpoint.isEmpty else {
                throw NSError(domain: "PeersTestMode", code: 3, userInfo: [NSLocalizedDescriptionKey:
                    "Socket mode requires relay host, valid port, token and endpoint."])
            }
            socket = SocketTransportConfiguration(host: host, port: relayPort, endpoint: endpoint, token: token)
        } else { socket = nil }
        // A new namespace every launch, never a caller-supplied production path.
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PeersHTTPTests", isDirectory: true)
            .appendingPathComponent(runID, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}

@MainActor
enum TestModeComposition {
    static func makeApplication(configuration: TestModeConfiguration) -> PeersApplication {
        let directory = configuration.directory
        let clock = SystemApplicationClock()
        let transport: PeerTransport
        if let socket = configuration.socket { transport = SocketTestTransport(configuration: socket) }
        else { transport = DisabledTestTransport() }
        return PeersApplication(
            syncEngine: SyncEngine(transport: transport, clock: clock,
                                   scheduler: RunLoopSyncScheduler(), metadata: TestSyncMetadata()),
            identityService: IdentityService(keyStore: TestFileKeyStore(
                url: directory.appendingPathComponent("identity.key"))),
            clock: clock,
            makeRepositories: {
                if ProcessInfo.processInfo.environment["PEERS_TEST_LEGACY_SCHEMA"] == "5",
                   !FileManager.default.fileExists(atPath: directory.appendingPathComponent("peers.sqlite3").path) {
                    try seedLegacyDatabase(directory: directory)
                }
                let database = try DatabaseManager(directory: directory).connection
                return ApplicationRepositories(
                    profiles: ProfileRepository(database: database),
                    posts: PostRepository(database: database, imageDirectory:
                        directory.appendingPathComponent("Images", isDirectory: true)),
                    photos: ProfilePhotoRepository(database: database, imageDirectory:
                        directory.appendingPathComponent("ProfilePhotos", isDirectory: true)),
                    interactions: InteractionRepository(database: database),
                    connections: ConnectionRepository(database: database))
            })
    }

    /// Reconstruct the pre-deletion schema in this run's isolated directory, then
    /// close it before normal application bootstrap performs the real migration.
    private static func seedLegacyDatabase(directory: URL) throws {
        let identity = try IdentityService(keyStore: TestFileKeyStore(
            url: directory.appendingPathComponent("identity.key"))).createIdentity()
        let factory = SignedEntityFactory(identity: identity)
        let database = try DatabaseManager(directory: directory).connection
        let profiles = ProfileRepository(database: database)
        let posts = PostRepository(database: database, imageDirectory: directory.appendingPathComponent("Images"))
        let interactions = InteractionRepository(database: database)
        let profile = try factory.profile(username: "legacy", name: "Legacy Author", bio: "Before upgrade")
        let image = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")!
        let post = try factory.post(description: "Existing post", imageData: image)
        let comment = try factory.comment(postId: post.id, body: "Existing comment")
        let removed = try factory.comment(postId: post.id, body: "Previously deleted comment")
        let like = try factory.like(postId: post.id, isLiked: true, sequence: 1)
        let signature = try identity.sign(SignedEntityPayload.deletion(
            entityKind: .comment, entityId: removed.id, authorId: profile.id,
            sequence: 1, formatVersion: 2))
        let deletion = DeletionTombstone(entityKind: .comment, entityId: removed.id,
                                        authorId: profile.id, deletedAt: nil, sequence: 1,
                                        formatVersion: 2, signature: signature)
        try profiles.saveCurrent(profile)
        try posts.saveImage(image, id: post.imageId)
        try posts.save(post)
        try interactions.addComment(comment)
        try interactions.save(like)
        try interactions.applyDeletion(deletion)
        try database.transaction {
            try database.execute("""
                ALTER TABLE deletions RENAME TO currentDeletions;
                CREATE TABLE deletions (
                    entityKind TEXT NOT NULL, entityId TEXT NOT NULL, authorId TEXT NOT NULL,
                    sequence INTEGER NOT NULL, formatVersion INTEGER NOT NULL, signature BLOB NOT NULL,
                    PRIMARY KEY (entityKind, entityId)
                );
                INSERT INTO deletions SELECT entityKind, entityId, authorId, sequence, formatVersion, signature
                    FROM currentDeletions;
                DROP TABLE currentDeletions;
                PRAGMA user_version = 5;
                """)
        }
        struct Fixture: Encodable {
            let bundle: NearbySyncBundle
            let deletion: DeletionTombstone
        }
        let fixture = Fixture(bundle: NearbySyncBundle(
            profiles: [profile], posts: [post], images: [NearbySyncImage(id: post.imageId, data: image)],
            profilePhotos: [], likes: [like], comments: [comment, removed], deletions: []
        ), deletion: deletion)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try encoder.encode(fixture).write(to: directory.appendingPathComponent("legacy-fixture.json"))
    }
}

private struct TestFileKeyStore: PrivateKeyStore {
    let url: URL
    func save(_ data: Data) throws { try data.write(to: url, options: .atomic) }
    func load() throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }
}

private final class TestSyncMetadata: SyncMetadataStore {
    private var dates: [ProfileID: Date] = [:]
    func lastSyncDate(for profileId: ProfileID) -> Date? { dates[profileId] }
    func setLastSyncDate(_ date: Date, for profileId: ProfileID) { dates[profileId] = date }
}

/// Local HTTP tests do not discover or connect to real devices.
private final class DisabledTestTransport: PeerTransport {
    weak var delegate: PeerTransportDelegate?
    func start(context: Data) {}
    func stop() {}
    func disconnect(from endpoint: PeerEndpointID) {}
    func requestConnection(to endpoint: PeerEndpointID, using context: Data,
                           completion: @escaping (Error?) -> Void) { completion(disabledError) }
    func send(_ data: Data, to endpoint: PeerEndpointID,
              completion: @escaping (Error?) -> Void) { completion(disabledError) }
    private var disabledError: Error {
        NSError(domain: "PeersTestMode", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Peer transport is disabled in local HTTP tests."])
    }
}
#endif
