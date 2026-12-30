// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

/// What a token was used for. The four are disjoint, for every tool.
public enum TokenKind: String, Codable, Sendable, CaseIterable {
    case input, output, cacheRead, cacheWrite
}

/// A number of tokens one agent reported about itself.
///
/// This is everything coffee-bar takes from a metrics message. The session ID
/// is here to find the repository, and it is never written anywhere.
public struct TokenSample: Equatable, Sendable {
    public let tool: AgentTool
    public let model: String
    public let kind: TokenKind
    /// Who inside the agent asked: `main`, `subagent` or `auxiliary`.
    public let source: String?
    public let sessionID: String?
    public let count: Int

    public init(tool: AgentTool, model: String, kind: TokenKind, source: String?,
                sessionID: String?, count: Int) {
        self.tool = tool
        self.model = model
        self.kind = kind
        self.source = source
        self.sessionID = sessionID
        self.count = count
    }

    /// The same with another number.
    public func with(count: Int) -> TokenSample {
        TokenSample(tool: tool, model: model, kind: kind, source: source, sessionID: sessionID, count: count)
    }
}
