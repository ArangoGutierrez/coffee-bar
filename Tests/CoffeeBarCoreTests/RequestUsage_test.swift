// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import CoffeeBarCore

// What a hook event says about the tokens of one model request. `codex.json` has
// the numbers of a recorded run of Codex 0.180.0, and `claude-code.json` is what
// the plugin's module sends for a request that Claude Code printed.

private func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/model-requests/\(name)"))
}

/// The fixture with some of its fields replaced. `nil` takes a field away.
private func requestEvent(_ name: String, _ changes: [String: Any?] = [:]) throws -> HookEvent {
    var payload = try #require(try JSONSerialization.jsonObject(with: fixture(name)) as? [String: Any])
    for (key, value) in changes { payload[key] = value }
    return try JSONDecoder().decode(HookEvent.self, from: JSONSerialization.data(withJSONObject: payload))
}

@Test func aCodexRequestCountsItsCachedPartOnce() throws {
    let usage = try #require(try requestEvent("codex.json").usage)
    // 17,848 went in, and 17,408 of them came from the cache.
    #expect(usage.counts == [.input: 440, .cacheRead: 17_408, .output: 5])
    #expect(usage.model == "gpt-6.2-sol")
    #expect(usage.source == "main")
    #expect(usage.id == "resp_SYNTHETIC")
}

@Test func aClaudeCodeRequestHasFourSeparateCounts() throws {
    let usage = try #require(try requestEvent("claude-code.json").usage)
    #expect(usage.counts == [.input: 2, .output: 4, .cacheRead: 12_487, .cacheWrite: 7_096])
    #expect(usage.model == "claude-opus-5-6")
    #expect(usage.source == "main")
    #expect(usage.id == nil)
}

@Test func whatIsWrittenToTheCacheIsInsideTheInputOfCodexToo() throws {
    let usage = try requestEvent("codex.json", ["token_usage": [
        "input_tokens": 1_000, "cached_input_tokens": 700, "cache_write_input_tokens": 200, "output_tokens": 30,
    ]]).usage
    #expect(usage?.counts == [.input: 100, .cacheRead: 700, .cacheWrite: 200, .output: 30])
    // More cached than went in is a mistake of the sender, and no reason for a
    // count below zero.
    let odd = try requestEvent("codex.json", ["token_usage": ["input_tokens": 10, "cached_input_tokens": 700]]).usage
    #expect(odd?.counts == [.cacheRead: 700])
}

@Test(arguments: ["codex.json", "claude-code.json"])
func aRequestOfASubagentSaysSo(name: String) throws {
    #expect(try requestEvent(name, ["agent_id": "a1"]).usage?.source == "subagent")
}

@Test func aRequestThatFailedHasNoUsage() throws {
    #expect(try requestEvent("codex.json", ["status": "failed", "token_usage": NSNull()]).usage == nil)
    #expect(try requestEvent("claude-code.json", ["usage": NSNull()]).usage == nil)
    #expect(try requestEvent("claude-code.json", ["usage": nil]).usage == nil)
    // A count of nothing is nothing to count.
    #expect(try requestEvent("claude-code.json", ["usage": ["input_tokens": 0, "output_tokens": 0]]).usage == nil)
}

@Test func aNumberThatCannotBeACountIsLeftOut() throws {
    let usage = try requestEvent("claude-code.json", ["usage": [
        "input_tokens": -5, "output_tokens": 4, "cache_read_input_tokens": "many",
        "cache_creation_input_tokens": 1_000_000_000_001,
    ]]).usage
    #expect(usage?.counts == [.output: 4])
}

@Test func onlyTheEventOfARequestHasAUsage() throws {
    // Another event may get a field of that name one day, with another meaning.
    #expect(try requestEvent("codex.json", ["hook_event_name": "Stop"]).usage == nil)
    #expect(try requestEvent("claude-code.json", ["hook_event_name": "Stop"]).usage == nil)
}

@Test(arguments: [
    ("arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/abc", "abc"),
    ("/Users/x/models/llama.gguf", "llama.gguf"),
    ("claude\u{7}-opus", "claude-opus"),
    (String(repeating: "m", count: 80), String(repeating: "m", count: 64)),
    ("", "unknown"),
])
func theModelIsKeptByItsNameAlone(sent: String, kept: String) throws {
    #expect(try requestEvent("claude-code.json", ["model": sent]).usage?.model == kept)
}

@Test func anEventOfARequestKeepsNothingElseOfIt() throws {
    let event = try requestEvent("codex.json", ["error": "THE-ERROR", "prompt": "THE-PROMPT", "response_id": "r-1"])
    let shown = String(reflecting: event)
    #expect(shown.contains("r-1"), "the scan below would find nothing in an empty text")
    for text in ["THE-ERROR", "THE-PROMPT", "rollout-", "99999999-8888"] {
        #expect(!shown.contains(text), "\(text)")
    }
    // An id of any length would let one event fill the memory.
    #expect(try requestEvent("codex.json", ["response_id": String(repeating: "r", count: 257)]).usage?.id == nil)
}

@Test func aRequestChangesNoSession() throws {
    for (name, tool) in [("codex.json", AgentTool.codex), ("claude-code.json", .claudeCode)] {
        let event = try requestEvent(name)
        #expect(event.kind == nil)
        #expect(SessionHub.apply(from: tool, event, to: [], now: Date(timeIntervalSince1970: 0)).isEmpty)
    }
}

@Test func theCountsOfARequestBelongToItsToolAndSession() throws {
    let samples = try #require(try requestEvent("codex.json").usage).samples(of: .codex, session: "s")
    #expect(Set(samples.map(\.kind)) == [.input, .cacheRead, .output])
    #expect(samples.contains(TokenSample(tool: .codex, model: "gpt-6.2-sol", kind: .input, source: "main",
                                         sessionID: "s", count: 440)))
    #expect(samples.allSatisfy { $0.tool == .codex && $0.sessionID == "s" })
}
