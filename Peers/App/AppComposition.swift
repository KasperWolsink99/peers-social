import Foundation

/// The production composition root. A harness can construct PeersApplication with
/// its own repositories, key store, clock, scheduler, metadata, and transport.
@MainActor
enum AppComposition {
    static func makeAppState() -> AppState {
        AppState(application: makeApplication())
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
                let support = try FileManager.default.url(
                    for: .applicationSupportDirectory, in: .userDomainMask,
                    appropriateFor: nil, create: true
                )
                let directory = support.appendingPathComponent("Peers", isDirectory: true)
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
}
