// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

/// What one model request cost, as an agent's hook reports it.
///
/// This is everything coffee-bar takes from such an event beside the session and
/// the folder that every event has.
public struct RequestUsage: Equatable, Sendable {
    /// Tells a second report of the same request, which comes when the hooks are
    /// wired twice. `nil` when the agent gives none.
    public let id: String?
    public let model: String
    /// `main` or `subagent`.
    public let source: String
    /// Disjoint, for every tool. A kind with no tokens is absent.
    public let counts: [TokenKind: Int]

    public init(id: String?, model: String, source: String, counts: [TokenKind: Int]) {
        self.id = id
        self.model = model
        self.source = source
        self.counts = counts
    }

    public func samples(of tool: AgentTool, session: String) -> [TokenSample] {
        counts.map { kind, count in
            TokenSample(tool: tool, model: model, kind: kind, source: source, sessionID: session, count: count)
        }
    }
}

extension RequestUsage {
    /// The event Codex sends after each request to its model. The Claude Code
    /// plugin sends one of the same name, because Claude Code has none.
    static let eventName = "PostModelRequest"

    /// More tokens than one request can carry. Above it the value is an error.
    private static let largestCount = 1_000_000_000_000
    /// The longest `id` kept, in bytes.
    private static let longestID = 256

    private enum CodingKeys: String, CodingKey {
        case agentID = "agent_id"
        case model
        case responseID = "response_id"
        case codex = "token_usage"
        case claudeCode = "usage"
    }

    private enum CodexKeys: String, CodingKey {
        case input = "input_tokens"
        case cacheRead = "cached_input_tokens"
        case cacheWrite = "cache_write_input_tokens"
        case output = "output_tokens"
    }

    private enum ClaudeKeys: String, CodingKey {
        case input = "input_tokens"
        case cacheRead = "cache_read_input_tokens"
        case cacheWrite = "cache_creation_input_tokens"
        case output = "output_tokens"
    }

    /// The counts of one request as an agent wrote them down.
    private struct Counts<Key: CodingKey> {
        let fields: KeyedDecodingContainer<Key>
        /// Whether one of them was there and could not be read.
        var isMisread = false

        /// The cache may be left out. A request without input or output is none.
        mutating func take(_ key: Key, isOptional: Bool = false) -> Int {
            if isOptional, (try? fields.decodeNil(forKey: key)) ?? true { return 0 }
            guard let count = try? fields.decode(Int.self, forKey: key), (0...largestCount).contains(count) else {
                isMisread = true
                return 0
            }
            return count
        }
    }

    /// The cost is `nil` for a request that cost nothing, or where nothing is said
    /// about it. What cannot be read is told apart from that.
    static func read(from decoder: any Decoder) -> (usage: RequestUsage?, isMisread: Bool) {
        guard let fields = try? decoder.container(keyedBy: CodingKeys.self) else { return (nil, false) }
        func says(_ key: CodingKeys) -> Bool { !((try? fields.decodeNil(forKey: key)) ?? true) }
        var counts: [TokenKind: Int] = [:], isMisread = false

        if says(.codex) {
            guard let usage = try? fields.nestedContainer(keyedBy: CodexKeys.self, forKey: .codex) else { return (nil, true) }
            var cost = Counts(fields: usage)
            let (read, written) = (cost.take(.cacheRead, isOptional: true), cost.take(.cacheWrite, isOptional: true))
            // Codex counts the cached part inside the input. Claude Code does not.
            counts = [.input: max(0, cost.take(.input) - read - written), .cacheRead: read, .cacheWrite: written,
                      .output: cost.take(.output)]
            isMisread = cost.isMisread
        } else if says(.claudeCode) {
            guard let usage = try? fields.nestedContainer(keyedBy: ClaudeKeys.self, forKey: .claudeCode) else {
                return (nil, true)
            }
            var cost = Counts(fields: usage)
            counts = [.input: cost.take(.input), .cacheRead: cost.take(.cacheRead, isOptional: true),
                      .cacheWrite: cost.take(.cacheWrite, isOptional: true), .output: cost.take(.output)]
            isMisread = cost.isMisread
        }

        counts = counts.filter { $0.value > 0 }
        guard !counts.isEmpty else { return (nil, isMisread) }
        return (RequestUsage(
            id: (try? fields.decode(String.self, forKey: .responseID)).flatMap { $0.utf8.count <= longestID ? $0 : nil },
            model: (try? fields.decode(String.self, forKey: .model)).flatMap(OTLPMetrics.modelName) ?? "unknown",
            source: (try? fields.decode(String.self, forKey: .agentID)) == nil ? "main" : "subagent",
            counts: counts), isMisread)
    }
}
