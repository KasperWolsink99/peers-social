import Foundation
import NearbyConnections

/// The only component that knows about Google's Nearby Connections SDK.
final class NearbyTransport: NSObject, PeerTransport {
    weak var delegate: PeerTransportDelegate?
    private let serviceID: String
    private var manager: ConnectionManager?
    private var advertiser: Advertiser?
    private var discoverer: Discoverer?

    init(serviceID: String) { self.serviceID = serviceID }

    func start(context: Data) {
#if targetEnvironment(simulator)
        delegate?.transportDidFail(NearbyTransportError.physicalDeviceRequired)
#else
        let manager = ConnectionManager(serviceID: serviceID, strategy: .cluster, queue: .main)
        manager.delegate = self
        let advertiser = Advertiser(connectionManager: manager)
        advertiser.delegate = self
        let discoverer = Discoverer(connectionManager: manager)
        discoverer.delegate = self
        self.manager = manager
        self.advertiser = advertiser
        self.discoverer = discoverer
        advertiser.startAdvertising(using: context) { [weak self] error in
            if let error { self?.delegate?.transportDidFail(error) }
        }
        discoverer.startDiscovery { [weak self] error in
            if let error { self?.delegate?.transportDidFail(error) }
        }
#endif
    }

    func stop() {
        advertiser?.stopAdvertising()
        discoverer?.stopDiscovery()
        advertiser = nil
        discoverer = nil
        manager = nil
    }

    func requestConnection(to endpoint: PeerEndpointID, using context: Data,
                           completion: @escaping (Error?) -> Void) {
        discoverer?.requestConnection(to: endpoint, using: context) { completion($0) }
    }

    func send(_ data: Data, to endpoint: PeerEndpointID,
              completion: @escaping (Error?) -> Void) {
        manager?.send(data, to: [endpoint]) { completion($0) }
    }

    func disconnect(from endpoint: PeerEndpointID) { manager?.disconnect(from: endpoint) }
}

extension NearbyTransport: DiscovererDelegate {
    func discoverer(_ discoverer: Discoverer, didFind endpointID: EndpointID, with context: Data) {
        delegate?.transportDidFind(endpointID, context: context)
    }

    func discoverer(_ discoverer: Discoverer, didLose endpointID: EndpointID) {
        delegate?.transportDidLose(endpointID)
    }
}

extension NearbyTransport: AdvertiserDelegate {
    func advertiser(_ advertiser: Advertiser,
                    didReceiveConnectionRequestFrom endpointID: EndpointID,
                    with context: Data,
                    connectionRequestHandler: @escaping (Bool) -> Void) {
        guard let delegate else { connectionRequestHandler(false); return }
        delegate.transportDidRequestConnection(from: endpointID, context: context,
                                                connectionRequestHandler: connectionRequestHandler)
    }
}

extension NearbyTransport: ConnectionManagerDelegate {
    func connectionManager(_ connectionManager: ConnectionManager,
                           didReceive verificationCode: String, from endpointID: EndpointID,
                           verificationHandler: @escaping (Bool) -> Void) {
        verificationHandler(delegate?.transportShouldAcceptVerification(from: endpointID) == true)
    }

    func connectionManager(_ connectionManager: ConnectionManager, didReceive data: Data,
                           withID payloadID: PayloadID, from endpointID: EndpointID) {
        delegate?.transportDidReceive(data, from: endpointID)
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
        let peerState: PeerConnectionState = switch state {
        case .connecting: .connecting
        case .connected: .connected
        case .rejected: .rejected
        case .disconnected: .disconnected
        }
        delegate?.transportDidChange(to: peerState, for: endpointID)
    }
}

private enum NearbyTransportError: LocalizedError {
    case physicalDeviceRequired
    var errorDescription: String? { "Nearby connections require a physical device." }
}
