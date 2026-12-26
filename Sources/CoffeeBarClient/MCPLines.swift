// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The lines of a stream, one at a time, with a bound on what one may take.
struct MCPLines {
    enum Line: Equatable {
        case text(Data)
        /// It was longer than allowed. All of it is gone.
        case tooLong
    }

    private let longest: Int
    /// The next bytes, and none at the end of the stream.
    private let read: () -> Data
    private var pending = Data()
    private var ended = false

    init(longest: Int, read: @escaping () -> Data) {
        self.longest = longest
        self.read = read
    }

    /// `nil` at the end. Empty lines are passed over.
    mutating func next() -> Line? {
        var tooLong = false
        while true {
            if let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                var line = pending[..<end]
                pending = Data(pending[(end + 1)...])
                if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
                if tooLong || line.count > longest { return .tooLong }
                if !line.isEmpty { return .text(Data(line)) }
                continue
            }
            if pending.count > longest { tooLong = true; pending = Data() }
            guard !ended else {
                defer { pending = Data() }
                if tooLong { return .tooLong }
                return pending.isEmpty ? nil : .text(pending)
            }
            let more = read()
            ended = more.isEmpty
            pending.append(more)
        }
    }
}
