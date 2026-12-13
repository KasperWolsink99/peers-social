import Combine
import Foundation

final class SyncEngine: ObservableObject {
    @Published private(set) var peers: [NearbyPeer] = []
    @Published private(set) var incomingRequest: IncomingNearbyRequest?
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastSyncDates: [ProfileID: Date] = [:]

    var didEstablishConnection: ((Profile, ProfileConnection, ProfileConnection) -> Void)?
    var isExistingConnection: ((ProfileID) -> Bool)?
    var makeSyncInventory: ((InventoryScope) -> NearbySyncInventory?)?
    var makeSyncGraph: ((NearbySyncInventory) -> NearbySyncGraph?)?
    var didReceiveSyncGraph: ((NearbySyncGraph) -> Bool)?
    var makeSyncBundle: ((ProfileID, NearbySyncInventory) -> NearbySyncBundle?)?
    var didReceiveSyncBundle: ((NearbySyncBundle) -> Bool)?

    var didStartSync: ((PeerEndpointID, SyncReason) -> Void)?
    var didCompleteSync: ((PeerEndpointID, Bool) -> Void)?
    private static let protocolVersion = 1
    private let timing: SyncTiming

    private var currentProfile: Profile?
    private var entityFactory: SignedEntityFactory?
    private let transport: PeerTransport
    private let clock: ApplicationClock
    private let scheduler: SyncScheduler
    private let metadata: SyncMetadataStore

    init(transport: PeerTransport, clock: ApplicationClock,
         scheduler: SyncScheduler, metadata: SyncMetadataStore, timing: SyncTiming = SyncTiming()) {
        self.timing = timing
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
    private var debounceTimer: ScheduledTask?
    private var maximumWaitTimer: ScheduledTask?
    private var changedEndpoints: Set<PeerEndpointID> = []
    private var endpointPeers: [NearbyPeer] = []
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
        endpointPeers.removeAll()
        discoveredEndpoints.removeAll()
        incomingRequest = nil
        errorMessage = nil
        pendingIncomingHandlers.removeAll()
        syncTimers.values.forEach { $0.invalidate() }
        syncTimers.removeAll()
        cancelDebounce()
        sessions.removeAll()
        incomingTransfers.removeAll()
    }

    func requestConnection(to peer: NearbyPeer) {
        guard let current = peers.first(where: { $0.profileId == peer.profileId }) else { return }
        connect(to: current)
    }

    private func connect(to peer: NearbyPeer) {
        if let active = sessions.first(where: { $0.value.expectedProfileId == peer.profileId }) {
            if active.value.didFinish { beginSync(endpointId: active.key, reason: .manual) }
            return
        }
        guard !pendingIncomingHandlers.keys.contains(where: { self.peer($0)?.profileId == peer.profileId }) else { return }
        syncTimers.removeValue(forKey: peer.endpointId)?.invalidate()
        guard let currentProfile,
              peer.profileId != currentProfile.id,
              let context = try? JSONEncoder().encode(Announcement(
                username: currentProfile.username,
                profileId: currentProfile.id,
                protocolVersion: Self.protocolVersion
              )) else { return }

        updatePeer(endpointId: peer.endpointId, status: .requesting)
        sessions[peer.endpointId] = Session(expectedProfileId: peer.profileId)
        publishPeers()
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
        publishPeers()
        handler(accept)
    }

    func requestSync(_ trigger: SyncTrigger) {
        switch trigger {
        case .localDataChanged:
            scheduleChanges(for: Set(sessions.keys))
        case .manual:
            cancelDebounce()
            for endpointId in Array(sessions.keys) {
                beginSync(endpointId: endpointId, reason: .manual)
            }
        case .peerConnected(let endpointId):
            beginSync(endpointId: endpointId, reason: .peerConnected)
        case .periodic(let endpointId):
            beginSync(endpointId: endpointId, reason: .periodic)
        }
    }

