#if DEBUG
import Foundation
import Network

/// Implements the same delegate contract as Nearby; the relay never interprets sync bytes.
/// All state, delegate calls and completions are confined to the main queue.
final class SocketTestTransport: PeerTransport {
    weak var delegate: PeerTransportDelegate?
    private let configuration: SocketTransportConfiguration
    private var connection: NWConnection?
    private var generation = UUID()
    private var buffer = Data()
    private var registered = false
    private var discovered: Set<String> = []
    private var links: [String: String] = [:]
    private var connected: Set<String> = []
    private var pending: [String: (Error?) -> Void] = [:]
    private var queuedBytes = 0
    private static let maximumFrame = 1_048_576

    init(configuration: SocketTransportConfiguration) { self.configuration = configuration }

    func start(context: Data) {
        stop()
        let generation = self.generation
        let connection = NWConnection(host: .init(configuration.host),
                                      port: .init(rawValue: configuration.port)!, using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, self.generation == generation else { return }
            switch state {
            case .ready:
                self.write(Frame(type: "register", endpoint: self.configuration.endpoint,
                                 context: context, token: self.configuration.token, version: 1))
                self.receive(generation: generation)
            case .failed(let error): self.fail(error)
            case .waiting(let error): self.fail(error)
            default: break
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.generation == generation, !self.registered else { return }
            self.fail(Self.error("Relay registration timed out."))
        }
    }

    func stop() {
        generation = UUID()
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        buffer.removeAll()
        registered = false
        discovered.removeAll()
        links.removeAll()
        connected.removeAll()
        queuedBytes = 0
        let callbacks = Array(pending.values)
        pending.removeAll()
        callbacks.forEach { $0(Self.error("Peer transport stopped.")) }
    }

    func requestConnection(to endpoint: PeerEndpointID, using context: Data,
                           completion: @escaping (Error?) -> Void) {
        guard discovered.contains(endpoint) else {
            completion(Self.error("Peer is not discoverable.")); return
        }
        submit(Frame(type: "request", endpoint: endpoint, context: context), completion: completion)
    }

    func send(_ data: Data, to endpoint: PeerEndpointID, completion: @escaping (Error?) -> Void) {
        guard connected.contains(endpoint), let link = links[endpoint] else {
            completion(Self.error("Peer is not connected.")); return
        }
        submit(Frame(type: "payload", endpoint: endpoint, link: link, data: data), completion: completion)
    }

    func disconnect(from endpoint: PeerEndpointID) {
        guard let link = links[endpoint] else { return }
        write(Frame(type: "disconnect", endpoint: endpoint, link: link))
    }

    private func submit(_ frame: Frame, completion: @escaping (Error?) -> Void) {
        guard registered, pending.count < 512 else {
            completion(Self.error("Relay unavailable or submission queue full.")); return
        }
        var frame = frame
        let id = UUID().uuidString
        frame.id = id
        pending[id] = completion
        write(frame)
        let generation = self.generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.generation == generation, self.pending[id] != nil else { return }
            self.fail(Self.error("Relay submission timed out."))
        }
    }

    private func write(_ frame: Frame) {
        guard let connection else { return }
        do {
            let body = try JSONEncoder().encode(frame)
            guard body.count <= Self.maximumFrame, queuedBytes + body.count + 4 <= 8 * Self.maximumFrame else {
                throw Self.error("Relay frame or output queue exceeds its limit.")
            }
            var length = UInt32(body.count).bigEndian
            var packet = withUnsafeBytes(of: &length) { Data($0) }
            packet.append(body)
            let size = packet.count
            queuedBytes += size
            let generation = self.generation
            connection.send(content: packet, completion: .contentProcessed { [weak self] error in
                guard let self, self.generation == generation else { return }
                self.queuedBytes -= size
                if let error { self.fail(error) }
            })
        } catch { fail(error) }
    }

