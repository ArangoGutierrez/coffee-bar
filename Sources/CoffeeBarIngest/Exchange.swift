// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Network

/// One admitted connection, read until its reader is done, its client leaves or
/// its time is up.
///
/// A message carries the account's email address, so nothing may keep one after
/// its connection. The pending read holds this object, the timer does not, and
/// the reader is dropped at the end with everything it kept.
///
/// Every field is touched on the main queue, where the connection was started.
final class Exchange: @unchecked Sendable {

    enum Step {
        /// Answer, and read on when the client has taken it. Nothing is sent when
        /// `send` is empty.
        case more(send: Data)
        /// Answer and close.
        case close(send: Data)
    }

    private static let readBytes = 65_536

    private let connection: NWConnection
    private var reader: ((Data) -> Step)?
    private let ended: () -> Void

    private init(_ connection: NWConnection, reader: @escaping (Data) -> Step,
                 ended: @escaping () -> Void) {
        self.connection = connection
        self.reader = reader
        self.ended = ended
    }

    /// `timeLimit` is for the whole exchange, so a client that sends one byte at
    /// a time cannot stay. `ended` runs once.
    @discardableResult
    static func run(_ connection: NWConnection, timeLimit: TimeInterval,
                    reader: @escaping (Data) -> Step, ended: @escaping () -> Void) -> Exchange {
        let exchange = Exchange(connection, reader: reader, ended: ended)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeLimit) { [weak exchange] in
            exchange?.finish()
        }
        exchange.read()
        return exchange
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readBytes) {
            [self] data, _, isComplete, error in
            guard let reader else { return }
            let isLast = isComplete || error != nil
            if let data, !data.isEmpty {
                switch reader(data) {
                case .more(let answer) where answer.isEmpty:
                    break
                case .more(let answer):
                    // Reading on at once would let a client that takes no
                    // answers fill the memory with them.
                    connection.send(content: answer, completion: .contentProcessed { [self] error in
                        if isLast || error != nil { finish() } else { read() }
                    })
                    return
                case .close(let answer):
                    connection.send(content: answer, completion: .contentProcessed { [self] _ in
                        finish()
                    })
                    return
                }
            }
            if isLast { finish() } else { read() }
        }
    }

    /// Ends it now. Does nothing to one that has ended.
    func finish() {
        guard reader != nil else { return }
        reader = nil
        connection.cancel()
        ended()
    }
}
