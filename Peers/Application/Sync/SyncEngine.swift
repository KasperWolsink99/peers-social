import Combine
import Foundation

final class SyncEngine: ObservableObject {
    @Published private(set) var peers: [NearbyPeer] = []
    @Published private(set) var incomingRequest: IncomingNearbyRequest?
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastSyncDates: [ProfileID: Date] = [:]

    var didEstablishConnection: ((Profile, ProfileConnection, ProfileConnection) -> Void)?
    var isExistingConnection: ((ProfileID) -> Bool)?
    var makeSyncInventory: (() -> NearbySyncInventory?)?
    var makeSyncGraph: ((NearbySyncInventory) -> NearbySyncGraph?)?
    var didReceiveSyncGraph: ((NearbySyncGraph) -> Bool)?
    var makeSyncBundle: ((ProfileID, NearbySyncInventory) -> NearbySyncBundle?)?
    var didReceiveSyncBundle: ((NearbySyncBundle) -> Bool)?

    private static let protocolVersion = 8
    private static let automaticSyncInterval: TimeInterval = 15 * 60

    private var currentProfile: Profile?
    private var entityFactory: SignedEntityFactory?
    private let transport: PeerTransport
    private let clock: ApplicationClock
    private let scheduler: SyncScheduler
    private let metadata: SyncMetadataStore

    init(transport: PeerTransport, clock: ApplicationClock,
         scheduler: SyncScheduler, metadata: SyncMetadataStore) {
        self.transport = transport
        self.clock = clock
        self.scheduler = scheduler
        self.metadata = metadata
        transport.delegate = self
    }

    private var pendingIncomingHandlers: [PeerEndpointID: (Bool) -> Void] = [:]
    private var sessions: [PeerEndpointID: Session] = [:]
    private var incomingTransfers: [PeerEndpointID: [UUID: IncomingTransfer]] = [:]
    private var syncTimers: [PeerEndpointID: ScheduledTask] = [:]
    private var discoveredEndpoints: Set<PeerEndpointID> = []

