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

    private static let claudeMetric = "claude_code.token.usage"
    private static let codexMetric = "codex.turn.token_usage"
    /// Codex sends every turn a second time under this name.
    private static let codexCopy = "codex.turn.v2.token_usage"

    private static let claudeKinds: [String: TokenKind] = [
        "input": .input, "output": .output,
        "cacheRead": .cacheRead, "cacheCreation": .cacheWrite,
    ]
    private static let codexKinds: [String: TokenKind] = [
        "input": .input, "output": .output,
        "cached_input": .cacheRead, "cache_write_input": .cacheWrite,
    ]
    /// Already inside `output` and the sum of the others.
    private static let codexRepeats: Set<String> = ["reasoning_output", "total"]

    /// The attributes that may be kept. Everything else is skipped unread.
    private static let allowedAttributes: Set<String> = [
        "type", "token_type", "model", "query_source", "session.id",
    ]

    private static let longestName = 64
    private static let mostUnknownNames = 8
    /// More tokens than one export can carry. Above it the value is an error.
    private static let largestCount = 1e12

    public static func decode(_ message: Data) throws -> Decoded {
        let bytes = [UInt8](message)
        var out = Decoded()
        var codex: [String: [TokenKind: Double]] = [:]

        // ResourceMetrics, ScopeMetrics, Metric.
        try eachMessage(1, in: bytes, bytes.indices) { resource in
            try eachMessage(2, in: bytes, resource) { scope in
                try eachMessage(2, in: bytes, scope) { metric in
                    try read(metric, of: bytes, into: &out, codex: &codex)
                }
            }
        }

        for (model, usage) in codex.sorted(by: { $0.key < $1.key }) {
            var usage = usage
            // Codex counts the cached part inside `input`. Claude Code does not.
            usage[.input] = max(0, (usage[.input] ?? 0) - (usage[.cacheRead] ?? 0)
                                    - (usage[.cacheWrite] ?? 0))
            for kind in TokenKind.allCases {
                guard let count = count(usage[kind] ?? 0) else { continue }
                out.samples.append(TokenSample(tool: .codex, model: model, kind: kind,
                                               source: nil, sessionID: nil, count: count))
            }
        }
        return out
    }

    // MARK: - One metric

    private static func read(_ metric: Range<Int>, of bytes: [UInt8], into out: inout Decoded,
                             codex: inout [String: [TokenKind: Double]]) throws {
        var name = ""
        try eachMessage(1, in: bytes, metric) { name = text(bytes[$0]) }

        switch name {
        case claudeMetric:
            // A sum. Its points have attributes in field 7.
            for (attributes, value) in try deltaPoints(of: metric, in: bytes, kind: 7,
                                                       attributes: 7, into: &out) {
                let type = attributes["type"] ?? ""
                guard let kind = claudeKinds[type] else {
                    note("\(claudeMetric) \(type)", in: &out)
                    continue
                }
                guard let count = count(value) else { continue }
                out.samples.append(TokenSample(
                    tool: .claudeCode, model: printable(attributes["model"]) ?? "unknown",
                    kind: kind, source: printable(attributes["query_source"]),
                    sessionID: attributes["session.id"], count: count))
            }
        case codexMetric:
            // A histogram. Its points have attributes in field 9, and the sum of
            // the turns in field 5.
            for (attributes, value) in try deltaPoints(of: metric, in: bytes, kind: 9,
                                                       attributes: 9, into: &out) {
                let type = attributes["token_type"] ?? ""
                if codexRepeats.contains(type) { continue }
                guard let kind = codexKinds[type] else {
                    note("\(codexMetric) \(type)", in: &out)
                    continue
                }
                guard value > 0, value <= largestCount else { continue }
                codex[printable(attributes["model"]) ?? "unknown", default: [:]][kind, default: 0] += value
            }
        case codexCopy:
            break
        default:
            if name.contains("token") { note(name, in: &out) }
        }
    }

    /// The allowed attributes and the value of each delta point.
    private static func deltaPoints(
        of metric: Range<Int>, in bytes: [UInt8], kind: Int, attributes: Int,
        into out: inout Decoded
    ) throws -> [(attributes: [String: String], value: Double)] {
        var points: [(attributes: [String: String], value: Double)] = []
        var running = 0
        try eachMessage(kind, in: bytes, metric) { data in
            var isDelta = false
            var found: [(attributes: [String: String], value: Double)] = []
            var reader = Reader(bytes, data)
            while let (number, field) = try reader.next() {
                switch (number, field) {
                case (1, .bytes(let point)):
                    found.append(try read(point: point, of: bytes, attributes: attributes))
                case (2, .varint(let temporality)):
                    isDelta = temporality == 1
                default:
                    break
                }
            }
            if isDelta { points += found } else { running += found.count }
        }
        out.droppedCumulative += running
        return points
    }

    private static func read(point: Range<Int>, of bytes: [UInt8],
                             attributes: Int) throws -> (attributes: [String: String], value: Double) {
        var kept: [String: String] = [:]
        var value = 0.0
        var reader = Reader(bytes, point)
        while let (number, field) = try reader.next() {
            switch field {
            case .bytes(let pair) where number == attributes:
                var key = "", string: String?
                try eachMessage(1, in: bytes, pair) { key = text(bytes[$0]) }
                guard allowedAttributes.contains(key) else { continue }
                try eachMessage(2, in: bytes, pair) { any in
                    try eachMessage(1, in: bytes, any) { string = text(bytes[$0]) }
                }
                kept[key] = string
            // `as_double` of a sum, or `sum` of a histogram.
            case .fixed64(let bits) where number == (attributes == 9 ? 5 : 4):
                value = Double(bitPattern: bits)
            // `as_int`, which only a sum has.
            case .fixed64(let bits) where number == 6 && attributes == 7:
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

    /// Long enough for every allowed name, so a longer one cannot match by its
    /// beginning.
    private static func text(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes.prefix(4 * longestName + 4), as: UTF8.self)
    }

    /// What may be shown and stored: no control or direction characters, and no
    /// more than 64 in all. `nil` when nothing is left.
    private static func printable(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let visible = raw.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator,
                 .surrogate, .privateUse, .unassigned: return false
            default: return true
            }
        }
        let name = String(String.UnicodeScalarView(visible))
            .trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : String(name.prefix(longestName))
    }

    private static func note(_ name: String, in out: inout Decoded) {
        guard out.unknownTokenMetrics.count < mostUnknownNames,
              let name = printable(name) else { return }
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
