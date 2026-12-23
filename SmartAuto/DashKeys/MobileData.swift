import Foundation
import Network

/// One HTTP/1.1 exchange over mobile data, whatever Wi-Fi the phone is on. The bike's Wi-Fi has
/// no internet, and URLSession cannot be told to go another way.
enum MobileData {
    static var parameters: NWParameters {
        let parameters = NWParameters(tls: NWProtocolTLS.Options(), tcp: NWProtocolTCP.Options())
        parameters.requiredInterfaceType = .cellular
        return parameters
    }

    /// Sends `request` with `body` and reads the answer. The tests give `parameters` of their own.
    static func send(_ request: URLRequest, body: Data,
                     parameters: NWParameters = MobileData.parameters) async throws -> (status: Int, body: Data) {
        guard let url = request.url, let host = url.host, let bytes = Self.message(for: request, body: body),
              let port = NWEndpoint.Port(rawValue: UInt16(url.port ?? 443)) else { throw URLError(.badURL) }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
        let answer = try await Exchange(connection).run(bytes, timeout: request.timeoutInterval)
        guard let parts = parse(answer) else { throw URLError(.badServerResponse) }
        return parts
    }

    /// The bytes of the request; the server closes the connection after its answer.
    static func message(for request: URLRequest, body: Data) -> Data? {
        guard let url = request.url, let host = url.host,
              let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath
        else { return nil }
        var head = "\(request.httpMethod ?? "GET") \(path.isEmpty ? "/" : path) HTTP/1.1\r\nHost: \(host)\r\n"
        for (name, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    /// The status and the body of a whole answer; nil if it is not one.
    static func parse(_ answer: Data) -> (status: Int, body: Data)? {
        guard let end = answer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: answer[answer.startIndex ..< end.lowerBound], as: UTF8.self)
        let words = (head.components(separatedBy: "\r\n").first ?? "").split(separator: " ")
        guard words.count >= 2, words[0].hasPrefix("HTTP/1"), let status = Int(words[1]) else { return nil }
        return (status, Data(answer[end.upperBound...]))
    }

    /// Everything here runs on `queue`.
    private final class Exchange: @unchecked Sendable {
        /// How long the phone may take to bring mobile data up; without any it stays "waiting".
        private static let connectTimeout: TimeInterval = 15

        private let connection: NWConnection
        private let queue = DispatchQueue(label: "smartauto.mobile-data")
        private var isReady = false
        private var answer = Data()
        private var continuation: CheckedContinuation<Data, Error>?

        init(_ connection: NWConnection) { self.connection = connection }

        func run(_ message: Data, timeout: TimeInterval) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { self.start(message, timeout: timeout, continuation) }
            }
        }

        private func start(_ message: Data, timeout: TimeInterval, _ continuation: CheckedContinuation<Data, Error>) {
            self.continuation = continuation
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready where !self.isReady:
                    self.isReady = true
                    self.connection.send(content: message, completion: .contentProcessed { error in
                        if let error { self.end(.failure(error)) }
                    })
                    self.receive()
                case let .failed(error):
                    self.end(.failure(error))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + Self.connectTimeout) {
                if !self.isReady { self.end(.failure(URLError(.notConnectedToInternet))) }
            }
            queue.asyncAfter(deadline: .now() + timeout) { self.end(.failure(URLError(.timedOut))) }
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let data { self.answer.append(data) }
                if isComplete {
                    self.end(.success(self.answer))
                } else if let error {
                    self.end(self.answer.isEmpty ? .failure(error) : .success(self.answer))
                } else {
                    self.receive()
                }
            }
        }

        /// The first result counts.
        private func end(_ result: Result<Data, Error>) {
            guard let continuation else { return }
            self.continuation = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            continuation.resume(with: result)
        }
    }
}
