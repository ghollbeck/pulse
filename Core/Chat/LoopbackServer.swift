import Foundation
import Network

/// Winziger HTTP-Server nur auf 127.0.0.1, der den OAuth-Rücksprung annimmt.
/// Läuft nur, solange die Anmeldeseite offen ist. Von anderen Geräten im
/// Netz ist er nicht erreichbar.
public final class LoopbackServer: @unchecked Sendable {
    /// Prüft einen Rücksprung; `false` heißt: gehört nicht zu diesem Versuch,
    /// weiter warten.
    public typealias Handler = @Sendable (URL) -> Bool

    private let queue = DispatchQueue(label: "pulse.loopback")
    private let page: String
    private var listener: NWListener?
    private var handler: Handler?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    public private(set) var port: UInt16 = 0

    public init(page: String) {
        self.page = page
    }

    /// Startet auf dem bevorzugten Port, sonst auf einem freien.
    public func start(preferredPort: UInt16 = 1455, handler: @escaping Handler) async throws {
        queue.sync { self.handler = handler }
        do {
            port = try await listen(on: preferredPort)
        } catch {
            port = try await listen(on: 0)
        }
    }

    /// iOS kann den Socket einziehen, während die App im Hintergrund liegt
    /// (Code aus der Mail holen). Danach denselben Port neu öffnen.
    public func restart() async {
        guard port != 0, queue.sync(execute: { handler != nil }) else { return }
        await close()
        _ = try? await listen(on: port)
    }

    public func stop() {
        queue.sync { handler = nil }
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            // Offene Antworten noch kurz zustellen lassen.
            queue.asyncAfter(deadline: .now() + 1) { [self] in
                connections.values.forEach { $0.cancel() }
                connections.removeAll()
            }
        }
    }

    private func close() async {
        guard let current = queue.sync(execute: { listener }) else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                listener = nil
                if case .cancelled = current.state { return continuation.resume() }
                current.stateUpdateHandler = { [weak current] state in
                    guard case .cancelled = state else { return }
                    current?.stateUpdateHandler = nil
                    continuation.resume()
                }
                current.cancel()
            }
        }
    }

    private func listen(on port: UInt16) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        return try await withCheckedThrowingContinuation { continuation in
            // Der erste Endzustand entscheidet, danach hört niemand mehr zu.
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    self?.listener = listener
                    continuation.resume(returning: listener.port?.rawValue ?? port)
                case .failed(let error), .waiting(let error):
                    listener.stateUpdateHandler = nil
                    listener.cancel()
                    continuation.resume(throwing: error)
                case .cancelled:
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    // MARK: - Verbindungen (alles auf `queue`)

    private func accept(_ connection: NWConnection) {
        guard connections.count < 16 else { return connection.cancel() }
        connections[ObjectIdentifier(connection)] = connection
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, ended, error in
            guard let self else { return connection.cancel() }
            let buffer = buffer + (data ?? Data())
            if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                respond(to: String(decoding: buffer, as: UTF8.self), on: connection)
            } else if ended || error != nil || buffer.count > 32_768 {
                finish(connection)
            } else {
                receive(connection, buffer: buffer)
            }
        }
    }

    private func respond(to request: String, on connection: NWConnection) {
        let url = Self.callbackURL(request: request, port: port)
        let accepted = url.map { handler?($0) ?? false } ?? false
        if accepted { handler = nil } // nur ein Rücksprung zählt
        let body = accepted ? page : ""
        let head = [
            "HTTP/1.1 \(accepted ? "200 OK" : "400 Bad Request")",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(body.utf8.count)",
            "Cache-Control: no-store",
            "Referrer-Policy: no-referrer",
            "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'",
            "Connection: close",
        ].joined(separator: "\r\n")
        connection.send(content: Data((head + "\r\n\r\n" + body).utf8), completion: .contentProcessed { [weak self] _ in
            self?.finish(connection)
        })
    }

    private func finish(_ connection: NWConnection) {
        connection.cancel()
        connections[ObjectIdentifier(connection)] = nil
    }

    /// Nur `GET /auth/callback` mit passendem Host-Header (gegen DNS-Rebinding).
    static func callbackURL(request: String, port: UInt16) -> URL? {
        let lines = request.components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ")
        guard start.count == 3, start[0] == "GET", start[1].hasPrefix("/") else { return nil }
        let origin = "127.0.0.1:\(port)"
        guard lines.dropFirst().contains(where: {
            $0.lowercased().replacingOccurrences(of: " ", with: "") == "host:\(origin)"
        }), let url = URL(string: "http://\(origin)\(start[1])"), url.path == ChatGPTOAuth.callbackPath else { return nil }
        return url
    }
}
