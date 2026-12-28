// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum OTLPError: Error, Equatable {
    case malformed
}

/// Reads token counts out of an OTLP metrics export, and nothing else.
///
/// The message is protobuf (`ExportMetricsServiceRequest`). Claude Code puts the
/// account email, the user ID and the organisation ID on every data point, so
/// the rule is a list of what may be kept. A key that is not on it is never
/// turned into a string.
public enum OTLPMetrics {

    public struct Decoded: Equatable, Sendable {
        public var samples: [TokenSample] = []
        /// Points that were running totals. Adding those up gives nonsense.
        public var droppedCumulative = 0
        /// Metrics or token types that look like token counts and are not known
        /// here. An agent release that renames one shows up as this and not as
        /// a silent zero. Eight at most.
        public var unknownTokenMetrics: Set<String> = []
    }

    static let claudeMetric = "claude_code.token.usage"
    private static let claudeKinds: [String: TokenKind] = [
        "input": .input, "output": .output,
        "cacheRead": .cacheRead, "cacheCreation": .cacheWrite,
    ]

    /// The attributes that may be kept. Everything else is skipped unread.
    static let allowedAttributes: Set<String> = [
        "type", "model", "query_source", "session.id",
    ]

    private static let mostUnknownNames = 8
    /// Metrics and points in one export. An agent sends tens of them.
    private static let mostItems = 2_000
    /// More tokens than one export can carry. Above it the value is an error.
    private static let largestCount = 1e12

    private struct Progress {
        var out = Decoded()
        private var items = 0

        /// An empty point costs its sender two bytes, and this runs on the main
        /// thread.
        mutating func beginItem() throws {
            items += 1
            guard items <= mostItems else { throw OTLPError.malformed }
        }
    }

    public static func decode(_ message: Data) throws -> Decoded {
        let bytes = [UInt8](message)
        var progress = Progress()

        // ResourceMetrics, ScopeMetrics, Metric.
        try eachMessage(1, in: bytes, bytes.indices) { resource in
            try eachMessage(2, in: bytes, resource) { scope in
                try eachMessage(2, in: bytes, scope) { metric in
                    try progress.beginItem()
                    try read(metric, of: bytes, into: &progress)
                }
            }
        }

        return progress.out
    }

    // MARK: - One metric

    private static func read(_ metric: Range<Int>, of bytes: [UInt8], into progress: inout Progress) throws {
        var name = ""
        try eachMessage(1, in: bytes, metric) { name = text(bytes[$0]) }

        switch name {
        case claudeMetric:
            for (attributes, value) in try deltaPoints(of: metric, in: bytes, into: &progress) {
                let type = attributes["type"] ?? ""
                guard let kind = claudeKinds[type] else {
                    note("\(claudeMetric) \(type)", in: &progress.out)
                    continue
                }
                guard let count = count(value) else { continue }
                progress.out.samples.append(TokenSample(
                    tool: .claudeCode, model: attributes["model"].flatMap(PrintableName.cut) ?? "unknown",
                    kind: kind, source: attributes["query_source"].flatMap(PrintableName.cut),
                    sessionID: attributes["session.id"], count: count))
            }
        default:
            if name.contains("token") { note(name, in: &progress.out) }
        }
    }

    /// The allowed attributes and the value of each delta point of a sum, which is
    /// field 7 of its metric.
    private static func deltaPoints(
        of metric: Range<Int>, in bytes: [UInt8], into progress: inout Progress
    ) throws -> [(attributes: [String: String], value: Double)] {
        var points: [(attributes: [String: String], value: Double)] = []
        var running = 0
        try eachMessage(7, in: bytes, metric) { data in
            var isDelta = false
            var found: [(attributes: [String: String], value: Double)] = []
            var reader = Reader(bytes, data)
            while let (number, field) = try reader.next() {
                switch (number, field) {
                case (1, .bytes(let point)):
                    try progress.beginItem()
                    found.append(try read(point: point, of: bytes))
                case (2, .varint(let temporality)):
                    isDelta = temporality == 1
                default:
                    break
                }
            }
            if isDelta { points += found } else { running += found.count }
        }
        progress.out.droppedCumulative += running
        return points
    }

