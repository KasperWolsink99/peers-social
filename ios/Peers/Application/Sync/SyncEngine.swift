import Combine
import Foundation

enum SyncError: LocalizedError {
    case invalidTransfer
    var errorDescription: String? { "The nearby transfer was invalid or incomplete." }
}

final class SyncEngine: ObservableObject {
    @Published private(set) var peers: [NearbyPeer] = []
    @Published private(set) var incomingRequest: IncomingNearbyRequest?
    @Published private(set) var errorMessage: String?
    @Published private(set) var transportError: String?
    @Published private(set) var lastSyncDates: [ProfileID: Date] = [:]

    var didEstablishConnection: ((Profile, ProfileConnection, ProfileConnection) -> Void)?
    var isExistingConnection: ((ProfileID) -> Bool)?
    var makeSyncInventory: ((InventoryScope) -> NearbySyncInventory?)?
    var dataService: (() -> SyncDataService?)?
    var applyRecords: (([SyncRecord], Data?, IncomingBatch) throws -> Void)?

    var didStartSync: ((PeerEndpointID, SyncReason) -> Void)?
    var didCompleteSync: ((PeerEndpointID, Bool) -> Void)?
    private static let protocolVersion = 1
    private static let maxChunks = 16
    private static let pageSize = 32
    private static let pageBytes = 240_000
    private static let window = 96 * 1024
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
    private var syncTimers: [PeerEndpointID: ScheduledTask] = [:]
    @Published private(set) var recentPeers: [ProfileID: NearbyPeer] = [:]
    @Published private(set) var events: [String] = []
    private var expiry: [ProfileID: ScheduledTask] = [:]
    private var retries: [ProfileID: ScheduledTask] = [:]
    private var attempts: [ProfileID: Int] = [:]
    private var blocked: Set<ProfileID> = []

    private func log(_ message: String) {
        events = Array((events + [ISO8601DateFormatter().string(from: Date()) + " " + message]).suffix(100))
    }

    private func watchRequest(_ endpoint: String, _ session: Session) {
        session.deadline = scheduler.schedule(after: 20) { [weak self, weak session] in
            guard let self, let session, self.sessions[endpoint] === session else { return }
            self.fail(endpointId: endpoint, message: "Connection timed out.", retry: true)
        }
    }

    private func autoConnect(_ id: ProfileID, retry: Bool = false) {
        guard let local = currentProfile, isExistingConnection?(id) == true,
              !blocked.contains(id), retries[id] == nil,
              let target = peers.first(where: { $0.profileId == id }),
              discoveredEndpoints.contains(target.endpointId),
              !sessions.values.contains(where: { $0.expectedProfileId == id }) else { return }
        let count = attempts[id, default: 0]
        if !retry && count == 0 && local.id < id { connect(to: target); return }
        // Stagger retries after a shared disconnect so only one peer usually dials.
        let backoff = [2, 5, 10, 30, 60][min(count, 4)]
        let delay = retry || count > 0 ? backoff + (local.id > id ? 2 : 0) : Int.random(in: 8...12)
        if retry { attempts[id] = min(count + 1, 4) }
        log("Connect in \(delay)s @\(target.username)")
        retries[id] = scheduler.schedule(after: Double(delay)) { [weak self] in
            guard let self else { return }
            self.retries[id] = nil
            guard let peer = self.peers.first(where: { $0.profileId == id }),
                  self.discoveredEndpoints.contains(peer.endpointId), !self.blocked.contains(id),
                  self.isExistingConnection?(id) == true,
                  !self.sessions.values.contains(where: { $0.expectedProfileId == id }) else { return }
            self.connect(to: peer)
        }
    }

    private var watchdog: ScheduledTask?
    private var nextScan = Date.distantFuture
    private var nextReset = Date.distantPast
    private var visible = false
    private var announcementData = Data()
    private var starting: [RadioService: Date] = [:]
    private var failures: [RadioService: Int] = [:]
    private var retryAt: [RadioService: Date] = [:]
    @Published private(set) var radioStatus: [RadioService: String] = [:]

