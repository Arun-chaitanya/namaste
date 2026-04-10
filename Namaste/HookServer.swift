//
//  HookServer.swift
//  Namaste
//
//  Minimal loopback HTTP server that accepts POST /event from the shell hook
//  script. Uses Network.framework (no third-party deps).
//
//  Auth is a shared secret in an X-Namaste-Secret header. The secret and the
//  chosen port are written to ~/Library/Application Support/Namaste/ on first
//  launch so the hook script can read them at runtime.
//

import Foundation
import Network
import os.log

/// Serves POST /event on 127.0.0.1. Calls `onEvent` for each valid request.
final class HookServer {
    static let preferredPort: UInt16 = 52893
    static let headerName = "X-Namaste-Secret"

    private let logger = Logger(subsystem: "com.arunchaitanya.Namaste", category: "HookServer")
    private let queue = DispatchQueue(label: "com.arunchaitanya.Namaste.HookServer")
    private var listener: NWListener?
    private let secret: String
    private let onEvent: (HookEvent) -> Void

    init(secret: String, onEvent: @escaping (HookEvent) -> Void) {
        self.secret = secret
        self.onEvent = onEvent
    }

    /// Starts listening. Tries `preferredPort` first, then +1, +2 if busy.
    /// Returns the port actually bound, or nil on total failure.
    @discardableResult
    func start() -> UInt16? {
        for offset: UInt16 in 0...2 {
            let candidate = Self.preferredPort + offset
            if let bound = try? bind(port: candidate) {
                listener = bound
                logger.log("Hook server listening on 127.0.0.1:\(candidate, privacy: .public)")
                return candidate
            }
        }
        logger.error("Failed to bind hook server on any candidate port")
        return nil
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: - Binding

    private func bind(port: UInt16) throws -> NWListener {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: port)!
        )
        let listener = try NWListener(using: params)

        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.start(queue: queue)
        return listener
    }

    // MARK: - Request handling

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection: connection, buffer: Data())
    }

    private func receive(connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            if let error {
                self.logger.error("Receive error: \(error.localizedDescription, privacy: .public)")
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }

            // Try to parse: we need complete headers + body. For simplicity,
            // assume the whole request fits in one recv (hook payloads are tiny).
            if let (status, response) = self.tryParse(accumulated) {
                self.respond(connection: connection, status: status, body: response)
                return
            }

            if isComplete {
                self.respond(connection: connection, status: "400 Bad Request", body: "incomplete")
                return
            }

            // Keep reading.
            self.receive(connection: connection, buffer: accumulated)
        }
    }

    /// Attempts to parse a complete HTTP request out of `data`. Returns
    /// (status, response body) once we have enough to reply. Returns nil if
    /// we need more bytes.
    private func tryParse(_ data: Data) -> (String, String)? {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else {
            return nil  // headers not complete yet
        }

        let headerBytes = data.subdata(in: 0..<headerEnd.lowerBound)
        guard let headerString = String(data: headerBytes, encoding: .utf8) else {
            return ("400 Bad Request", "bad headers")
        }

        let lines = headerString.split(separator: "\r\n", omittingEmptySubsequences: false).map(String.init)
        guard let requestLine = lines.first else {
            return ("400 Bad Request", "no request line")
        }
        let parts = requestLine.split(separator: " ").map(String.init)
        guard parts.count >= 2 else {
            return ("400 Bad Request", "bad request line")
        }
        let method = parts[0]
        let path = parts[1]

        // Parse headers into a dict (case-insensitive keys).
        var headers: [String: String] = [:]
        var contentLength = 0
        for line in lines.dropFirst() where !line.isEmpty {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
                if key == "content-length" {
                    contentLength = Int(value) ?? 0
                }
            }
        }

        // Health check — lets us verify the server is up via `curl`.
        if method == "GET" && path == "/health" {
            return ("200 OK", "ok")
        }

        guard method == "POST", path == "/event" else {
            return ("404 Not Found", "not found")
        }

        // Verify shared secret.
        let provided = headers[Self.headerName.lowercased()] ?? ""
        guard provided == secret else {
            logger.error("Rejected request with bad/missing secret")
            return ("401 Unauthorized", "bad secret")
        }

        // Make sure the body is fully buffered.
        let bodyStart = headerEnd.upperBound
        let bodyAvailable = data.count - bodyStart
        if bodyAvailable < contentLength {
            return nil  // need more bytes
        }

        let bodyData = data.subdata(in: bodyStart..<(bodyStart + contentLength))
        do {
            let event = try JSONDecoder().decode(HookEvent.self, from: bodyData)
            onEvent(event)
            return ("200 OK", "ok")
        } catch {
            logger.error("Decode failed: \(error.localizedDescription, privacy: .public)")
            return ("400 Bad Request", "decode failed")
        }
    }

    private func respond(connection: NWConnection, status: String, body: String) {
        let response = """
        HTTP/1.1 \(status)\r
        Content-Type: text/plain; charset=utf-8\r
        Content-Length: \(body.utf8.count)\r
        Connection: close\r
        \r
        \(body)
        """
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
