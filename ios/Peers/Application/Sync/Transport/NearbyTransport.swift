import Foundation

#if targetEnvironment(simulator)
/// Simulator builds use the socket transport in test mode and have no native radio.
final class NearbyTransport: RefreshableTransport {
    weak var delegate: PeerTransportDelegate?
    let supportsRecovery = false

    init(serviceID: String) {}

    func start(context: Data) {
        delegate?.transportDidFail(NearbyTransportError.physicalDeviceRequired)
    }

    func stop() {}
    func restart(_ service: RadioService) {}
    func disconnect(from endpoint: PeerEndpointID) {}

    func requestConnection(to endpoint: PeerEndpointID, using context: Data,
                           completion: @escaping (Error?) -> Void) {
        completion(NearbyTransportError.physicalDeviceRequired)
    }

    func send(_ data: Data, to endpoint: PeerEndpointID, completion: @escaping (Error?) -> Void) {
        completion(NearbyTransportError.physicalDeviceRequired)
    }
}

private enum NearbyTransportError: LocalizedError {
    case physicalDeviceRequired
    var errorDescription: String? { "Nearby connections require a physical device." }
}
#else
import Network
import UIKit
import CoreBluetooth
import NearbyConnections

/// The only component that knows about Google's Nearby Connections SDK.
final class NearbyTransport: NSObject, RefreshableTransport, CBCentralManagerDelegate {
    weak var delegate: PeerTransportDelegate?
    private var context = Data()
    private var operations: [RadioService: UUID] = [:]
    private var network: NWPathMonitor?
    private var bluetooth: CBCentralManager?
    private var previousBluetooth: CBManagerState?
    private var wifiAvailable: Bool?
    private var foreground: NSObjectProtocol?
    private let serviceID: String
    private var manager: ConnectionManager?
    private var advertiser: Advertiser?
    private var discoverer: Discoverer?

    init(serviceID: String) { self.serviceID = serviceID }

    let supportsRecovery = true

    func start(context: Data) {
        let manager = ConnectionManager(serviceID: serviceID, strategy: .cluster, queue: .main)
        manager.delegate = self
        let advertiser = Advertiser(connectionManager: manager)
        advertiser.delegate = self
        let discoverer = Discoverer(connectionManager: manager)
        discoverer.delegate = self
        self.manager = manager
        self.advertiser = advertiser
        self.discoverer = discoverer
        self.context = context
        for service in RadioService.allCases { run(service, restart: false) }
        foreground = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.delegate?.radioChanged("Foreground") }
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        network = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            guard let self, let monitor, monitor === self.network else { return }
            let available = path.status == .satisfied
            if self.wifiAvailable == false && available { self.delegate?.radioChanged("Wi-Fi restored") }
            self.wifiAvailable = available
        }
        monitor.start(queue: .main)
        bluetooth = CBCentralManager(delegate: self, queue: .main,
                                     options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === bluetooth else { return }
        if let previousBluetooth, previousBluetooth != .poweredOn && central.state == .poweredOn {
            delegate?.radioChanged("Bluetooth restored")
        }
        previousBluetooth = central.state
    }

    func restart(_ service: RadioService) { run(service, restart: true) }

    private func run(_ service: RadioService, restart: Bool) {
        let token = UUID()
        operations[service] = token
        let finish: (Error?) -> Void = { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.operations[service] == token else { return }
                self.delegate?.radioResult(service, error: error.map(Self.describe))
            }
        }
        let start: (Error?) -> Void = { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.operations[service] == token else { return }
                if let error { finish(error); return }
                switch service {
                case .advertising: self.advertiser?.startAdvertising(using: self.context, completionHandler: finish)
                case .discovery: self.discoverer?.startDiscovery(completionHandler: finish)
                }
            }
        }
        if !restart { start(nil); return }
        switch service {
        case .advertising: advertiser?.stopAdvertising(completionHandler: start)
        case .discovery: discoverer?.stopDiscovery(completionHandler: start)
        }
    }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == "com.google.nearby.connections.error", ns.code == 13 {
            return "Wi-Fi LAN error (13)"
        }
        return error.localizedDescription
    }

    func stop() {
        operations.removeAll()
        if let foreground { NotificationCenter.default.removeObserver(foreground) }
        foreground = nil
        network?.cancel()
        network = nil
        bluetooth = nil
        previousBluetooth = nil
        wifiAvailable = nil
        advertiser?.stopAdvertising()
        discoverer?.stopDiscovery()
        advertiser = nil
        discoverer = nil
        manager = nil
    }

    private func complete(_ error: Error?, _ completion: @escaping (Error?) -> Void) {
        DispatchQueue.main.async {
            guard let error else { completion(nil); return }
            let ns = error as NSError
            completion(NSError(domain: ns.domain, code: ns.code,
                               userInfo: [NSLocalizedDescriptionKey: Self.describe(error)]))
        }
    }

    func requestConnection(to endpoint: PeerEndpointID, using context: Data,
                           completion: @escaping (Error?) -> Void) {
        discoverer?.requestConnection(to: endpoint, using: context) { [weak self] in self?.complete($0, completion) }
    }

    func send(_ data: Data, to endpoint: PeerEndpointID,
              completion: @escaping (Error?) -> Void) {
        manager?.send(data, to: [endpoint]) { [weak self] in self?.complete($0, completion) }
    }

    func disconnect(from endpoint: PeerEndpointID) { manager?.disconnect(from: endpoint) }
}

extension NearbyTransport: DiscovererDelegate {
    func discoverer(_ discoverer: Discoverer, didFind endpointID: EndpointID, with context: Data) {
        guard discoverer === self.discoverer else { return }
        delegate?.transportDidFind(endpointID, context: context)
    }

    func discoverer(_ discoverer: Discoverer, didLose endpointID: EndpointID) {
        guard discoverer === self.discoverer else { return }
        delegate?.transportDidLose(endpointID)
    }
}

extension NearbyTransport: AdvertiserDelegate {
    func advertiser(_ advertiser: Advertiser,
                    didReceiveConnectionRequestFrom endpointID: EndpointID,
                    with context: Data,
                    connectionRequestHandler: @escaping (Bool) -> Void) {
        guard advertiser === self.advertiser, let delegate else { connectionRequestHandler(false); return }
        delegate.transportDidRequestConnection(from: endpointID, context: context,
                                                connectionRequestHandler: connectionRequestHandler)
    }
}

extension NearbyTransport: ConnectionManagerDelegate {
    func connectionManager(_ connectionManager: ConnectionManager,
                           didReceive verificationCode: String, from endpointID: EndpointID,
                           verificationHandler: @escaping (Bool) -> Void) {
        verificationHandler(connectionManager === manager && delegate?.transportShouldAcceptVerification(from: endpointID) == true)
    }

    func connectionManager(_ connectionManager: ConnectionManager, didReceive data: Data,
                           withID payloadID: PayloadID, from endpointID: EndpointID) {
        guard connectionManager === manager else { return }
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
        guard connectionManager === manager else { return }
        let peerState: PeerConnectionState = switch state {
        case .connecting: .connecting
        case .connected: .connected
        case .rejected: .rejected
        case .disconnected: .disconnected
        }
        delegate?.transportDidChange(to: peerState, for: endpointID)
    }
}
#endif