    func start(profile: Profile, factory: SignedEntityFactory) {
        stop()

        currentProfile = profile
        entityFactory = factory

        do {
            let context = try JSONEncoder().encode(Announcement(
                username: profile.username,
                profileId: profile.id,
                protocolVersion: Self.protocolVersion
            ))
            transport.start(context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateCurrentProfile(_ profile: Profile) {
        currentProfile = profile
    }

    func stop() {
        pendingIncomingHandlers.values.forEach { $0(false) }
        transport.stop()
        peers.removeAll()
        discoveredEndpoints.removeAll()
        incomingRequest = nil
        errorMessage = nil
        pendingIncomingHandlers.removeAll()
        syncTimers.values.forEach { $0.invalidate() }
        syncTimers.removeAll()
        sessions.removeAll()
        incomingTransfers.removeAll()
    }

    func requestConnection(to peer: NearbyPeer) {
        connect(to: peer, forceSync: true)
    }

    private func connect(to peer: NearbyPeer, forceSync: Bool) {
        if sessions[peer.endpointId]?.didFinish == true {
            beginSync(endpointId: peer.endpointId, force: forceSync)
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
        transport.requestConnection(to: peer.endpointId, using: context) { [weak self] error in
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

    func syncConnectedPeers(force: Bool = false) {
        for (endpointId, session) in sessions where session.didFinish {
            beginSync(endpointId: endpointId, force: force)
        }
    }

    func lastSyncDate(for profileId: ProfileID) -> Date? {
        lastSyncDates[profileId] ?? metadata.lastSyncDate(for: profileId)
    }

    private func send(_ message: WireMessage, to endpointId: PeerEndpointID) {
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
                transport.send(encodedPacket, to: endpointId) { [weak self] error in
                    guard let error else { return }
                    self?.fail(endpointId: endpointId, message: error.localizedDescription)
                }
            }
        } catch {
            fail(endpointId: endpointId, message: error.localizedDescription)
        }
    }

    private func beginAuthentication(endpointId: PeerEndpointID) {
        guard let profile = currentProfile else { return }
        var session = sessions[endpointId] ?? Session(expectedProfileId: nil)
        session.localChallenge = randomChallenge()
        sessions[endpointId] = session
        updatePeer(endpointId: endpointId, status: .authenticating)
        send(.identity(profile: ProfileWire(profile), challenge: session.localChallenge!),
             to: endpointId)
    }

    private func receive(_ message: WireMessage, from endpointId: PeerEndpointID) {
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

        case let .syncInventory(syncId, inventory):
            guard session.didFinish,
                  !session.incomingGraphSyncIds.contains(syncId),
                  session.incomingGraphSyncIds.isEmpty,
                  session.incomingSyncIds.isEmpty else { return }
            // If both peers start together, keep the lower profile ID's exchange.
            if session.pendingSyncId != nil {
                guard session.isAwaitingSyncGraph,
                      let remoteId = session.remoteProfile?.id,
                      currentProfile.id > remoteId else { return }
                session.pendingSyncId = nil
                session.isAwaitingSyncGraph = false
            }
            guard let responseGraph = makeSyncGraph?(inventory),
                  let responseInventory = makeSyncInventory?() else {
                fail(endpointId: endpointId, message: "The nearby connection graph could not be applied or prepared.")
                return
            }
            session.incomingGraphSyncIds.insert(syncId)
            var recipientInventory = inventory
            recipientInventory.include(responseGraph)
            session.incomingInventories[syncId] = recipientInventory
            sessions[endpointId] = session
            updatePeer(endpointId: endpointId, status: .syncing)
            send(.syncGraphResponse(id: syncId, graph: responseGraph, inventory: responseInventory), to: endpointId)

        case let .syncGraphResponse(syncId, graph, inventory):
            guard session.didFinish,
                  session.pendingSyncId == syncId,
                  session.isAwaitingSyncGraph,
                  let profileId = session.remoteProfile?.id else { return }
            var recipientInventory = inventory
            guard didReceiveSyncGraph?(graph) == true,
                  let responseGraph = makeSyncGraph?(inventory) else {
                fail(endpointId: endpointId, message: "The nearby connection graph could not be applied or prepared.")
                return
            }
            recipientInventory.include(responseGraph)
            guard let bundle = makeSyncBundle?(profileId, recipientInventory) else {
                fail(endpointId: endpointId, message: "The nearby connection graph could not be applied or content prepared.")
                return
            }
            session.isAwaitingSyncGraph = false
            sessions[endpointId] = session
            send(.syncContent(id: syncId, graph: responseGraph, bundle: bundle), to: endpointId)

        case let .syncContent(syncId, graph, bundle):
            guard session.didFinish, let remoteProfile = session.remoteProfile else { return }
            guard session.incomingGraphSyncIds.remove(syncId) != nil,
                  let inventory = session.incomingInventories.removeValue(forKey: syncId) else { return }
            session.incomingSyncIds.insert(syncId)
            sessions[endpointId] = session
            let requestSucceeded = didReceiveSyncGraph?(graph) == true &&
                didReceiveSyncBundle?(bundle) == true
            let responseBundle = makeSyncBundle?(remoteProfile.id, inventory)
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

    private func finishIfReady(endpointId: PeerEndpointID) {
        guard var session = sessions[endpointId],
              !session.didFinish,
              let currentProfile,
              let profile = session.remoteProfile,
              let localConnection = session.localConnection,
              let remoteConnection = session.remoteConnection
        else { return }

        session.didFinish = true
        sessions[endpointId] = session
        updatePeer(endpointId: endpointId, status: .connected)
        didEstablishConnection?(profile, localConnection, remoteConnection)
        if session.forceSyncAfterAuthentication || currentProfile.id < profile.id {
            beginSync(endpointId: endpointId, force: session.forceSyncAfterAuthentication)
        }
    }

    private func beginSync(endpointId: PeerEndpointID, force: Bool) {
        guard var session = sessions[endpointId], session.didFinish,
              session.pendingSyncId == nil,
              session.incomingGraphSyncIds.isEmpty,
              session.incomingSyncIds.isEmpty,
              let profileId = session.remoteProfile?.id,
              force || shouldAutomaticallySync(with: profileId) else { return }
        guard let inventory = makeSyncInventory?() else { return }
        let syncId = UUID()
        session.pendingSyncId = syncId
        session.isAwaitingSyncGraph = true
        sessions[endpointId] = session
        updatePeer(endpointId: endpointId, status: .syncing)
        send(.syncInventory(id: syncId, inventory: inventory), to: endpointId)
    }

    private func shouldAutomaticallySync(with profileId: ProfileID) -> Bool {
        guard let lastSync = lastSyncDate(for: profileId) else { return true }
        return clock.now.timeIntervalSince(lastSync) >= Self.automaticSyncInterval
    }

    private func scheduleAutomaticConnection(to peer: NearbyPeer) {
        guard sessions[peer.endpointId] == nil else { return }
        syncTimers[peer.endpointId]?.invalidate()
        let elapsed = lastSyncDate(for: peer.profileId).map { clock.now.timeIntervalSince($0) }
            ?? Self.automaticSyncInterval
        let delay = max(0, Self.automaticSyncInterval - elapsed)
        guard delay > 0 else {
            connect(to: peer, forceSync: false)
            return
        }
        syncTimers[peer.endpointId] = scheduler.schedule(after: delay) { [weak self] in
            guard let self, self.peer(peer.endpointId) != nil,
                  self.sessions[peer.endpointId] == nil else { return }
            self.connect(to: peer, forceSync: false)
        }
    }

    private func recordSuccessfulSync(with profileId: ProfileID) {
        let date = clock.now
        metadata.setLastSyncDate(date, for: profileId)
        lastSyncDates[profileId] = date
    }

    private func scheduleNextSync(endpointId: PeerEndpointID) {
        syncTimers[endpointId]?.invalidate()
        guard let localId = currentProfile?.id,
              let remoteId = sessions[endpointId]?.remoteProfile?.id,
              localId < remoteId else { return }
        syncTimers[endpointId] = scheduler.schedule(after: Self.automaticSyncInterval) { [weak self] in
            guard let self else { return }
            self.beginSync(endpointId: endpointId, force: false)
        }
    }

    private func randomChallenge() -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    private func peer(_ endpointId: PeerEndpointID) -> NearbyPeer? {
        peers.first { $0.endpointId == endpointId }
    }

    private func updatePeer(endpointId: PeerEndpointID, status: NearbyPeer.Status) {
        guard let index = peers.firstIndex(where: { $0.endpointId == endpointId }) else { return }
        peers[index].status = status
    }

    private func fail(endpointId: PeerEndpointID, message: String) {
        updatePeer(endpointId: endpointId, status: .failed(message))
        errorMessage = message
        sessions.removeValue(forKey: endpointId)
        syncTimers.removeValue(forKey: endpointId)?.invalidate()
        transport.disconnect(from: endpointId)
    }
}

extension SyncEngine: PeerTransportDelegate {
    func transportDidFail(_ error: Error) { errorMessage = error.localizedDescription }

    func transportDidFind(_ endpointID: PeerEndpointID, context: Data) {
        guard let announcement = try? JSONDecoder().decode(Announcement.self, from: context),
              announcement.protocolVersion == Self.protocolVersion,
              announcement.profileId != currentProfile?.id else { return }
        discoveredEndpoints.insert(endpointID)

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

    func transportDidLose(_ endpointID: PeerEndpointID) {
        discoveredEndpoints.remove(endpointID)
        // Discovery loss alone does not end an established or pending connection.
        guard sessions[endpointID] == nil, pendingIncomingHandlers[endpointID] == nil else { return }
        syncTimers.removeValue(forKey: endpointID)?.invalidate()
        peers.removeAll { $0.endpointId == endpointID }
    }

    private func clearIncomingRequest(from endpointID: PeerEndpointID) {
        let handler = pendingIncomingHandlers.removeValue(forKey: endpointID)
        if incomingRequest?.endpointId == endpointID { incomingRequest = nil }
        handler?(false)
    }

    func transportDidRequestConnection(from endpointID: PeerEndpointID,
                    context: Data,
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

    func transportShouldAcceptVerification(from endpointID: PeerEndpointID) -> Bool {
        sessions[endpointID] != nil
    }

    func transportDidReceive(_ data: Data, from endpointID: PeerEndpointID) {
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

    func transportDidChange(to state: PeerConnectionState, for endpointID: PeerEndpointID) {
        switch state {
        case .connected:
            beginAuthentication(endpointId: endpointID)
        case .rejected:
            clearIncomingRequest(from: endpointID)
            fail(endpointId: endpointID, message: "The connection request was declined.")
        case .disconnected:
            clearIncomingRequest(from: endpointID)
            sessions.removeValue(forKey: endpointID)
            incomingTransfers.removeValue(forKey: endpointID)
            syncTimers.removeValue(forKey: endpointID)?.invalidate()
            guard discoveredEndpoints.contains(endpointID) else {
                peers.removeAll { $0.endpointId == endpointID }
                return
            }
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

private extension SyncEngine {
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
        var incomingInventories: [UUID: NearbySyncInventory] = [:]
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
        case syncInventory(id: UUID, inventory: NearbySyncInventory)
        case syncGraphResponse(id: UUID, graph: NearbySyncGraph, inventory: NearbySyncInventory)
        case syncContent(id: UUID, graph: NearbySyncGraph, bundle: NearbySyncBundle)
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
