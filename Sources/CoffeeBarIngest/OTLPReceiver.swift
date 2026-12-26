// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Network

/// Receives metrics exports. What a message says is `OTLPMetrics`' business.
public protocol OTLPReceiving: AnyObject, Sendable {
    /// `onMessage` gets each message as it was sent. `onChange` is called when
    /// `isReady` or `failure` has a new answer, which the system gives after
    /// this returned, and not for `stop`. Both are called on the main thread.
    func start(onChange: @escaping @Sendable () -> Void,
               onMessage: @escaping @Sendable (Data) -> Void) throws
    func stop()
    var isReady: Bool { get }
    /// Why it is not open, where the system said more than that.
    var failure: OTLPReceiverError? { get }
}

extension OTLPReceiving {
    public func start(onMessage: @escaping @Sendable (Data) -> Void) throws {
        try start(onChange: {}, onMessage: onMessage)
    }
}

/// Claude Code's metrics, over gRPC on a unix socket only this user can reach.
///
/// The rules of the hook socket apply, because it is the same `PrivateSocket`:
/// no port, no token, and no other user.
public final class UnixOTLPReceiver: OTLPReceiving {

    /// Beside the hook socket, in the same 0700 directory.
    public static var defaultSocketPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/coffee-bar/metrics.sock")
            .path
    }

    /// Claude Code gives up on an export after 10 s, so waiting longer is for
    /// nobody.
    public static let defaultTimeLimit: TimeInterval = 10

    /// An export lasts a few milliseconds and its connection ends with it, so
    /// this many at the same moment is far more than anybody's sessions send.
    /// Each may buffer `GRPCConnection.maximumBufferedBytes`.
    static let maximumConnections = 8

    private let socket: PrivateSocket
    private let timeLimit: TimeInterval

    public init(socketPath: String = UnixOTLPReceiver.defaultSocketPath,
                timeLimit: TimeInterval = UnixOTLPReceiver.defaultTimeLimit) {
        socket = PrivateSocket(path: socketPath, maximumConnections: Self.maximumConnections)
        self.timeLimit = timeLimit
    }

    public var isReady: Bool { socket.isReady }
    /// `start` throws what can be said about a socket.
    public var failure: OTLPReceiverError? { nil }
    var activeConnectionCount: Int { socket.activeConnectionCount }

    public func start(onChange: @escaping @Sendable () -> Void,
                      onMessage: @escaping @Sendable (Data) -> Void) throws {
        try socket.start(onConnection: { [weak self] connection in
            guard let self else { connection.cancel(); return }
            serve(connection, onMessage: onMessage)
        }, onRefused: { $0.cancel() }, onChange: onChange)
    }

    public func stop() { socket.stop() }

    private func serve(_ connection: NWConnection, onMessage: @escaping (Data) -> Void) {
        var protocolState = GRPCConnection()
        Exchange.run(connection, timeLimit: timeLimit, reader: { data in
            let step = protocolState.receive(data)
            step.messages.forEach(onMessage)
            return step.closes ? .close(send: step.send) : .more(send: step.send)
        }, ended: { [socket] in socket.connectionEnded() })
    }
}
