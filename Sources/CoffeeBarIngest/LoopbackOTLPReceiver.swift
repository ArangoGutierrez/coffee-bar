// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation
import Network

public enum OTLPReceiverError: Error, Equatable {
    /// Another program listens there. It may be another user's.
    case portTaken(UInt16)
    case alreadyStarted
    case system(Int32)
}

/// Codex's metrics, over HTTP on 127.0.0.1.
///
/// Codex refuses a unix socket, so this is the one part of the app that listens
/// on a port. File permissions do not guard a port: every process, every user
/// and every web page on this Mac can reach it. So a request needs the token
/// from the user's own Codex settings, and one that a browser sent is refused
/// whatever it carries. Nothing starts this until the user turns it on.
public final class LoopbackOTLPReceiver: OTLPReceiving, @unchecked Sendable {

    /// Headers and body together. A Codex export measured 171 KB.
    static let maximumRequestBytes = 4 * 1024 * 1024
    /// Connections that showed the token. Each may buffer a whole request.
    static let maximumConnections = 8
    /// Connections that did not show it yet. When there is one more, the oldest
    /// is closed, so whoever sends its headers at once is always heard.
    static let maximumStrangers = 16

    private final class Visitor {
        weak var exchange: Exchange?
        var isKnown = false
    }

    private let port: UInt16
    private let token: [UInt8]
    private let timeLimit: TimeInterval

    private let lock = NSLock()
    private var listener: NWListener?
    /// Which `start` a state belongs to. One that was stopped still reports.
    private var generation = 0
    private var opened: UInt16?
    private var failed: OTLPReceiverError?
    /// In the order they came.
    private var visitors: [Visitor] = []

    /// Port 0 lets the system choose one. See `boundPort`.
    public init(port: UInt16, token: String,
                timeLimit: TimeInterval = UnixOTLPReceiver.defaultTimeLimit) {
        self.port = port
        self.token = Array(token.utf8)
        self.timeLimit = timeLimit
    }

    public var isReady: Bool { boundPort != nil }

    /// `nil` until the port is open.
    var boundPort: UInt16? { lock.withLock { opened } }

    /// Why the port did not open. The system says so after `start` returned, and
    /// `start` may then be called again.
    public var failure: OTLPReceiverError? { lock.withLock { failed } }

    var activeConnectionCount: Int { lock.withLock { visitors.count } }
    var knownConnectionCount: Int { lock.withLock { visitors.count { $0.isKnown } } }

    public func start(onChange: @escaping @Sendable () -> Void,
                      onMessage: @escaping @Sendable (Data) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard listener == nil else { throw OTLPReceiverError.alreadyStarted }

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .init(integerLiteral: port))
        let listener = try NWListener(using: parameters)

        generation += 1
        let current = generation
        failed = nil
        listener.stateUpdateHandler = { [weak self] state in
            if self?.changed(to: state, in: current) == true { onChange() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            admit(connection, onMessage: onMessage)
        }
        self.listener = listener
        listener.start(queue: .main)
    }

    public func stop() {
        lock.lock()
        let cancelling = listener
        listener = nil
        opened = nil
        failed = nil
        generation += 1
        lock.unlock()
        cancelling?.cancel()
    }

    /// Whether there is news.
    private func changed(to state: NWListener.State, in started: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard started == generation, let listener else { return false }
        switch state {
        case .ready:
            opened = listener.port?.rawValue
        case .failed(let error), .waiting(let error):
            if case .posix(let code) = error {
                failed = code == .EADDRINUSE ? .portTaken(port) : .system(code.rawValue)
            } else {
                failed = .system(0)
            }
            opened = nil
            self.listener = nil
            listener.cancel()
        default:
            return false
        }
        return true
    }

    // MARK: - Serving

    private func admit(_ connection: NWConnection, onMessage: @escaping (Data) -> Void) {
        let strangers = lock.withLock { visitors.filter { !$0.isKnown } }
        if strangers.count >= Self.maximumStrangers { strangers[0].exchange?.finish() }

        let visitor = Visitor()
        lock.withLock { visitors.append(visitor) }
        connection.start(queue: .main)
        var framer = HTTPRequestFramer(maximumBytes: Self.maximumRequestBytes)
        var allowed = false
        visitor.exchange = Exchange.run(connection, timeLimit: timeLimit, reader: { [weak self, token] data in
            let outcome = framer.append(data)
            // Decided on the headers alone. Nobody who is refused gets to send
            // a body.
            if framer.hasHeaders, !allowed {
                if let refusal = Self.refusal(of: framer, token: token) {
                    return .close(send: refusal)
                }
                guard self?.letIn(visitor) == true else {
                    return .close(send: Self.response("503 Service Unavailable"))
                }
                allowed = true
            }
            switch outcome {
            case .needMore:
                return .more(send: Data())
            case .body(let message):
                onMessage(message)
                return .close(send: Self.response("200 OK"))
            case .tooLarge:
                return .close(send: Self.response("413 Content Too Large"))
            case .malformed:
                return .close(send: Self.response("400 Bad Request"))
            }
        }, ended: { [weak self] in
            self?.lock.withLock { self?.visitors.removeAll { $0 === visitor } }
        })
    }

    private func letIn(_ visitor: Visitor) -> Bool {
        lock.withLock {
            guard visitors.count(where: \.isKnown) < Self.maximumConnections else { return false }
            visitor.isKnown = true
            return true
        }
    }

    private static func refusal(of request: HTTPRequestFramer, token: [UInt8]) -> Data? {
        if request.value(ofHeader: "origin") != nil { return response("403 Forbidden") }
        // Before the path and the method, which would tell a stranger that
        // something is here.
        guard matches(request.value(ofHeader: TapSnippet.codexTokenHeader), token) else {
            return response("401 Unauthorized")
        }
        guard request.requestTarget == TapSnippet.codexPath else { return response("404 Not Found") }
        guard request.requestMethod == "POST" else {
            return response("405 Method Not Allowed", extra: "Allow: POST\r\n")
        }
        // Nothing here unpacks, so a packed body would be read as nonsense.
        guard request.value(ofHeader: "content-encoding") == nil else {
            return response("415 Unsupported Media Type")
        }
        return nil
    }

    /// Looks at every byte whatever the first ones were, so that the time it
    /// takes says nothing about how much of a guess was right.
    private static func matches(_ given: String?, _ token: [UInt8]) -> Bool {
        let given = Array((given ?? "").utf8)
        var difference = given.count == token.count && !token.isEmpty ? UInt8(0) : 1
        for index in token.indices {
            difference |= token[index] ^ (index < given.count ? given[index] : 0)
        }
        return difference == 0
    }

    private static func response(_ status: String, extra: String = "") -> Data {
        Data("HTTP/1.1 \(status)\r\n\(extra)Content-Length: 0\r\nConnection: close\r\n\r\n".utf8)
    }
}