    private func planScan() {
        nextScan = Date().addingTimeInterval((visible ? 30 : 120) + Double.random(in: -3...3))
    }

    func setNearbyVisible(_ value: Bool) {
        visible = value
        if nextScan > Date() { planScan() }
        if watchdog != nil { armWatchdog() }
    }

    func refreshNearby() {
        for peer in peers where discoveredEndpoints.contains(peer.endpointId) &&
            isExistingConnection?(peer.profileId) == true && !blocked.contains(peer.profileId) &&
            !sessions.values.contains(where: { $0.expectedProfileId == peer.profileId }) {
            connect(to: peer)
        }
        radioChanged("Manual refresh")
    }

    func radioChanged(_ reason: String) {
        guard transport is RefreshableTransport, watchdog != nil else { return }
        log(reason)
        nextScan = .distantPast
        for service in Array(retryAt.keys) { retryAt[service] = .distantPast }
        checkRadio()
    }

    func radioResult(_ service: RadioService, error: String?) {
        guard starting.removeValue(forKey: service) != nil else { return }
        if let error {
            let count = failures[service, default: 0]
            failures[service] = count + 1
            let delay = [2, 5, 10, 30, 60][min(count, 4)]
            retryAt[service] = Date().addingTimeInterval(Double(delay))
            radioStatus[service] = "Retrying · " + error
            log("\(service.rawValue) failed: \(error)")
        } else {
            failures[service] = 0
            retryAt[service] = nil
            radioStatus[service] = "Active"
            if service == .discovery { transportError = nil }
            log("\(service.rawValue) active")
        }
        armWatchdog()
    }

    private func armWatchdog() {
        watchdog?.invalidate()
        let deadlines = Array(retryAt.values) + [nextScan]
        let delay = min(10, max(0.1, deadlines.map(\.timeIntervalSinceNow).filter { $0 > 0 }.min() ?? 10))
        watchdog = scheduler.schedule(after: delay) { [weak self] in self?.checkRadio() }
    }

    private func markStarting(_ service: RadioService) {
        starting[service] = Date()
        retryAt[service] = nil
        radioStatus[service] = "Starting"
        log("Starting " + service.rawValue)
        if service == .discovery {
            planScan()
            // The new scan must establish reachability again. Keep live sessions intact.
            for endpoint in Array(discoveredEndpoints) { expireDiscovery(endpoint) }
        }
    }

