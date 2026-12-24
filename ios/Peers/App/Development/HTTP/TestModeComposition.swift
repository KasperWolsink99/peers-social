#if DEBUG
import Foundation

struct TestModeConfiguration {
    let port: UInt16
    let runID = UUID().uuidString
    let directory: URL
    var feedFailure: URL { directory.appendingPathComponent("fail-next-feed-read") }
    let socket: SocketTransportConfiguration?
    let syncTiming: SyncTiming
    let syncEvents = TestSyncEvents()
    var peerTransport: String { socket == nil ? "disabled" : "socket" }

    init() throws {
        let value = ProcessInfo.processInfo.environment["PEERS_TEST_HTTP_PORT"] ?? "8765"
        guard let port = UInt16(value), port > 0 else {
            throw NSError(domain: "PeersTestMode", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "PEERS_TEST_HTTP_PORT must be 1...65535"])
        }
        self.port = port
        let environment = ProcessInfo.processInfo.environment
        func seconds(_ key: String, default defaultValue: TimeInterval) throws -> TimeInterval {
            guard let raw = environment[key] else { return defaultValue }
            guard let value = TimeInterval(raw), value.isFinite, value > 0 else {
                throw NSError(domain: "PeersTestMode", code: 4, userInfo:
                    [NSLocalizedDescriptionKey: "\(key) must be a finite positive number of seconds"])
            }
            return value
        }
        syncTiming = try SyncTiming(
            debounce: seconds("PEERS_TEST_SYNC_DEBOUNCE", default: 5),
            maximumWait: seconds("PEERS_TEST_SYNC_MAXIMUM_WAIT", default: 30),
            fallbackInterval: seconds("PEERS_TEST_SYNC_FALLBACK", default: 15 * 60),
            inactivity: seconds("PEERS_TEST_SYNC_INACTIVITY", default: 30))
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
        // The launcher can preserve a UUID namespace for an explicit restart test.
        // Never accept a caller-supplied filesystem path.
        let namespace = environment["PEERS_TEST_NAMESPACE"] ?? UUID().uuidString.lowercased()
        guard let namespaceID = UUID(uuidString: namespace),
              namespaceID.uuidString.lowercased() == namespace else {
            throw NSError(domain: "PeersTestMode", code: 5, userInfo:
                [NSLocalizedDescriptionKey: "PEERS_TEST_NAMESPACE must be a canonical UUID."])
        }
        directory = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("PeersHTTPTests", isDirectory: true)
            .appendingPathComponent(namespace, isDirectory: true)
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
        let engine = SyncEngine(transport: transport, clock: clock,
                                scheduler: RunLoopSyncScheduler(), metadata: TestSyncMetadata(),
                                timing: configuration.syncTiming)
        engine.didStartSync = { endpoint, reason in
            configuration.syncEvents.record(endpoint: endpoint, kind: "started", reason: reason.rawValue)
        }
        engine.didCompleteSync = { endpoint, succeeded in
            configuration.syncEvents.record(endpoint: endpoint, kind: "completed", succeeded: succeeded)
        }
        return PeersApplication(
            syncEngine: engine,
            identityService: IdentityService(keyStore: TestFileKeyStore(
                url: directory.appendingPathComponent("identity.key"))),
            clock: clock,
            makeRepositories: {
                let database = try DatabaseManager(directory: directory).connection
                let interactions = InteractionRepository(database: database)
                interactions.beforeFeedCommentRead = {
                    let marker = configuration.feedFailure
                    if FileManager.default.fileExists(atPath: marker.path) {
                        try FileManager.default.removeItem(at: marker)
                        throw NSError(domain: "PeersTestMode", code: 5,
                                      userInfo: [NSLocalizedDescriptionKey: "Injected feed read failure"])
                    }
                }
                return ApplicationRepositories(
                    profiles: ProfileRepository(database: database),
                    posts: PostRepository(database: database, imageDirectory:
                        directory.appendingPathComponent("Images", isDirectory: true)),
                    photos: ProfilePhotoRepository(database: database, imageDirectory:
                        directory.appendingPathComponent("ProfilePhotos", isDirectory: true)),
                    interactions: interactions,
                    connections: ConnectionRepository(database: database))
            })
    }

}

/// Bounded, per-launch diagnostics, only wired into explicitly enabled test mode.
final class TestSyncEvents {
    struct Event: Encodable {
        let sequence: Int
        let endpointId: PeerEndpointID
        let kind: String
        let reason: String?
        let succeeded: Bool?
        let timestamp: TimeInterval
    }
    private(set) var events: [Event] = []
    private var sequence = 0

    func clear() {
        events.removeAll()
        sequence = 0
    }

    func record(endpoint: PeerEndpointID, kind: String, reason: String? = nil, succeeded: Bool? = nil) {
        sequence += 1
        events.append(Event(sequence: sequence, endpointId: endpoint, kind: kind,
                            reason: reason, succeeded: succeeded,
                            timestamp: ProcessInfo.processInfo.systemUptime))
        if events.count > 1000 { events.removeFirst(events.count - 1000) }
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
