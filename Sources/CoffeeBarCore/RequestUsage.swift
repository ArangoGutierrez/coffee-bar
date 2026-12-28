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

    /// `nil` for a request that cost nothing, or that says nothing about it.
    init?(reading decoder: any Decoder) {
        guard let fields = try? decoder.container(keyedBy: CodingKeys.self) else { return nil }
        var counts: [TokenKind: Int] = [:]
        if let usage = try? fields.nestedContainer(keyedBy: CodexKeys.self, forKey: .codex) {
            func count(_ key: CodexKeys) -> Int { Self.count(try? usage.decode(Int.self, forKey: key)) }
            let (read, written) = (count(.cacheRead), count(.cacheWrite))
            // Codex counts the cached part inside the input. Claude Code does not.
            counts = [.input: max(0, count(.input) - read - written), .cacheRead: read, .cacheWrite: written,
                      .output: count(.output)]
        } else if let usage = try? fields.nestedContainer(keyedBy: ClaudeKeys.self, forKey: .claudeCode) {
            func count(_ key: ClaudeKeys) -> Int { Self.count(try? usage.decode(Int.self, forKey: key)) }
            counts = [.input: count(.input), .cacheRead: count(.cacheRead), .cacheWrite: count(.cacheWrite),
                      .output: count(.output)]
        }
        counts = counts.filter { $0.value > 0 }
        guard !counts.isEmpty else { return nil }
        self.init(id: (try? fields.decode(String.self, forKey: .responseID))
                      .flatMap { $0.utf8.count <= Self.longestID ? $0 : nil },
                  model: (try? fields.decode(String.self, forKey: .model)).flatMap(OTLPMetrics.modelName) ?? "unknown",
                  source: (try? fields.decode(String.self, forKey: .agentID)) == nil ? "main" : "subagent",
                  counts: counts)
    }

    private static func count(_ value: Int?) -> Int {
        value.flatMap { (1...largestCount).contains($0) ? $0 : nil } ?? 0
    }
}
