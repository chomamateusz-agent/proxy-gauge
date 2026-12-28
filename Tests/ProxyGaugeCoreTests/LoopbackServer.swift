#if canImport(Network)
import Foundation
import Network
import Synchronization

struct LoopbackResponse: Sendable {
    var status = "200 OK"
    var headers: [String: String] = [:]
    var body = ""

    var wire: Data {
        let head = ["HTTP/1.1 \(status)"]
            + headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
            + ["Content-Length: \(body.utf8.count)", "Connection: close"]
        return Data((head.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8)
    }
}

final class LoopbackServer: Sendable {
    typealias Answer = @Sendable (_ path: String, _ server: LoopbackServer) -> LoopbackResponse

    let port: UInt16
    private let listener: NWListener
    private let answer: Answer
    private let queue = DispatchQueue(label: "LoopbackServer")
    private let paths = Mutex<[String]>([])
    private let readiness = Mutex<CheckedContinuation<Void, any Error>?>(nil)

    var requestedPaths: [String] { paths.withLock { $0 } }

    func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    static func start(_ answer: @escaping Answer) async throws -> LoopbackServer {
        var lastError: any Error = POSIXError(.EADDRINUSE)
        for port in (9000...9999).shuffled().prefix(20) {
            do {
                return try await LoopbackServer(port: UInt16(port), answer: answer)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private init(port: UInt16, answer: @escaping Answer) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: parameters)
        self.port = port
        self.answer = answer
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            receive(on: connection, buffered: Data())
        }
        try await withCheckedThrowingContinuation { continuation in
            readiness.withLock { $0 = continuation }
            listener.stateUpdateHandler = { [self] state in settle(state) }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }

    private func settle(_ state: NWListener.State) {
        let outcome: Result<Void, any Error>
        switch state {
        case .ready: outcome = .success(())
        case .failed(let error), .waiting(let error): outcome = .failure(error)
        case .cancelled: outcome = .failure(CancellationError())
        default: return
        }
        guard let continuation = readiness.withLock({ $0.take() }) else { return }
        if case .failure = outcome { listener.cancel() }
        continuation.resume(with: outcome)
    }

    private func receive(on connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            let received = buffered + (data ?? Data())
            guard let headEnd = received.range(of: Data("\r\n\r\n".utf8)) else {
                if isComplete || error != nil {
                    connection.cancel()
                } else {
                    receive(on: connection, buffered: received)
                }
                return
            }
            let requestLine = String(decoding: received[..<headEnd.lowerBound], as: UTF8.self).prefix { $0 != "\r" }
            let path = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            paths.withLock { $0.append(path) }
            connection.send(
                content: answer(path, self).wire,
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed { _ in connection.cancel() }
            )
        }
    }
}
#endif