    private func receive(generation: UUID) {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, self.generation == generation else { return }
            if let data { self.buffer.append(data) }
            do {
                while self.buffer.count >= 4 {
                    let size = self.buffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
                    guard size > 0, size <= Self.maximumFrame else { throw Self.error("Invalid relay frame length.") }
                    guard self.buffer.count >= size + 4 else { break }
                    let body = Data(self.buffer.dropFirst(4).prefix(size))
                    self.buffer = Data(self.buffer.dropFirst(size + 4))
                    try self.handle(JSONDecoder().decode(Frame.self, from: body))
                    guard self.generation == generation else { return }
                }
                if let error { throw error }
                if done { throw Self.error("Relay connection closed.") }
                self.receive(generation: generation)
            } catch { self.fail(error) }
        }
    }

    private func handle(_ frame: Frame) throws {
        if frame.type == "registered" {
            guard frame.version == 1, !registered else { throw Self.error("Invalid relay registration.") }
            registered = true
            return
        }
        if frame.type == "error" { throw Self.error(frame.message ?? "Relay error.") }
        guard registered else { throw Self.error("Relay event before registration.") }
        if frame.type == "ack" {
            guard let id = frame.id, let completion = pending.removeValue(forKey: id) else { return }
            completion(frame.message.map { Self.error($0) })
            return
        }
        guard let endpoint = frame.endpoint else { throw Self.error("Missing relay endpoint.") }
        switch frame.type {
        case "found":
            guard let context = frame.context else { throw Self.error("Missing discovery context.") }
            discovered.insert(endpoint)
            delegate?.transportDidFind(endpoint, context: context)
        case "lost":
            discovered.remove(endpoint)
            delegate?.transportDidLose(endpoint)
        case "connecting", "incoming":
            guard let link = frame.link else { throw Self.error("Missing connection identifier.") }
            links[endpoint] = link
            if frame.type == "connecting" {
                delegate?.transportDidChange(to: .connecting, for: endpoint)
            } else {
                guard let context = frame.context else { throw Self.error("Missing request context.") }
                let generation = self.generation
                var responded = false
                let reply: (Bool) -> Void = { [weak self] accepted in
                    guard let self, self.generation == generation, self.links[endpoint] == link, !responded else { return }
                    responded = true
                    self.write(Frame(type: "accept", endpoint: endpoint, link: link, accepted: accepted))
                }
                if let delegate {
                    delegate.transportDidRequestConnection(from: endpoint, context: context, connectionRequestHandler: reply)
                } else { reply(false) }
            }
        case "verify":
            guard let link = frame.link, links[endpoint] == link else { return }
            write(Frame(type: "verify", endpoint: endpoint, link: link,
                        accepted: delegate?.transportShouldAcceptVerification(from: endpoint) == true))
        case "connected":
            guard let link = frame.link, links[endpoint] == link else { return }
            connected.insert(endpoint)
            delegate?.transportDidChange(to: .connected, for: endpoint)
        case "rejected", "disconnected":
            guard let link = frame.link, links[endpoint] == link else { return }
            links.removeValue(forKey: endpoint)
            connected.remove(endpoint)
            delegate?.transportDidChange(to: frame.type == "rejected" ? .rejected : .disconnected, for: endpoint)
        case "payload":
            guard let link = frame.link, links[endpoint] == link, connected.contains(endpoint),
                  let data = frame.data else { return }
            delegate?.transportDidReceive(data, from: endpoint)
        default: throw Self.error("Unknown relay event.")
        }
    }

    private func fail(_ error: Error) {
        let lost = discovered
        let disconnected = Array(links.keys)
        stop()
        // Loss precedes disconnect so the engine cannot reconnect to an absent peer.
        lost.forEach { delegate?.transportDidLose($0) }
        disconnected.forEach { delegate?.transportDidChange(to: .disconnected, for: $0) }
        delegate?.transportDidFail(error)
    }

    private static func error(_ message: String) -> Error {
        NSError(domain: "SocketTestTransport", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private struct Frame: Codable {
        var type: String
        var id: String? = nil
        var endpoint: String? = nil
        var link: String? = nil
        var context: Data? = nil
        var data: Data? = nil
        var accepted: Bool? = nil
        var token: String? = nil
        var version: Int? = nil
        var message: String? = nil
    }
}

struct SocketTransportConfiguration {
    let host: String
    let port: UInt16
    let endpoint: String
    let token: String
}
#endif
