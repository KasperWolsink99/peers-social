#if DEBUG
import Foundation
import Network

/// Retained by AppComposition only during an explicitly enabled test launch.
@MainActor
final class TestHTTPServer {
    private let listener: NWListener
    private let router: TestHTTPRouter
    private let configuration: TestModeConfiguration
    private var connections: [UUID: TestHTTPConnection] = [:]

    init(application: PeersApplication, configuration: TestModeConfiguration) throws {
        self.configuration = configuration
        router = TestHTTPRouter(application: application, configuration: configuration)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: NWEndpoint.Port(rawValue: configuration.port)!
        )
        listener = try NWListener(using: parameters)
    }

    func start() {
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    print("Peers test HTTP ready: http://127.0.0.1:\(self.configuration.port) " +
                          "runID=\(self.configuration.runID)")
                case .failed(let error):
                    // A runner must not accidentally hit another process on this port.
                    self.stop()
                    fatalError("Test HTTP listener failed: \(error)")
                case .waiting(let error):
                    print("Peers test HTTP waiting: \(error)")
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [weak self] in
                guard let self else { connection.cancel(); return }
                guard self.connections.count < 16 else { connection.cancel(); return }
                let id = UUID()
                let client = TestHTTPConnection(connection: connection, router: self.router) { [weak self] in
                    self?.connections.removeValue(forKey: id)
                }
                self.connections[id] = client
                client.start()
            }
        }
        listener.start(queue: .main)
    }

    func stop() {
        listener.newConnectionHandler = nil
        listener.stateUpdateHandler = nil
        listener.cancel()
        for client in Array(connections.values) { client.close() }
        connections.removeAll()
    }
}

@MainActor
private final class TestHTTPConnection {
    private let connection: NWConnection
    private let router: TestHTTPRouter
    private let onClose: () -> Void
    private var parser = TestHTTPRequestParser()
    private var timeout: DispatchWorkItem?
    private var responding = false
    private var closed = false

    init(connection: NWConnection, router: TestHTTPRouter, onClose: @escaping () -> Void) {
        self.connection = connection
        self.router = router
        self.onClose = onClose
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                switch state {
                case .failed, .cancelled: self?.close()
                default: break
                }
            }
        }
        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in self?.close() }
        }
        self.timeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
        connection.start(queue: .main)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
            [weak self] data, _, complete, error in
            Task { @MainActor [weak self] in
                guard let self, !self.closed, !self.responding else { return }
                guard error == nil else { self.close(); return }
                do {
                    if let request = try self.parser.append(data ?? Data()) {
                        self.respond(self.router.handle(request))
                    } else if complete {
                        self.respond(.failure(TestHTTPFailure(
                            status: 400, code: "incomplete_request", message: "The request ended before its body was complete.")))
                    } else {
                        self.receive()
                    }
                } catch let failure as TestHTTPFailure {
                    self.respond(.failure(failure))
                } catch {
                    self.respond(.failure(TestHTTPFailure(
                        status: 500, code: "internal_error", message: "Could not read the request.")))
                }
            }
        }
    }

    private func respond(_ response: TestHTTPResponse) {
        guard !closed, !responding else { return }
        responding = true
        connection.send(content: response.bytes, contentContext: .finalMessage, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor [weak self] in self?.close() }
        })
    }

    func close() {
        guard !closed else { return }
        closed = true
        timeout?.cancel()
        timeout = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        onClose()
    }
}
#endif
