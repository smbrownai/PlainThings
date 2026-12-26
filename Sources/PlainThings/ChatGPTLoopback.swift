import Foundation
import Network
import PlainThingsCore

/// Receives only a bounded HTTP GET on IPv4 loopback. Never logs request targets.
@MainActor final class ChatGPTLoopback {
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var ready: CheckedContinuation<String, any Error>?
    private var callback: CheckedContinuation<String, any Error>?
    private var result: Result<String, any Error>?
    private var timeout: Task<Void, Never>?
    private var port: UInt16?
    func start() async throws -> String {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in Task { @MainActor in self?.accept(connection) } }
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready:
                    guard let port = listener.port?.rawValue else { self.finish(.failure(PlainError("Could not open the local sign-in callback."))); return }
                    self.port = port
                    self.ready?.resume(returning: "http://127.0.0.1:\(port)/auth/callback"); self.ready = nil
                case .failed: self.finish(.failure(PlainError("Could not open the local sign-in callback. Try again.")))
                default: break
                }
            }
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)); self?.finish(.failure(PlainError("ChatGPT sign-in timed out. Start sign-in again."))) } catch {}
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { ready = $0; listener.start(queue: .main) }
        } onCancel: { Task { @MainActor [weak self] in self?.cancel() } }
    }
    func wait() async throws -> String {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if let result { return try result.get() }
            return try await withCheckedThrowingContinuation { callback = $0 }
        } onCancel: { Task { @MainActor [weak self] in self?.cancel() } }
    }
    func cancel() { finish(.failure(CancellationError())) }
    private func accept(_ connection: NWConnection) {
        guard listener != nil, connections.count < 4 else { connection.cancel(); return }
        let id = UUID(); connections[id] = connection
        connection.start(queue: .main); receive(connection, id: id, accumulated: Data())
        Task { [weak self, weak connection] in
            try? await Task.sleep(for: .seconds(10))
            connection?.cancel(); self?.connections.removeValue(forKey: id)
        }
    }
    var expectedState: String?
    private func receive(_ connection: NWConnection, id: UUID, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self, self.connections[id] != nil else { return }
                let buffer = accumulated + (data ?? Data())
                guard buffer.count <= 16_384, error == nil else { self.respond(connection, id: id, accepted: false); return }
                if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    guard let header = String(data: buffer[..<end.lowerBound], encoding: .utf8),
                          let target = Self.target(header: header, port: self.port),
                          let expected = self.expectedState,
                          URLComponents(string: target)?.queryItems?.filter({ $0.name == "state" }).map(\.value) == [expected] else { self.respond(connection, id: id, accepted: false); return }
                    self.respond(connection, id: id, accepted: true)
                    self.finish(.success(target), keeping: id)
                } else if complete { self.respond(connection, id: id, accepted: false) }
                else { self.receive(connection, id: id, accumulated: buffer) }
            }
        }
    }
    static func target(header: String, port: UInt16?) -> String? {
        let lines = header.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ").map(String.init) ?? []
        guard first.count == 3, first[0] == "GET", first[2] == "HTTP/1.1", first[1].hasPrefix("/auth/callback?"),
              let port else { return nil }
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        guard hosts.count == 1, hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == "127.0.0.1:\(port)" else { return nil }
        return first[1]
    }
    private func respond(_ connection: NWConnection, id: UUID, accepted: Bool) {
        let body = accepted ? "Return to Plain Things to see whether sign-in completed. You may close this tab." : "This local sign-in request was not accepted. Return to Plain Things."
        let response = "HTTP/1.1 \(accepted ? "200 OK" : "400 Bad Request")\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nContent-Security-Policy: default-src 'none'\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            connection.cancel(); Task { @MainActor in self?.connections.removeValue(forKey: id) }
        })
    }
    private func finish(_ outcome: Result<String, any Error>, keeping: UUID? = nil) {
        guard result == nil else { return }; result = outcome
        if ready != nil { ready?.resume(throwing: PlainError("Local sign-in was cancelled or could not start.")); ready = nil }
        callback?.resume(with: outcome); callback = nil
        timeout?.cancel(); timeout = nil
        listener?.cancel(); listener = nil
        for (id, connection) in connections where id != keeping { connection.cancel() }
        connections = connections.filter { $0.key == keeping }
    }
}