    private func scheduleChanges(for endpoints: Set<PeerEndpointID>) {
        guard !endpoints.isEmpty else { return }
        changedEndpoints.formUnion(endpoints)
        debounceTimer?.invalidate()
        debounceTimer = scheduler.schedule(after: timing.debounce) { [weak self] in
            self?.flushChanges()
        }
        if maximumWaitTimer == nil {
            maximumWaitTimer = scheduler.schedule(after: timing.maximumWait) { [weak self] in
                self?.flushChanges()
            }
        }
    }

    private func cancelDebounce() {
        debounceTimer?.invalidate()
        maximumWaitTimer?.invalidate()
        debounceTimer = nil
        maximumWaitTimer = nil
        changedEndpoints.removeAll()
    }

    private func flushChanges() {
        let endpoints = changedEndpoints
        cancelDebounce()
        for endpointId in endpoints {
            beginSync(endpointId: endpointId, reason: .localDataChanged)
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

        let inventoryBefore: NearbySyncInventory?
        switch message {
        case .proof, .connection, .syncGraphResponse, .syncGraphComplete, .syncContent, .syncBundle:
            inventoryBefore = sessions.keys.contains(where: { $0 != endpointId })
                ? makeSyncInventory?(.local) : nil
        default:
            inventoryBefore = nil
        }
        defer {
            if let inventoryBefore, let inventoryAfter = makeSyncInventory?(.local),
               inventoryBefore != inventoryAfter {
                scheduleChanges(for: Set(sessions.keys).subtracting([endpointId]))
            }
        }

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
            guard session.didFinish else { return }
            // If both peers start together, keep the lower profile ID's exchange.
            if session.syncId != nil {
                guard session.awaiting == .graphResponse,
                      let remoteId = session.remoteProfile?.id,
                      currentProfile.id > remoteId else { return }
            }
            guard let responseGraph = makeSyncGraph?(inventory),
                  let responseInventory = makeSyncInventory?(.graph) else {
                fail(endpointId: endpointId, message: "The nearby connection graph could not be prepared.")
                return
            }
            session.syncId = syncId
            session.awaiting = .graphComplete
            sessions[endpointId] = session
            updatePeer(endpointId: endpointId, status: .syncing)
            send(.syncGraphResponse(id: syncId, graph: responseGraph, inventory: responseInventory), to: endpointId)

        case let .syncGraphResponse(syncId, graph, inventory):
            guard session.syncId == syncId, session.awaiting == .graphResponse else { return }
            guard didReceiveSyncGraph?(graph) == true,
                  let responseGraph = makeSyncGraph?(inventory) else {
                fail(endpointId: endpointId, message: "The nearby connection graph could not be applied or prepared.")
                return
            }
            session.awaiting = .contentInventory
            sessions[endpointId] = session
            send(.syncGraphComplete(id: syncId, graph: responseGraph), to: endpointId)

        case let .syncGraphComplete(syncId, graph):
            guard session.syncId == syncId, session.awaiting == .graphComplete else { return }
            guard didReceiveSyncGraph?(graph) == true,
                  let inventory = makeSyncInventory?(.content) else {
                fail(endpointId: endpointId, message: "The nearby graph could not be applied or inventory prepared.")
                return
            }
            session.awaiting = .inventoryReply
            sessions[endpointId] = session
            send(.syncContentInventory(id: syncId, inventory: inventory), to: endpointId)

        case let .syncContentInventory(syncId, inventory):
            guard session.syncId == syncId else { return }
            switch session.awaiting {
            case .contentInventory:
                guard let responseInventory = makeSyncInventory?(.content) else {
                    fail(endpointId: endpointId, message: "The content inventory could not be prepared.")
                    return
                }
                session.peerInventory = inventory
                session.awaiting = .content
                sessions[endpointId] = session
                send(.syncContentInventory(id: syncId, inventory: responseInventory), to: endpointId)
            case .inventoryReply:
                guard let profileId = session.remoteProfile?.id,
                      let bundle = makeSyncBundle?(profileId, inventory) else {
                    fail(endpointId: endpointId, message: "The nearby content could not be prepared.")
                    return
                }
                session.awaiting = .bundle
                sessions[endpointId] = session
                send(.syncContent(id: syncId, bundle: bundle), to: endpointId)
            default:
                return
            }

        case let .syncContent(syncId, bundle):
            guard session.syncId == syncId, session.awaiting == .content,
                  let inventory = session.peerInventory,
                  let profileId = session.remoteProfile?.id else { return }
            session.peerInventory = nil
            session.awaiting = .completion
            sessions[endpointId] = session
            let requestSucceeded = didReceiveSyncBundle?(bundle) == true
            let responseBundle = makeSyncBundle?(profileId, inventory)
            send(.syncBundle(id: syncId, bundle: responseBundle, requestSucceeded: requestSucceeded), to: endpointId)

        case let .syncBundle(syncId, bundle, requestSucceeded):
            guard session.syncId == syncId, session.awaiting == .bundle,
                  let profileId = session.remoteProfile?.id else { return }
            let succeeded = requestSucceeded && bundle.map {
                didReceiveSyncBundle?($0) == true
            } == true
            session.syncId = nil
            session.awaiting = nil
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
            finishSync(endpointId: endpointId, succeeded: succeeded)

        case let .syncCompleted(syncId, succeeded):
            guard session.syncId == syncId, session.awaiting == .completion,
                  let profileId = session.remoteProfile?.id else { return }
            session.syncId = nil
            session.awaiting = nil
            sessions[endpointId] = session
            if succeeded {
                recordSuccessfulSync(with: profileId)
                updatePeer(endpointId: endpointId, status: .connected)
            } else {
                updatePeer(
                    endpointId: endpointId,
                    status: .failed("The nearby device could not apply the sync.")
                )
            }
            finishSync(endpointId: endpointId, succeeded: succeeded)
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
        if currentProfile.id < profile.id {
            requestSync(.peerConnected(endpointId))
        }
    }

    private func beginSync(endpointId: PeerEndpointID, reason: SyncReason) {
        guard var session = sessions[endpointId], session.didFinish else { return }
        guard session.syncId == nil else {
            if reason == .manual || reason == .localDataChanged {
                session.followUpReason = reason
                sessions[endpointId] = session
            }
            return
        }
        guard let inventory = makeSyncInventory?(.graph) else {
            scheduleNextSync(endpointId: endpointId)
            return
        }
        let syncId = UUID()
        session.syncId = syncId
        session.awaiting = .graphResponse
        sessions[endpointId] = session
        updatePeer(endpointId: endpointId, status: .syncing)
        didStartSync?(endpointId, reason)
        send(.syncInventory(id: syncId, inventory: inventory), to: endpointId)
    }

    private func finishSync(endpointId: PeerEndpointID, succeeded: Bool) {
        didCompleteSync?(endpointId, succeeded)
        // Also retry failed exchanges at the fallback interval, avoiding a hot loop.
        scheduleNextSync(endpointId: endpointId)
        guard var session = sessions[endpointId], let reason = session.followUpReason else { return }
        session.followUpReason = nil
        sessions[endpointId] = session
        beginSync(endpointId: endpointId, reason: reason)
    }

    private func scheduleAutomaticConnection(to peer: NearbyPeer) {
        guard !sessions.values.contains(where: { $0.expectedProfileId == peer.profileId }) else { return }
        connect(to: peer)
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
        syncTimers[endpointId] = scheduler.schedule(after: timing.fallbackInterval) { [weak self] in
            guard let self else { return }
            self.requestSync(.periodic(endpointId))
        }
    }

    private func randomChallenge() -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    // Endpoint aliases stay private; callers see one routable peer per profile.
    private func publishPeers() {
        var selected: [ProfileID: NearbyPeer] = [:]
        for candidate in endpointPeers {
            if let previous = selected[candidate.profileId],
               sessions[previous.endpointId] != nil || pendingIncomingHandlers[previous.endpointId] != nil {
                continue
            }
            selected[candidate.profileId] = candidate
        }
        peers = selected.values.sorted { $0.profileId < $1.profileId }
    }

    private func rememberPeer(_ peer: NearbyPeer) {
        endpointPeers.removeAll { $0.endpointId == peer.endpointId }
        endpointPeers.append(peer)
        publishPeers()
    }

    private func removePeer(_ endpointId: PeerEndpointID) {
        endpointPeers.removeAll { $0.endpointId == endpointId }
        publishPeers()
    }

    private func peer(_ endpointId: PeerEndpointID) -> NearbyPeer? {
        endpointPeers.first { $0.endpointId == endpointId }
    }

    private func updatePeer(endpointId: PeerEndpointID, status: NearbyPeer.Status) {
        guard let index = endpointPeers.firstIndex(where: { $0.endpointId == endpointId }) else { return }
        endpointPeers[index].status = status
        publishPeers()
    }

    private func fail(endpointId: PeerEndpointID, message: String) {
        updatePeer(endpointId: endpointId, status: .failed(message))
        errorMessage = message
        sessions.removeValue(forKey: endpointId)
        if !discoveredEndpoints.contains(endpointId) { removePeer(endpointId) }
        else { publishPeers() }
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
            status: peer(endpointID)?.status ?? .available
        )
        rememberPeer(found)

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
        removePeer(endpointID)
    }

