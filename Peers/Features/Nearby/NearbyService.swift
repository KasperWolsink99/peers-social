import Combine
import Foundation
import NearbyConnections

struct NearbyPeer: Identifiable {
    enum Status: Equatable {
        case available
        case requesting
        case authenticating
        case syncing
        case connected
        case failed(String)
    }

    let endpointId: EndpointID
    let profileId: ProfileID
    let username: String
    var status: Status

    var id: EndpointID { endpointId }
}

struct IncomingNearbyRequest: Identifiable {
    let endpointId: EndpointID
    let profileId: ProfileID
    let username: String

    var id: EndpointID { endpointId }
}

final class NearbyService: NSObject, ObservableObject {
    @Published private(set) var peers: [NearbyPeer] = []
    @Published private(set) var incomingRequest: IncomingNearbyRequest?
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastSyncDates: [ProfileID: Date] = [:]

    var didEstablishConnection: ((Profile, ProfileConnection, ProfileConnection) -> Void)?
    var isExistingConnection: ((ProfileID) -> Bool)?
    var makeSyncGraph: (() -> NearbySyncGraph?)?
    var didReceiveSyncGraph: ((NearbySyncGraph) -> Bool)?
    var makeSyncBundle: ((ProfileID) -> NearbySyncBundle?)?
    var didReceiveSyncBundle: ((NearbySyncBundle) -> Bool)?

    private static let serviceId = "com.example.peers"
    private static let protocolVersion = 7
    private static let automaticSyncInterval: TimeInterval = 15 * 60
    private static let lastSyncDefaultsPrefix = "nearby.lastSuccessfulSync."

    private var currentProfile: Profile?
    private var entityFactory: SignedEntityFactory?
    private var connectionManager: ConnectionManager?
    private var advertiser: Advertiser?
    private var discoverer: Discoverer?
    private var pendingIncomingHandlers: [EndpointID: (Bool) -> Void] = [:]
    private var sessions: [EndpointID: Session] = [:]
    private var incomingTransfers: [EndpointID: [UUID: IncomingTransfer]] = [:]
    private var syncTimers: [EndpointID: Timer] = [:]