    private func checkRadio() {
        guard let radio = transport as? RefreshableTransport else { return }
        for (service, date) in starting where date.timeIntervalSinceNow <= -20 {
            radioResult(service, error: "Start timed out")
        }
        armWatchdog()
        guard starting.isEmpty, pendingIncomingHandlers.isEmpty,
              sessions.values.allSatisfy({ $0.didFinish && $0.exchange == nil }) else { return }
        let due = RadioService.allCases.filter { service in
            if let date = retryAt[service] { return date <= Date() }
            return service == .discovery && nextScan <= Date()
        }
        guard !due.isEmpty else { return }
        let count = due.map { failures[$0, default: 0] }.max() ?? 0
        if count >= 5 && sessions.isEmpty && nextReset <= Date() {
            nextReset = Date().addingTimeInterval(300)
            log("Reset idle transport")
            radio.stop()
            RadioService.allCases.forEach(markStarting)
            radio.start(context: announcementData)
        } else {
            let services = count == 3 && sessions.isEmpty ? RadioService.allCases : due
            for service in services {
                markStarting(service)
                radio.restart(service)
            }
        }
    }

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
            if let radio = transport as? RefreshableTransport, radio.supportsRecovery {
                announcementData = context
                RadioService.allCases.forEach(markStarting)
                armWatchdog()
            }
            transport.start(context: context)
        } catch {
            errorMessage = error.localizedDescription
            transportError = errorMessage
        }
    }

    func updateCurrentProfile(_ profile: Profile) {
        currentProfile = profile
    }

    func stop() {
        watchdog?.invalidate()
        watchdog = nil
        starting.removeAll()
        failures.removeAll()
        retryAt.removeAll()
        radioStatus.removeAll()
        [expiry, retries].forEach { $0.values.forEach { $0.invalidate() } }
        expiry.removeAll()
        retries.removeAll()
        attempts.removeAll()
        blocked.removeAll()
        recentPeers.removeAll()
        events.removeAll()
        pendingIncomingHandlers.values.forEach { $0(false) }
        transport.stop()
        peers.removeAll()
        endpointPeers.removeAll()
        discoveredEndpoints.removeAll()
        incomingRequest = nil
        errorMessage = nil
        transportError = nil
        pendingIncomingHandlers.removeAll()
        syncTimers.values.forEach { $0.invalidate() }
        syncTimers.removeAll()
        cancelDebounce()
        sessions.values.forEach { $0.deadline?.invalidate() }
        sessions.removeAll()
    }

    func requestConnection(to peer: NearbyPeer) {
        guard let current = peers.first(where: { $0.profileId == peer.profileId }) else { return }
        blocked.remove(current.profileId)
        connect(to: current)
    }

    private func connect(to peer: NearbyPeer) {
        if let active = sessions.first(where: { $0.value.expectedProfileId == peer.profileId }) {
            if active.value.didFinish { beginSync(endpointId: active.key, reason: .manual) }
            return
        }
        guard !pendingIncomingHandlers.keys.contains(where: { self.peer($0)?.profileId == peer.profileId }) else { return }
        guard discoveredEndpoints.contains(peer.endpointId) else { return }
        retries.removeValue(forKey: peer.profileId)?.invalidate()
        syncTimers.removeValue(forKey: peer.endpointId)?.invalidate()
        guard let currentProfile,
              peer.profileId != currentProfile.id,
              let context = try? JSONEncoder().encode(Announcement(
                username: currentProfile.username,
                profileId: currentProfile.id,
                protocolVersion: Self.protocolVersion
              )) else { return }

        updatePeer(endpointId: peer.endpointId, status: .requesting)
        let session = Session(expectedProfileId: peer.profileId)
        sessions[peer.endpointId] = session
        log("Request @\(peer.username)")
        watchRequest(peer.endpointId, session)
        publishPeers()
        transport.requestConnection(to: peer.endpointId, using: context) { [weak self, weak session] error in
            guard let error, let session, self?.sessions[peer.endpointId] === session, session.localChallenge == nil else { return }
            self?.fail(endpointId: peer.endpointId, message: error.localizedDescription, retry: true)
        }
    }

    func respondToIncomingRequest(accept: Bool) {
        guard let request = incomingRequest,
              let handler = pendingIncomingHandlers.removeValue(forKey: request.endpointId)
        else { return }

        incomingRequest = nil
        if accept {
            let session = Session(expectedProfileId: request.profileId)
            sessions[request.endpointId] = session
            watchRequest(request.endpointId, session)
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
            guard chunkCount <= Self.maxChunks, let session = sessions[endpointId] else { throw SyncError.invalidTransfer }
            if !session.didFinish || session.exchange != nil { progress(endpointId, session) }
            for index in 0..<chunkCount {
                guard sessions[endpointId] === session else { return }
                let start = index * chunkSize
                let end = min(start + chunkSize, data.count)
                let packet = TransportPacket(
                    transferId: transferId, index: index, count: chunkCount,
                    data: data.subdata(in: start..<end)
                )
                let encodedPacket = try JSONEncoder().encode(packet)
                transport.send(encodedPacket, to: endpointId) { [weak self, weak session] error in
                    guard let error, let session, self?.sessions[endpointId] === session else { return }
                    self?.fail(endpointId: endpointId, message: error.localizedDescription, retry: true)
                }
            }
        } catch {
            fail(endpointId: endpointId, message: error.localizedDescription)
        }
    }

    private func beginAuthentication(endpointId: PeerEndpointID) {
        guard let profile = currentProfile else { return }
        guard let session = sessions[endpointId], session.localChallenge == nil else { return }
        session.localChallenge = randomChallenge()
        sessions[endpointId] = session
        updatePeer(endpointId: endpointId, status: .authenticating)
        send(.identity(profile: ProfileWire(profile), challenge: session.localChallenge!),
             to: endpointId)
    }

    private func receive(_ message: WireMessage, from endpointId: PeerEndpointID) {
        guard let currentProfile, let entityFactory else { return }
        guard let session = sessions[endpointId] else { return }

        if session.didFinish {
            switch message {
            case .identity, .proof, .connection: return
            default: break
            }
        }
        let inventoryBefore: NearbySyncInventory?
        switch message {
        case .proof, .connection, .syncRecords, .syncImage(_, _, _, _, _, _, true):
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
            finishIfReady(endpointId: endpointId)

        case let .syncStart(id):
            guard session.didFinish, let remote = session.remoteProfile else { return }
            if let active = session.exchange {
                guard active.phase == 0, active.page == 0, active.awaiting == .offer,
                      currentProfile.id > remote.id else { return }
            }
            let exchange = Exchange(id, peer: remote.id, started: clock.now)
            session.exchange = exchange
            updatePeer(endpointId: endpointId, status: .syncing)
            do { try offer(endpointId, exchange, remote.id) }
            catch { fail(endpointId: endpointId, message: error.localizedDescription) }

        default:
            guard let exchange = session.exchange else { return }
            do { try handleExchange(endpointId, session, exchange, message) }
            catch { fail(endpointId: endpointId, message: error.localizedDescription) }
        }
    }

    private func progress(_ endpoint: PeerEndpointID, _ session: Session) {
        session.deadline?.invalidate()
        session.deadline = scheduler.schedule(after: timing.inactivity) { [weak self, weak session] in
            guard let self, let session, self.sessions[endpoint] === session else { return }
            if session.exchange != nil { self.didCompleteSync?(endpoint, false) }
            self.fail(endpointId: endpoint, message: "Nearby transfer timed out.", retry: true)
        }
    }

    private func offer(_ endpoint: PeerEndpointID, _ x: Exchange, _ recipient: ProfileID) throws {
        if x.cursor == 0 {
            guard let service = dataService?() else { throw SyncError.invalidTransfer }
            x.source = try service.records(for: recipient, graph: x.phase < 2, commentLikes: x.commentLikes)
        }
        x.records = []
        var size = 0
        while x.cursor < x.source.count && x.records.count < Self.pageSize {
            let item = WireMessage.syncRecords(id: x.id, page: x.page, records: [x.source[x.cursor]])
            let bytes = try JSONEncoder().encode(item).count
            if bytes > Self.pageBytes {
                x.cursor += 1
                continue
            }
            if size + bytes > Self.pageBytes { break }
            x.records.append(x.source[x.cursor])
            size += bytes
            x.cursor += 1
        }
        x.last = x.cursor == x.source.count
        x.awaiting = .request
        send(.syncOffer(id: x.id, phase: x.phase, page: x.page, last: x.last, items: x.records.map(\.info), commentLikes: true), to: endpoint)
    }

    private func handleExchange(_ endpoint: PeerEndpointID, _ session: Session, _ x: Exchange,
                                _ message: WireMessage) throws {
        guard let service = dataService?(), let applyRecords else { throw SyncError.invalidTransfer }
        switch message {
        case let .syncOffer(id, phase, page, last, items, commentLikes):
            if x.phase < 2 { x.commentLikes = commentLikes == true }
            guard x.awaiting == .offer, id == x.id, page == x.page, phase == x.phase,
                  items.count <= Self.pageSize, last || !items.isEmpty,
                  items.allSatisfy({ ($0.kind == "profile" || $0.kind == "connection") == (phase < 2) })
            else { throw SyncError.invalidTransfer }
            if x.inventory == nil { x.inventory = makeSyncInventory?(phase < 2 ? .graph : .content) }
            guard let local = x.inventory else { throw SyncError.invalidTransfer }
            let indices = items.indices.filter { items[$0].missing(from: local) }
            x.last = last
            x.expected = indices.map { items[$0] }
            x.awaiting = .records
            send(.syncRequest(id: id, page: page, indices: indices), to: endpoint)

        case let .syncRequest(id, page, indices):
            guard x.awaiting == .request, id == x.id, page == x.page, indices.count <= x.records.count,
                  indices.allSatisfy({ x.records.indices.contains($0) }),
                  zip(indices, indices.dropFirst()).allSatisfy({ $0.0 < $0.1 }) else { throw SyncError.invalidTransfer }
            x.records = indices.map { x.records[$0] }
            x.awaiting = .fetchOrAck
            send(.syncRecords(id: id, page: page, records: x.records), to: endpoint)

        case let .syncRecords(id, page, records):
            guard x.awaiting == .records, id == x.id, page == x.page,
                  records.map(\.info) == x.expected else { throw SyncError.invalidTransfer }
            x.records = records
            try consume(endpoint, session, x)

        case let .syncFetch(id, page, record, image, offset):
            guard x.awaiting == .fetchOrAck, id == x.id, page == x.page, x.records.indices.contains(record),
                  x.records[record].info.hashes.indices.contains(image), offset == x.offset
            else { throw SyncError.invalidTransfer }
            if x.outgoing == nil {
                guard record > x.record || (record == x.record && image >= x.image) else { throw SyncError.invalidTransfer }
                x.record = record
                x.image = image
                x.outgoing = try service.media(x.records[record], index: image) ?? Data()
            }
            guard record == x.record, image == x.image, let data = x.outgoing,
                  data.count <= ImagePolicy.maximumBytes else { throw SyncError.invalidTransfer }
            if data.isEmpty { x.missingMedia = true }
            let end = min(offset + Self.window, data.count)
            let response = WireMessage.syncImage(id: id, page: page, record: record, image: image, offset: offset,
                                                  data: data.subdata(in: offset..<end), last: end == data.count)
            if end == data.count {
                x.outgoing = nil
                x.image += 1
                x.offset = 0
            } else { x.offset = end }
            send(response, to: endpoint)

        case let .syncImage(id, page, record, image, offset, data, last):
            guard x.awaiting == .image, id == x.id, page == x.page, record == x.record, image == x.image,
                  offset == x.incoming.count, data.count <= Self.window, last || data.count == Self.window,
                  offset + data.count <= ImagePolicy.maximumBytes else { throw SyncError.invalidTransfer }
            x.incoming.append(data)
            guard last else { fetch(endpoint, x); return }
            let bytes = x.incoming
            x.incoming = Data()
            let item = x.records[record]
            if bytes.isEmpty {
                x.missingMedia = true
                // The source lost this file. Allow the reverse phase to repair it.
                x.record += 1
                x.image = 0
            } else if case let .post(post) = item {
                try service.stage(post, index: image, bytes: bytes, incoming: x.incomingBatch)
                x.image += 1
            } else {
                guard case let .photo(photo) = item, PostImage(hash: photo.imageHash).matches(bytes)
                else { throw SyncError.invalidTransfer }
                try applyRecords([item], bytes, x.incomingBatch)
                x.record += 1
                x.image = 0
            }
            try consume(endpoint, session, x)

        case let .syncAck(id, page):
            guard x.awaiting == .fetchOrAck, id == x.id, page == x.page, x.outgoing == nil
            else { throw SyncError.invalidTransfer }
            try advance(endpoint, session, x, sentPage: true)

        default: throw SyncError.invalidTransfer
        }
    }

    private func fetch(_ endpoint: PeerEndpointID, _ x: Exchange) {
        x.awaiting = .image
        send(.syncFetch(id: x.id, page: x.page, record: x.record, image: x.image, offset: x.incoming.count), to: endpoint)
    }

    private func consume(_ endpoint: PeerEndpointID, _ session: Session, _ x: Exchange) throws {
        guard let service = dataService?(), let applyRecords else { throw SyncError.invalidTransfer }
        while x.record < x.records.count {
            let record = x.records[x.record]
            // The graph phase may have rejected an author's profile. Keep wire indices intact.
            if case let .photo(photo) = record, x.inventory?.profiles[photo.profileId] == nil {
                x.record += 1
                continue
            }
            if case let .post(post) = record {
                guard x.inventory?.profiles[post.posterId] != nil,
                      TextLimit.description.acceptsSigned(post.description) else {
                    x.record += 1
                    continue
                }
                // Verify the signed hash list before consulting the local image store.
                guard let currentProfile else { throw SyncError.invalidTransfer }
                if x.image == 0 { try service.validatePost(post, viewer: currentProfile.id) }
                while x.image < post.images.count {
                    guard try service.hasImage(post.images[x.image]) else { break }
                    x.image += 1
                }
            }
            if x.image < record.info.hashes.count {
                fetch(endpoint, x)
                return
            }
            let start = x.record
            x.record += 1
            while x.record < x.records.count && x.records[x.record].info.hashes.isEmpty { x.record += 1 }
            try applyRecords(Array(x.records[start..<x.record]), nil, x.incomingBatch)
            x.image = 0
        }
        send(.syncAck(id: x.id, page: x.page), to: endpoint)
        if sessions[endpoint] === session { try advance(endpoint, session, x, sentPage: false) }
    }

    private func advance(_ endpoint: PeerEndpointID, _ session: Session, _ x: Exchange, sentPage: Bool) throws {
        x.page += 1
        x.record = 0
        x.image = 0
        x.records = []
        x.expected = []
        if x.last {
            x.phase += 1
            x.cursor = 0
            x.source = []
            x.inventory = nil
        }
        guard let remote = session.remoteProfile else { throw SyncError.invalidTransfer }
        if x.phase == 4 {
            session.exchange = nil
            session.deadline?.invalidate()
            if x.missingMedia {
                updatePeer(endpointId: endpoint, status: .failed("Some nearby images were unavailable."))
            } else {
                try dataService?()?.finishBatch(remote.id)
                recordSuccessfulSync(with: remote.id)
                updatePeer(endpointId: endpoint, status: .connected)
            }
            finishSync(endpointId: endpoint, succeeded: !x.missingMedia)
        } else if sentPage != x.last {
            // The sender keeps its turn between pages and hands it over at the phase boundary.
            try offer(endpoint, x, remote.id)
        } else {
            x.awaiting = .offer
            progress(endpoint, session)
        }
    }

    private func finishIfReady(endpointId: PeerEndpointID) {
        guard let session = sessions[endpointId],
              !session.didFinish,
              let currentProfile,
              let profile = session.remoteProfile,
              let localConnection = session.localConnection,
              let remoteConnection = session.remoteConnection
        else { return }

        session.deadline?.invalidate()
        session.didFinish = true
        attempts[profile.id] = nil
        blocked.remove(profile.id)
        errorMessage = nil
        log("Authenticated @\(profile.username)")
        updatePeer(endpointId: endpointId, status: .connected)
        didEstablishConnection?(profile, localConnection, remoteConnection)
        if currentProfile.id < profile.id {
            requestSync(.peerConnected(endpointId))
        }
    }

    private func beginSync(endpointId: PeerEndpointID, reason: SyncReason) {
        guard let session = sessions[endpointId], session.didFinish else { return }
        guard session.exchange == nil else {
            if reason == .manual || reason == .localDataChanged {
                session.followUpReason = reason
            }
            return
        }
        let syncId = UUID()
        guard let remote = session.remoteProfile else { return }
        session.exchange = Exchange(syncId, peer: remote.id, started: clock.now)
        updatePeer(endpointId: endpointId, status: .syncing)
        log("Sync \(reason.rawValue) \(endpointId)")
        didStartSync?(endpointId, reason)
        send(.syncStart(id: syncId), to: endpointId)
    }

    private func finishSync(endpointId: PeerEndpointID, succeeded: Bool) {
        log("Sync \(succeeded ? "completed" : "failed") \(endpointId)")
        didCompleteSync?(endpointId, succeeded)
        // Also retry failed exchanges at the fallback interval, avoiding a hot loop.
        scheduleNextSync(endpointId: endpointId)
        guard let session = sessions[endpointId], let reason = session.followUpReason else { return }
        session.followUpReason = nil
        beginSync(endpointId: endpointId, reason: reason)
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
        expiry.removeValue(forKey: peer.profileId)?.invalidate()
        recentPeers[peer.profileId] = nil
        endpointPeers.removeAll { $0.endpointId == peer.endpointId }
        endpointPeers.append(peer)
        publishPeers()
    }

    private func removePeer(_ endpointId: PeerEndpointID) {
        guard let lost = peer(endpointId) else { return }
        endpointPeers.removeAll { $0.endpointId == endpointId }
        if !endpointPeers.contains(where: { $0.profileId == lost.profileId }) {
            let id = lost.profileId
            recentPeers[id] = lost
            expiry[id] = scheduler.schedule(after: 20) { [weak self] in
                self?.recentPeers[id] = nil
                self?.expiry[id] = nil
                self?.attempts[id] = nil
            }
        }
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

    private func fail(endpointId: PeerEndpointID, message: String, retry: Bool = false) {
        let id = peer(endpointId)?.profileId
        log("Failed \(endpointId) \(message)")
        if let id, !retry, isExistingConnection?(id) == true {
            blocked.insert(id)
            retries.removeValue(forKey: id)?.invalidate()
        }
        updatePeer(endpointId: endpointId, status: .failed(message))
        errorMessage = message
        sessions.removeValue(forKey: endpointId)?.deadline?.invalidate()
        if !discoveredEndpoints.contains(endpointId) { removePeer(endpointId) }
        else { publishPeers() }
        syncTimers.removeValue(forKey: endpointId)?.invalidate()
        transport.disconnect(from: endpointId)
        if retry, let id { autoConnect(id, retry: true) }
    }
}