    private static func read(point: Range<Int>, of bytes: [UInt8]) throws -> (attributes: [String: String], value: Double) {
        var kept: [String: String] = [:]
        var value = 0.0
        var reader = Reader(bytes, point)
        while let (number, field) = try reader.next() {
            switch field {
            case .bytes(let pair) where number == 7:
                var key = "", string: String?
                try eachMessage(1, in: bytes, pair) { key = text(bytes[$0]) }
                guard allowedAttributes.contains(key) else { continue }
                try eachMessage(2, in: bytes, pair) { any in
                    try eachMessage(1, in: bytes, any) {
                        string = text(key == "model" ? modelName(bytes[$0]) : bytes[$0])
                    }
                }
                kept[key] = string
            // `as_double`.
            case .fixed64(let bits) where number == 4:
                value = Double(bitPattern: bits)
            // `as_int`.
            case .fixed64(let bits) where number == 6:
                value = Double(Int64(bitPattern: bits))
            default:
                break
            }
        }
        return (kept, value)
    }

    // MARK: - Values

    private static func count(_ value: Double) -> Int? {
        guard value >= 1, value <= largestCount else { return nil }
        return Int(value.rounded())
    }

    /// The model as its user wrote it can be the path of a file, or an Amazon
    /// resource name with the account in it. Only the last part names a model.
    private static func modelName(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        if let slash = bytes.lastIndex(of: UInt8(ascii: "/")) { return bytes[(slash + 1)...] }
        if bytes.starts(with: Array("arn:".utf8)), let colon = bytes.lastIndex(of: UInt8(ascii: ":")) {
            return bytes[(colon + 1)...]
        }
        return bytes
    }

    /// The same for a name that is text already.
    static func modelName(_ raw: String) -> String? {
        PrintableName.cut(text(modelName(ArraySlice(raw.utf8))))
    }

    /// Long enough for every allowed name, so a longer one cannot match by its
    /// beginning.
    private static func text(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes.prefix(4 * PrintableName.longest + 4), as: UTF8.self)
    }

    private static func note(_ name: String, in out: inout Decoded) {
        guard out.unknownTokenMetrics.count < mostUnknownNames,
              let name = PrintableName.cut(name) else { return }
        out.unknownTokenMetrics.insert(name)
    }

    // MARK: - Protobuf

    private static func eachMessage(_ wanted: Int, in bytes: [UInt8], _ range: Range<Int>,
                                    _ body: (Range<Int>) throws -> Void) throws {
        var reader = Reader(bytes, range)
        while let (number, field) = try reader.next() {
            if number == wanted, case .bytes(let inner) = field { try body(inner) }
        }
    }

    /// Walks the fields of one protobuf message.
    private struct Reader {
        enum Field { case varint(UInt64), fixed64(UInt64), bytes(Range<Int>), fixed32 }

        private let bytes: [UInt8]
        private var position: Int
        private let end: Int

        init(_ bytes: [UInt8], _ range: Range<Int>) {
            self.bytes = bytes
            position = range.lowerBound
            end = range.upperBound
        }

        mutating func next() throws -> (number: Int, field: Field)? {
            guard position < end else { return nil }
            let key = try varint()
            guard key >> 3 > 0, key >> 3 <= 536_870_911 else { throw OTLPError.malformed }
            let number = Int(key >> 3)
            switch key & 7 {
            case 0:
                return (number, .varint(try varint()))
            case 1:
                return (number, .fixed64(try take(8).reversed().reduce(0) { $0 << 8 | UInt64(bytes[$1]) }))
            case 2:
                let length = try varint()
                guard length <= UInt64(end - position) else { throw OTLPError.malformed }
                return (number, .bytes(try take(Int(length))))
            case 5:
                _ = try take(4)
                return (number, .fixed32)
            default:
                throw OTLPError.malformed
            }
        }

        private mutating func take(_ count: Int) throws -> Range<Int> {
            guard count <= end - position else { throw OTLPError.malformed }
            defer { position += count }
            return position..<position + count
        }

        private mutating func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, to: 70, by: 7) {
                guard position < end else { throw OTLPError.malformed }
                let byte = bytes[position]
                position += 1
                // The tenth byte has room for one bit.
                guard shift < 63 || byte <= 1 else { throw OTLPError.malformed }
                value |= UInt64(byte & 0x7f) << shift
                if byte < 0x80 { return value }
            }
            throw OTLPError.malformed
        }
    }
}