    func start(profile: Profile, factory: SignedEntityFactory) {
        stop()

#if targetEnvironment(simulator)
        errorMessage = "Nearby connections require a physical device."
        return
#else
        currentProfile = profile
        entityFactory = factory

        let manager = ConnectionManager(serviceID: Self.serviceId, strategy: .cluster)
        manager.delegate = self
        let advertiser = Advertiser(connectionManager: manager)
        advertiser.delegate = self
        let discoverer = Discoverer(connectionManager: manager)
        discoverer.delegate = self

        connectionManager = manager
        self.advertiser = advertiser
        self.discoverer = discoverer

        do {
            let context = try JSONEncoder().encode(Announcement(
                username: profile.username,
                profileId: profile.id,
                protocolVersion: Self.protocolVersion
            ))
            advertiser.startAdvertising(using: context) { [weak self] error in
                if let error { self?.errorMessage = error.localizedDescription }
            }
            discoverer.startDiscovery { [weak self] error in
                if let error { self?.errorMessage = error.localizedDescription }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
#endif
    }

    func updateCurrentProfile(_ profile: Profile) {
        currentProfile = profile
    }

    func stop() {
        advertiser?.stopAdvertising()
        discoverer?.stopDiscovery()
        pendingIncomingHandlers.values.forEach { $0(false) }
        peers.removeAll()
        incomingRequest = nil
        errorMessage = nil
        pendingIncomingHandlers.removeAll()
        syncTimers.values.forEach { $0.invalidate() }
        syncTimers.removeAll()
        sessions.removeAll()
        incomingTransfers.removeAll()
        advertiser = nil
        discoverer = nil
        connectionManager = nil
    }

    func requestConnection(to peer: NearbyPeer) {
        connect(to: peer, forceSync: true)
    }

    private func connect(to peer: NearbyPeer, forceSync: Bool) {
        if sessions[peer.endpointId]?.didFinish == true, let graph = makeSyncGraph?() {
            beginSync(graph: graph, endpointId: peer.endpointId, force: forceSync)
            return
        }
        syncTimers.removeValue(forKey: peer.endpointId)?.invalidate()
        guard let currentProfile,
              peer.profileId != currentProfile.id,
              let context = try? JSONEncoder().encode(Announcement(
                username: currentProfile.username,
                profileId: currentProfile.id,
                protocolVersion: Self.protocolVersion
              )) else { return }

        updatePeer(endpointId: peer.endpointId, status: .requesting)
        sessions[peer.endpointId] = Session(
            expectedProfileId: peer.profileId,
            forceSyncAfterAuthentication: forceSync
        )
        discoverer?.requestConnection(to: peer.endpointId, using: context) { [weak self] error in
            guard let error else { return }
            self?.fail(endpointId: peer.endpointId, message: error.localizedDescription)
        }
    }

    func respondToIncomingRequest(accept: Bool) {
        guard let request = incomingRequest,
              let handler = pendingIncomingHandlers.removeValue(forKey: request.endpointId)
        else { return }

        incomingRequest = nil
        if accept {
            sessions[request.endpointId] = Session(expectedProfileId: request.profileId)
            updatePeer(endpointId: request.endpointId, status: .authenticating)
        }
        handler(accept)
    }

    func syncConnectedPeers() {
        guard let graph = makeSyncGraph?() else { return }
        for (endpointId, session) in sessions where session.didFinish {
            beginSync(graph: graph, endpointId: endpointId, force: false)
        }
    }

    func lastSyncDate(for profileId: ProfileID) -> Date? {
        lastSyncDates[profileId] ?? UserDefaults.standard.object(
            forKey: Self.lastSyncDefaultsPrefix + profileId
        ) as? Date
    }

    private func send(_ message: WireMessage, to endpointId: EndpointID) {
        do {
            let data = try JSONEncoder().encode(message)
            let transferId = UUID()
            let chunkSize = 20_000
            let chunkCount = max(1, Int(ceil(Double(data.count) / Double(chunkSize))))
            for index in 0..<chunkCount {
                let start = index * chunkSize
                let end = min(start + chunkSize, data.count)
                let packet = TransportPacket(
                    transferId: transferId, index: index, count: chunkCount,
                    data: data.subdata(in: start..<end)
                )
                let encodedPacket = try JSONEncoder().encode(packet)
                connectionManager?.send(encodedPacket, to: [endpointId]) { [weak self] error in
                    guard let error else { return }
                    self?.fail(endpointId: endpointId, message: error.localizedDescription)
                }
            }
        } catch {
            fail(endpointId: endpointId, message: error.localizedDescription)
        }
    }

    private func beginAuthentication(endpointId: EndpointID) {
        guard let profile = currentProfile else { return }
        var session = sessions[endpointId] ?? Session(expectedProfileId: nil)
        session.localChallenge = randomChallenge()
        sessions[endpointId] = session
        updatePeer(endpointId: endpointId, status: .authenticating)
        send(.identity(profile: ProfileWire(profile), challenge: session.localChallenge!),
             to: endpointId)
    }

    private func receive(_ message: WireMessage, from endpointId: EndpointID) {
        guard let currentProfile, let entityFactory else { return }
        var session = sessions[endpointId] ?? Session(expectedProfileId: peer(endpointId)?.profileId)

        switch message {
        case let .identity(profileWire, challenge):
            guard let profile = profileWire.profile,
                  profile.id != currentProfile.id,
                  session.expectedProfileId.map({ $0 == profile.id }) ?? true,
                  SignedEntityVerifier.verify(profile)
            else {
                fail(endpointId: endpointId, message: "The nearby profile could not be verified.")
                return
            }

            session.remoteProfile = profile
            session.expectedProfileId = profile.id
            sessions[endpointId] = session
            do {
                let proof = try entityFactory.nearbyProof(
                    for: challenge,
                    challengerId: profile.id
                )
                send(.proof(signature: proof), to: endpointId)
            } catch {
                fail(endpointId: endpointId, message: error.localizedDescription)
            }

        case let .proof(signature):
            guard let profile = session.remoteProfile,
                  let challenge = session.localChallenge,
                  SignedEntityVerifier.verifyNearbyProof(
                    signature,
                    challenge: challenge,
                    challengerId: currentProfile.id,
                    responder: profile
                  )
            else {
                fail(endpointId: endpointId, message: "The nearby user did not prove ownership of their key.")
                return
            }

            do {
                let connection = try entityFactory.connection(to: profile.id)
                session.localConnection = connection
                sessions[endpointId] = session
                send(.connection(ConnectionWire(connection)), to: endpointId)
                finishIfReady(endpointId: endpointId)
            } catch {
                fail(endpointId: endpointId, message: error.localizedDescription)
            }

        case let .connection(connectionWire):
            guard let profile = session.remoteProfile,
                  let connection = connectionWire.connection,
                  connection.profileId == profile.id,
                  connection.connectedProfileId == currentProfile.id,
                  connection.isConnected,
                  SignedEntityVerifier.verify(connection, author: profile)
            else {
                fail(endpointId: endpointId, message: "The connection approval could not be verified.")
                return
            }
            session.remoteConnection = connection
            sessions[endpointId] = session
            finishIfReady(endpointId: endpointId)

        case let .syncGraph(syncId, graph):
            guard session.didFinish,
                  !session.incomingGraphSyncIds.contains(syncId),
                  !session.incomingSyncIds.contains(syncId) else { return }
            guard didReceiveSyncGraph?(graph) == true,
                  let responseGraph = makeSyncGraph?() else {
                fail(endpointId: endpointId, message: "The nearby connection graph could not be applied or prepared.")
                return
            }
            session.incomingGraphSyncIds.insert(syncId)
            sessions[endpointId] = session
            updatePeer(endpointId: endpointId, status: .syncing)
            send(.syncGraphResponse(id: syncId, graph: responseGraph), to: endpointId)

        case let .syncGraphResponse(syncId, graph):
            guard session.didFinish,
                  session.pendingSyncId == syncId,
                  session.isAwaitingSyncGraph,
                  let profileId = session.remoteProfile?.id else { return }
            guard didReceiveSyncGraph?(graph) == true,
                  let bundle = makeSyncBundle?(profileId) else {
                fail(endpointId: endpointId, message: "The nearby connection graph could not be applied or content prepared.")
                return
            }
            session.isAwaitingSyncGraph = false
            sessions[endpointId] = session
            send(.syncContent(id: syncId, bundle: bundle), to: endpointId)

        case let .syncContent(syncId, bundle):
            guard session.didFinish, let remoteProfile = session.remoteProfile else { return }
            guard session.incomingGraphSyncIds.remove(syncId) != nil else { return }
            session.incomingSyncIds.insert(syncId)
            sessions[endpointId] = session
            let requestSucceeded = didReceiveSyncBundle?(bundle) == true
            let responseBundle = makeSyncBundle?(remoteProfile.id)
            send(
                .syncBundle(
                    id: syncId,
                    bundle: responseBundle,
                    requestSucceeded: requestSucceeded
                ),
                to: endpointId
            )

        case let .syncBundle(syncId, bundle, requestSucceeded):
            guard session.didFinish,
                  session.pendingSyncId == syncId,
                  !session.isAwaitingSyncGraph,
                  let profileId = session.remoteProfile?.id else { return }
            let succeeded = requestSucceeded && bundle.map {
                didReceiveSyncBundle?($0) == true
            } == true
            session.pendingSyncId = nil
            sessions[endpointId] = session
            if succeeded {
                recordSuccessfulSync(with: profileId)
                updatePeer(endpointId: endpointId, status: .connected)
            } else {
                updatePeer(
                    endpointId: endpointId,
                    status: .failed("The sync data from the nearby device could not be applied.")
                )
            }
            send(.syncCompleted(id: syncId, succeeded: succeeded), to: endpointId)
            scheduleNextSync(endpointId: endpointId)

        case let .syncCompleted(syncId, succeeded):
            guard session.didFinish,
                  session.incomingSyncIds.remove(syncId) != nil,
                  let profileId = session.remoteProfile?.id else { return }
            sessions[endpointId] = session
            if succeeded {
                recordSuccessfulSync(with: profileId)
                if session.pendingSyncId == nil {
                    updatePeer(endpointId: endpointId, status: .connected)
                }
            } else {
                updatePeer(
                    endpointId: endpointId,
                    status: .failed("The nearby device could not apply the sync.")
                )
            }
            scheduleNextSync(endpointId: endpointId)
        }
    }

    private func finishIfReady(endpointId: EndpointID) {
        guard var session = sessions[endpointId],
              !session.didFinish,
              let profile = session.remoteProfile,
              let localConnection = session.localConnection,
              let remoteConnection = session.remoteConnection
        else { return }

        session.didFinish = true
        sessions[endpointId] = session
        updatePeer(endpointId: endpointId, status: .connected)
        didEstablishConnection?(profile, localConnection, remoteConnection)
        if let graph = makeSyncGraph?() {
            beginSync(
                graph: graph,
                endpointId: endpointId,
                force: session.forceSyncAfterAuthentication
            )
        }
    }

    private func beginSync(graph: NearbySyncGraph, endpointId: EndpointID, force: Bool) {
        guard var session = sessions[endpointId], session.didFinish,
              session.pendingSyncId == nil,
              let profileId = session.remoteProfile?.id,
              force || shouldAutomaticallySync(with: profileId) else { return }
        let syncId = UUID()
        session.pendingSyncId = syncId
        session.isAwaitingSyncGraph = true
        sessions[endpointId] = session
        updatePeer(endpointId: endpointId, status: .syncing)
        send(.syncGraph(id: syncId, graph: graph), to: endpointId)
    }

    private func shouldAutomaticallySync(with profileId: ProfileID) -> Bool {
        guard let lastSync = lastSyncDate(for: profileId) else { return true }
        return Date().timeIntervalSince(lastSync) >= Self.automaticSyncInterval
    }

    private func scheduleAutomaticConnection(to peer: NearbyPeer) {
        guard sessions[peer.endpointId] == nil else { return }
        syncTimers[peer.endpointId]?.invalidate()
        let elapsed = lastSyncDate(for: peer.profileId).map { Date().timeIntervalSince($0) }
            ?? Self.automaticSyncInterval
        let delay = max(0, Self.automaticSyncInterval - elapsed)
        guard delay > 0 else {
            connect(to: peer, forceSync: false)
            return
        }
        syncTimers[peer.endpointId] = Timer.scheduledTimer(
            withTimeInterval: delay,
            repeats: false
        ) { [weak self] _ in
            guard let self, self.peer(peer.endpointId) != nil,
                  self.sessions[peer.endpointId] == nil else { return }
            self.connect(to: peer, forceSync: false)
        }
    }

    private func recordSuccessfulSync(with profileId: ProfileID) {
        let date = Date()
        UserDefaults.standard.set(date, forKey: Self.lastSyncDefaultsPrefix + profileId)
        lastSyncDates[profileId] = date
    }

    private func scheduleNextSync(endpointId: EndpointID) {
        syncTimers[endpointId]?.invalidate()
        syncTimers[endpointId] = Timer.scheduledTimer(
            withTimeInterval: Self.automaticSyncInterval,
            repeats: false
        ) { [weak self] _ in
            guard let self, let graph = self.makeSyncGraph?() else { return }
            self.beginSync(graph: graph, endpointId: endpointId, force: false)
        }
    }

    private func randomChallenge() -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    private func peer(_ endpointId: EndpointID) -> NearbyPeer? {
        peers.first { $0.endpointId == endpointId }
    }

    private func updatePeer(endpointId: EndpointID, status: NearbyPeer.Status) {
        guard let index = peers.firstIndex(where: { $0.endpointId == endpointId }) else { return }
        peers[index].status = status
    }

    private func fail(endpointId: EndpointID, message: String) {
        updatePeer(endpointId: endpointId, status: .failed(message))
        errorMessage = message
        sessions.removeValue(forKey: endpointId)
        syncTimers.removeValue(forKey: endpointId)?.invalidate()
        connectionManager?.disconnect(from: endpointId)
    }
}

extension NearbyService: DiscovererDelegate {
    func discoverer(_ discoverer: Discoverer, didFind endpointID: EndpointID, with context: Data) {
        guard let announcement = try? JSONDecoder().decode(Announcement.self, from: context),
              announcement.protocolVersion == Self.protocolVersion,
              announcement.profileId != currentProfile?.id else { return }

        let found = NearbyPeer(
            endpointId: endpointID,
            profileId: announcement.profileId,
            username: announcement.username,
            status: .available
        )
        if let index = peers.firstIndex(where: { $0.endpointId == endpointID }) {
            peers[index] = found
        } else {
            peers.append(found)
        }

        guard isExistingConnection?(announcement.profileId) == true,
              let currentProfile,
              currentProfile.id < announcement.profileId
        else { return }
        scheduleAutomaticConnection(to: found)
    }

    func discoverer(_ discoverer: Discoverer, didLose endpointID: EndpointID) {
        guard sessions[endpointID] == nil else { return }
        syncTimers.removeValue(forKey: endpointID)?.invalidate()
        peers.removeAll { $0.endpointId == endpointID }
    }
}

extension NearbyService: AdvertiserDelegate {
    func advertiser(_ advertiser: Advertiser,
                    didReceiveConnectionRequestFrom endpointID: EndpointID,
                    with context: Data,
                    connectionRequestHandler: @escaping (Bool) -> Void) {
        guard incomingRequest == nil,
              let announcement = try? JSONDecoder().decode(Announcement.self, from: context),
              announcement.protocolVersion == Self.protocolVersion,
              announcement.profileId != currentProfile?.id
        else {
            connectionRequestHandler(false)
            return
        }

        if !peers.contains(where: { $0.endpointId == endpointID }) {
            peers.append(NearbyPeer(
                endpointId: endpointID,
                profileId: announcement.profileId,
                username: announcement.username,
                status: .available
            ))
        }
        if isExistingConnection?(announcement.profileId) == true {
            sessions[endpointID] = Session(expectedProfileId: announcement.profileId)
            updatePeer(endpointId: endpointID, status: .authenticating)
            connectionRequestHandler(true)
            return
        }
        pendingIncomingHandlers[endpointID] = connectionRequestHandler
        incomingRequest = IncomingNearbyRequest(
            endpointId: endpointID,
            profileId: announcement.profileId,
            username: announcement.username
        )
    }
}

extension NearbyService: ConnectionManagerDelegate {
    func connectionManager(_ connectionManager: ConnectionManager,
                           didReceive verificationCode: String,
                           from endpointID: EndpointID,
                           verificationHandler: @escaping (Bool) -> Void) {
        verificationHandler(sessions[endpointID] != nil)
    }

    func connectionManager(_ connectionManager: ConnectionManager, didReceive data: Data,
                           withID payloadID: PayloadID, from endpointID: EndpointID) {
        guard let packet = try? JSONDecoder().decode(TransportPacket.self, from: data),
              packet.index >= 0, packet.index < packet.count,
              packet.count > 0, packet.count <= 10_000, packet.data.count <= 20_000 else {
            fail(endpointId: endpointID, message: "A nearby device sent an invalid message.")
            return
        }
        var transfer = incomingTransfers[endpointID]?[packet.transferId]
            ?? IncomingTransfer(count: packet.count)
        guard transfer.count == packet.count else {
            fail(endpointId: endpointID, message: "A nearby transfer was inconsistent.")
            return
        }
        transfer.chunks[packet.index] = packet.data
        incomingTransfers[endpointID, default: [:]][packet.transferId] = transfer
        guard transfer.chunks.count == transfer.count else { return }

        incomingTransfers[endpointID]?[packet.transferId] = nil
        let complete = (0..<transfer.count).reduce(into: Data()) { result, index in
            if let chunk = transfer.chunks[index] { result.append(chunk) }
        }
        guard let message = try? JSONDecoder().decode(WireMessage.self, from: complete) else {
            fail(endpointId: endpointID, message: "A nearby device sent an invalid message.")
            return
        }
        receive(message, from: endpointID)
    }

    func connectionManager(_ connectionManager: ConnectionManager, didReceive stream: InputStream,
                           withID payloadID: PayloadID, from endpointID: EndpointID,
                           cancellationToken token: CancellationToken) {}

    func connectionManager(_ connectionManager: ConnectionManager,
                           didStartReceivingResourceWithID payloadID: PayloadID,
                           from endpointID: EndpointID, at localURL: URL, withName name: String,
                           cancellationToken token: CancellationToken) {}

    func connectionManager(_ connectionManager: ConnectionManager,
                           didReceiveTransferUpdate update: TransferUpdate,
                           from endpointID: EndpointID, forPayload payloadID: PayloadID) {}

    func connectionManager(_ connectionManager: ConnectionManager,
                           didChangeTo state: ConnectionState, for endpointID: EndpointID) {
        switch state {
        case .connected:
            beginAuthentication(endpointId: endpointID)
        case .rejected:
            fail(endpointId: endpointID, message: "The connection request was declined.")
        case .disconnected:
            sessions.removeValue(forKey: endpointID)
            incomingTransfers.removeValue(forKey: endpointID)
            syncTimers.removeValue(forKey: endpointID)?.invalidate()
            if let nearbyPeer = peer(endpointID) {
                updatePeer(endpointId: endpointID, status: .available)
                if isExistingConnection?(nearbyPeer.profileId) == true,
                   let currentProfile,
                   currentProfile.id < nearbyPeer.profileId {
                    scheduleAutomaticConnection(to: nearbyPeer)
                }
            }
        case .connecting:
            updatePeer(endpointId: endpointID, status: .authenticating)
        }
    }
}

private extension NearbyService {
    struct Announcement: Codable {
        let username: String
        let profileId: ProfileID
        let protocolVersion: Int
    }

    struct Session {
        var expectedProfileId: ProfileID?
        var forceSyncAfterAuthentication = false
        var localChallenge: Data? = nil
        var remoteProfile: Profile? = nil
        var localConnection: ProfileConnection? = nil
        var remoteConnection: ProfileConnection? = nil
        var didFinish = false
        var pendingSyncId: UUID? = nil
        var isAwaitingSyncGraph = false
        var incomingGraphSyncIds: Set<UUID> = []
        var incomingSyncIds: Set<UUID> = []
    }

    struct TransportPacket: Codable {
        let transferId: UUID
        let index: Int
        let count: Int
        let data: Data
    }

    struct IncomingTransfer {
        let count: Int
        var chunks: [Int: Data] = [:]
    }

    enum WireMessage: Codable {
        case identity(profile: ProfileWire, challenge: Data)
        case proof(signature: Data)
        case connection(ConnectionWire)
        case syncGraph(id: UUID, graph: NearbySyncGraph)
        case syncGraphResponse(id: UUID, graph: NearbySyncGraph)
        case syncContent(id: UUID, bundle: NearbySyncBundle)
        case syncBundle(id: UUID, bundle: NearbySyncBundle?, requestSucceeded: Bool)
        case syncCompleted(id: UUID, succeeded: Bool)
    }

    struct ProfileWire: Codable {
        let id: ProfileID
        let publicKey: Data
        let username: String
        let name: String
        let bio: String
        let postVisibility: Int
        let connectionCount: Int
        let revision: UInt64
        let formatVersion: Int
        let signature: Data

        init(_ profile: Profile) {
            id = profile.id
            publicKey = profile.publicKey
            username = profile.username
            name = profile.name
            bio = profile.bio
            postVisibility = profile.postVisibility.rawValue
            connectionCount = profile.connectionCount
            revision = profile.revision
            formatVersion = profile.formatVersion
            signature = profile.signature
        }

        var profile: Profile? {
            guard let visibility = PostVisibility(rawValue: postVisibility) else { return nil }
            return Profile(id: id, publicKey: publicKey, username: username, name: name, bio: bio,
                           postVisibility: visibility, connectionCount: connectionCount,
                           revision: revision,
                           formatVersion: formatVersion, signature: signature)
        }
    }

    struct ConnectionWire: Codable {
        let profileId: ProfileID
        let connectedProfileId: ProfileID
        let isConnected: Bool
        let sequence: UInt64
        let formatVersion: Int
        let signature: Data

        init(_ connection: ProfileConnection) {
            profileId = connection.profileId
            connectedProfileId = connection.connectedProfileId
            isConnected = connection.isConnected
            sequence = connection.sequence
            formatVersion = connection.formatVersion
            signature = connection.signature
        }

        var connection: ProfileConnection? {
            ProfileConnection(profileId: profileId, connectedProfileId: connectedProfileId,
                              isConnected: isConnected, sequence: sequence,
                              formatVersion: formatVersion, signature: signature)
        }
    }
}