    private func clearIncomingRequest(from endpointID: PeerEndpointID) {
        let handler = pendingIncomingHandlers.removeValue(forKey: endpointID)
        if incomingRequest?.endpointId == endpointID { incomingRequest = nil }
        publishPeers()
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

        guard !sessions.contains(where: { $0.key != endpointID && $0.value.expectedProfileId == announcement.profileId }),
              !pendingIncomingHandlers.keys.contains(where: { $0 != endpointID && peer($0)?.profileId == announcement.profileId }) else {
            connectionRequestHandler(false)
            return
        }
        if peer(endpointID) == nil {
            rememberPeer(NearbyPeer(endpointId: endpointID, profileId: announcement.profileId,
                                   username: announcement.username, status: .available))
        }
        if isExistingConnection?(announcement.profileId) == true {
            sessions[endpointID] = Session(expectedProfileId: announcement.profileId)
            updatePeer(endpointId: endpointID, status: .authenticating)
            connectionRequestHandler(true)
            return
        }
        pendingIncomingHandlers[endpointID] = connectionRequestHandler
        publishPeers()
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
            let departedProfileId = peer(endpointID)?.profileId
            clearIncomingRequest(from: endpointID)
            sessions.removeValue(forKey: endpointID)
            incomingTransfers.removeValue(forKey: endpointID)
            syncTimers.removeValue(forKey: endpointID)?.invalidate()
            if !discoveredEndpoints.contains(endpointID) {
                removePeer(endpointID)
            } else {
                updatePeer(endpointId: endpointID, status: .available)
            }
            if let nearbyPeer = peers.first(where: { $0.profileId == departedProfileId }),
               isExistingConnection?(nearbyPeer.profileId) == true,
               let currentProfile, currentProfile.id < nearbyPeer.profileId {
                scheduleAutomaticConnection(to: nearbyPeer)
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

    enum Awaiting {
        case graphResponse, graphComplete, contentInventory, inventoryReply, content, bundle, completion
    }

    struct Session {
        var expectedProfileId: ProfileID?
        var followUpReason: SyncReason?
        var localChallenge: Data? = nil
        var remoteProfile: Profile? = nil
        var localConnection: ProfileConnection? = nil
        var remoteConnection: ProfileConnection? = nil
        var didFinish = false
        var syncId: UUID?
        var awaiting: Awaiting?
        var peerInventory: NearbySyncInventory?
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
        case syncGraphComplete(id: UUID, graph: NearbySyncGraph)
        case syncContentInventory(id: UUID, inventory: NearbySyncInventory)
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
