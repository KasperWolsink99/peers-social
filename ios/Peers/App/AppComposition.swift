import Foundation

/// The production composition root. A harness can construct PeersApplication with
/// its own repositories, key store, clock, scheduler, metadata, and transport.
@MainActor
enum AppComposition {
#if DEBUG
    // Retained for the app lifetime; no listener exists without explicit opt-in.
    private static var testServer: TestHTTPServer?
#endif
    static func makeAppState() -> AppState {
#if DEBUG
        if ProcessInfo.processInfo.environment["PEERS_TEST_MODE"] == "1" {
            do {
                let configuration = try TestModeConfiguration()
                let application = TestModeComposition.makeApplication(configuration: configuration)
                let state = AppState(application: application, automaticFeedEffects: false)
                let server = try TestHTTPServer(state: state, configuration: configuration)
                testServer = server
                server.start()
                return state
            } catch {
                // Fail closed: a bad test launch must never open production storage.
                fatalError("Test-mode startup failed: \(error)")
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--reset-state") {
            do {
                try resetLocalState()
            } catch {
                // Never start with partially reset storage or an old identity.
                fatalError("Local-state reset failed: \(error)")
            }
        }
#endif
        return AppState(application: makeApplication())
    }

    static func makeApplication() -> PeersApplication {
        let clock = SystemApplicationClock()
        let syncEngine = SyncEngine(
            transport: NearbyTransport(serviceID: "com.example.peers"),
            clock: clock,
            scheduler: RunLoopSyncScheduler(),
            metadata: UserDefaultsSyncMetadataStore(defaults: .standard)
        )
        let application = PeersApplication(
            syncEngine: syncEngine,
            identityService: IdentityService(keyStore: KeychainPrivateKeyStore()),
            clock: clock,
            makeRepositories: {
                let directory = try storageDirectory()
                let database = try DatabaseManager(directory: directory).connection
                return ApplicationRepositories(
                    profiles: ProfileRepository(database: database),
                    posts: PostRepository(database: database, imageDirectory:
                        directory.appendingPathComponent("Images", isDirectory: true)),
                    photos: ProfilePhotoRepository(database: database, imageDirectory:
                        directory.appendingPathComponent("ProfilePhotos", isDirectory: true)),
                    interactions: InteractionRepository(database: database),
                    connections: ConnectionRepository(database: database)
                )
            }
        )
#if DEBUG
        application.loadFixtures = { repositories, factory in
            try FixtureLoader.load(
                profileRepository: repositories.profiles,
                postRepository: repositories.posts,
                interactionRepository: repositories.interactions,
                connectionRepository: repositories.connections,
                profilePhotoRepository: repositories.photos,
                currentFactory: factory
            )
        }
#endif
        return application
    }

    private static func storageDirectory() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        return support.appendingPathComponent("Peers", isDirectory: true)
    }

#if DEBUG
    private static func resetLocalState() throws {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else {
            fatalError("Cannot reset local state without an app bundle identifier")
        }
        let directory = try storageDirectory()
        if FileManager.default.fileExists(atPath: directory.path) {
            // Includes SQLite sidecar files and both image directories.
            try FileManager.default.removeItem(at: directory)
        }
        try KeychainPrivateKeyStore().delete()
        UserDefaults.standard.removePersistentDomain(forName: bundleIdentifier)
    }
#endif
}