extension SyncEngine: PeerTransportDelegate {
    func transportDidFail(_ error: Error) {
        log("Transport error: \(error.localizedDescription)")
        errorMessage = error.localizedDescription
        transportError = errorMessage
    }

    func transportDidFind(_ endpointID: PeerEndpointID, context: Data) {
        guard let announcement = try? JSONDecoder().decode(Announcement.self, from: context),
              TextLimit.username.acceptsSigned(announcement.username),
              announcement.protocolVersion == Self.protocolVersion,
              announcement.profileId != currentProfile?.id else { return }
        transportError = nil
        log("Found @\(announcement.username) \(endpointID)")
        discoveredEndpoints.insert(endpointID)

        let found = NearbyPeer(
            endpointId: endpointID,
            profileId: announcement.profileId,
            username: announcement.username,
            status: peer(endpointID)?.status ?? .available
        )
        rememberPeer(found)

        autoConnect(announcement.profileId)
    }

    func transportDidLose(_ endpointID: PeerEndpointID) {
        log("Lost \(endpointID)")
        expireDiscovery(endpointID)
    }

    private func expireDiscovery(_ endpointID: PeerEndpointID) {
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
              TextLimit.username.acceptsSigned(announcement.username),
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
        log("Incoming @\(announcement.username) \(endpointID)")
        if let known = peer(endpointID), known.profileId != announcement.profileId {
            connectionRequestHandler(false)
            return
        }
        if peer(endpointID) == nil {
            rememberPeer(NearbyPeer(endpointId: endpointID, profileId: announcement.profileId,
                                   username: announcement.username, status: .available))
        }
        if isExistingConnection?(announcement.profileId) == true {
            if let active = sessions[endpointID] {
                guard active.localChallenge == nil, let local = currentProfile, local.id > announcement.profileId else {
                    connectionRequestHandler(false)
                    return
                }
                active.deadline?.invalidate()
            }
            retries.removeValue(forKey: announcement.profileId)?.invalidate()
            let session = Session(expectedProfileId: announcement.profileId)
            sessions[endpointID] = session
            watchRequest(endpointID, session)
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
        guard let session = sessions[endpointID] else { return }
        guard data.count <= 32_768, let packet = try? JSONDecoder().decode(TransportPacket.self, from: data),
              (1...Self.maxChunks).contains(packet.count), (1...20_000).contains(packet.data.count) else {
            fail(endpointId: endpointID, message: "A nearby device sent an invalid message.")
            return
        }
        let transfer = session.transfer ?? IncomingTransfer(packet)
        guard transfer.id == packet.transferId, transfer.count == packet.count, packet.index == transfer.next else {
            fail(endpointId: endpointID, message: "A nearby transfer was inconsistent.")
            return
        }
        transfer.data.append(packet.data)
        transfer.next += 1
        if transfer.next < transfer.count {
            session.transfer = transfer
            progress(endpointID, session)
            return
        }
        session.transfer = nil
        guard let message = try? JSONDecoder().decode(WireMessage.self, from: transfer.data) else {
            fail(endpointId: endpointID, message: "A nearby device sent an invalid message.")
            return
        }
        receive(message, from: endpointID)
        if session.didFinish && session.exchange == nil { session.deadline?.invalidate() }
    }

    func transportDidChange(to state: PeerConnectionState, for endpointID: PeerEndpointID) {
        log("\(state) \(endpointID)")
        switch state {
        case .connected:
            beginAuthentication(endpointId: endpointID)
        case .rejected:
            clearIncomingRequest(from: endpointID)
            fail(endpointId: endpointID, message: "The connection request was declined.")
        case .disconnected:
            let departedProfileId = peer(endpointID)?.profileId
            clearIncomingRequest(from: endpointID)
            sessions.removeValue(forKey: endpointID)?.deadline?.invalidate()
            syncTimers.removeValue(forKey: endpointID)?.invalidate()
            if !discoveredEndpoints.contains(endpointID) {
                removePeer(endpointID)
            } else if let previous = peer(endpointID) {
                switch previous.status {
                case .failed: break // Keep the reason visible until the next attempt.
                default: updatePeer(endpointId: endpointID, status: .available)
                }
            }
            if let departedProfileId { autoConnect(departedProfileId, retry: true) }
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

    enum Awaiting { case offer, request, records, fetchOrAck, image }

    // Responder graph, initiator graph, responder content, initiator content.
    final class Exchange {
        let id: UUID
        var missingMedia = false
        var phase = 0
        var page = 0
        var awaiting = Awaiting.offer
        var inventory: NearbySyncInventory?
        var commentLikes = false
        var source: [SyncRecord] = []
        var cursor = 0
        var last = false
        var expected: [RecordInfo] = []
        var records: [SyncRecord] = []
        var record = 0
        var image = 0
        var outgoing: Data?
        var offset = 0
        var incoming = Data()
        let incomingBatch: IncomingBatch
        init(_ id: UUID, peer: ProfileID, started: Date) {
            self.id = id
            incomingBatch = IncomingBatch(peer: peer, started: started)
        }
    }

    final class Session {
        var expectedProfileId: ProfileID?
        init(expectedProfileId: ProfileID?) { self.expectedProfileId = expectedProfileId }
        var followUpReason: SyncReason?
        var localChallenge: Data? = nil
        var remoteProfile: Profile? = nil
        var localConnection: ProfileConnection? = nil
        var remoteConnection: ProfileConnection? = nil
        var didFinish = false
        var exchange: Exchange?
        var deadline: ScheduledTask?
        var transfer: IncomingTransfer?
    }

    struct TransportPacket: Codable {
        let transferId: UUID
        let index: Int
        let count: Int
        let data: Data
    }

    final class IncomingTransfer {
        let id: UUID
        let count: Int
        var next = 0
        var data = Data()
        init(_ packet: TransportPacket) { id = packet.transferId; count = packet.count }
    }

    enum WireMessage: Codable {
        case identity(profile: ProfileWire, challenge: Data)
        case proof(signature: Data)
        case connection(ConnectionWire)
        case syncStart(id: UUID)
        case syncOffer(id: UUID, phase: Int, page: Int, last: Bool, items: [RecordInfo], commentLikes: Bool?)
        case syncRequest(id: UUID, page: Int, indices: [Int])
        case syncRecords(id: UUID, page: Int, records: [SyncRecord])
        case syncFetch(id: UUID, page: Int, record: Int, image: Int, offset: Int)
        case syncImage(id: UUID, page: Int, record: Int, image: Int, offset: Int, data: Data, last: Bool)
        case syncAck(id: UUID, page: Int)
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
