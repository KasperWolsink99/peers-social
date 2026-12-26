import Foundation

typealias PeerEndpointID = String

enum PeerConnectionState {
    case connecting, connected, rejected, disconnected
}

/// Implementations deliver delegate events and completions on the main queue.
/// Sends preserve packet boundaries. Completion reports submission errors, not
/// acknowledgement by the peer; the sync protocol tracks exchange completion.
/// stop tears down discovery and connections.
protocol PeerTransport: AnyObject {
    var delegate: PeerTransportDelegate? { get set }
    func start(context: Data)
    func stop()
    func requestConnection(to endpoint: PeerEndpointID, using context: Data,
                           completion: @escaping (Error?) -> Void)
    func send(_ data: Data, to endpoint: PeerEndpointID,
              completion: @escaping (Error?) -> Void)
    func disconnect(from endpoint: PeerEndpointID)
}

enum RadioService: String, CaseIterable { case advertising, discovery }

protocol RefreshableTransport: PeerTransport {
    var supportsRecovery: Bool { get }
    func restart(_ service: RadioService)
}

protocol PeerTransportDelegate: AnyObject {
    func radioResult(_ service: RadioService, error: String?)
    func radioChanged(_ reason: String)
    func transportDidFail(_ error: Error)
    func transportDidFind(_ endpoint: PeerEndpointID, context: Data)
    func transportDidLose(_ endpoint: PeerEndpointID)
    func transportDidRequestConnection(from endpoint: PeerEndpointID, context: Data,
                                       connectionRequestHandler: @escaping (Bool) -> Void)
    func transportShouldAcceptVerification(from endpoint: PeerEndpointID) -> Bool
    func transportDidReceive(_ data: Data, from endpoint: PeerEndpointID)
    func transportDidChange(to state: PeerConnectionState, for endpoint: PeerEndpointID)
}
