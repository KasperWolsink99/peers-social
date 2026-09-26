import Combine
import Foundation
import NearbyConnections

struct NearbyPeer: Identifiable {
    enum Status: Equatable {
        case available
        case requesting
        case authenticating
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

    var didEstablishConnection: ((Profile, ProfileConnection, ProfileConnection) -> Void)?

    private static let serviceId = "com.example.peers"
    private static let protocolVersion = 1

    private var currentProfile: Profile?
    private var entityFactory: SignedEntityFactory?
    private var connectionManager: ConnectionManager?
    private var advertiser: Advertiser?
    private var discoverer: Discoverer?
    private var pendingIncomingHandlers: [EndpointID: (Bool) -> Void] = [:]
    private var sessions: [EndpointID: Session] = [:]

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

    func stop() {
        advertiser?.stopAdvertising()
        discoverer?.stopDiscovery()
        pendingIncomingHandlers.values.forEach { $0(false) }
        peers.removeAll()
        incomingRequest = nil
        errorMessage = nil
        pendingIncomingHandlers.removeAll()
        sessions.removeAll()
        advertiser = nil
        discoverer = nil
        connectionManager = nil
    }

    func requestConnection(to peer: NearbyPeer) {
        guard let currentProfile,
              peer.profileId != currentProfile.id,
              let context = try? JSONEncoder().encode(Announcement(
                username: currentProfile.username,
                profileId: currentProfile.id,
                protocolVersion: Self.protocolVersion
              )) else { return }

        updatePeer(endpointId: peer.endpointId, status: .requesting)
        sessions[peer.endpointId] = Session(expectedProfileId: peer.profileId)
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

    private func send(_ message: WireMessage, to endpointId: EndpointID) {
        do {
            let data = try JSONEncoder().encode(message)
            connectionManager?.send(data, to: [endpointId]) { [weak self] error in
                guard let error else { return }
                self?.fail(endpointId: endpointId, message: error.localizedDescription)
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
    }

    func discoverer(_ discoverer: Discoverer, didLose endpointID: EndpointID) {
        guard sessions[endpointID] == nil else { return }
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
        guard let message = try? JSONDecoder().decode(WireMessage.self, from: data) else {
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
            if peer(endpointID)?.status == .authenticating ||
                peer(endpointID)?.status == .requesting {
                updatePeer(endpointId: endpointID, status: .available)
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
        var localChallenge: Data? = nil
        var remoteProfile: Profile? = nil
        var localConnection: ProfileConnection? = nil
        var remoteConnection: ProfileConnection? = nil
        var didFinish = false
    }

    enum WireMessage: Codable {
        case identity(profile: ProfileWire, challenge: Data)
        case proof(signature: Data)
        case connection(ConnectionWire)
    }

    struct ProfileWire: Codable {
        let id: ProfileID
        let publicKey: Data
        let username: String
        let name: String
        let bio: String
        let revision: UInt64
        let formatVersion: Int
        let signature: Data

        init(_ profile: Profile) {
            id = profile.id
            publicKey = profile.publicKey
            username = profile.username
            name = profile.name
            bio = profile.bio
            revision = profile.revision
            formatVersion = profile.formatVersion
            signature = profile.signature
        }

        var profile: Profile? {
            Profile(id: id, publicKey: publicKey, username: username, name: name, bio: bio,
                    revision: revision, formatVersion: formatVersion, signature: signature)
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
