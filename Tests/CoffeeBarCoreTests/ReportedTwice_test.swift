// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
@testable import CoffeeBarCore

// The plugin of Claude Code and its telemetry report the same requests, and neither
// is sure to have all of them.

private func sample(_ count: Int, _ kind: TokenKind = .input, model: String = "m", source: String? = "main",
                    session: String? = "a") -> TokenSample {
    TokenSample(tool: .claudeCode, model: model, kind: kind, source: source, sessionID: session, count: count)
}

@Test func whatCountsIsTheLargerOfTheTwoSums() {
    var both = ReportedTwice()
    #expect(both.new(in: sample(100), from: .plugin) == 100)
    #expect(both.new(in: sample(60), from: .telemetry) == 0)
    #expect(both.new(in: sample(60, model: "m[1m]", source: "subagent"), from: .telemetry) == 20)
    #expect(both.new(in: sample(10), from: .plugin) == 0)
    #expect(both.new(in: sample(15), from: .plugin) == 5)
}

@Test func eachKindAndEachSessionIsComparedByItself() {
    var both = ReportedTwice()
    #expect(both.new(in: sample(100), from: .plugin) == 100)
    #expect(both.new(in: sample(100, .output), from: .telemetry) == 100)
    #expect(both.new(in: sample(100, session: "b"), from: .telemetry) == 100)
    #expect(both.new(in: sample(100), from: .telemetry) == 0)
}

/// Named bug this catches: the title of a session counted as work of the agent's own
/// model, or not until its last minute, because the plugin was ahead just then.
@Test func whatClaudeCodeAsksForItselfIsNeverHeldBack() {
    var both = ReportedTwice()
    #expect(both.new(in: sample(100), from: .plugin) == 100)
    #expect(both.new(in: sample(30, source: "auxiliary"), from: .telemetry) == 30)
    #expect(both.new(in: sample(100), from: .telemetry) == 0)
    // A word that this version does not know is compared like the rest.
    #expect(both.new(in: sample(5, source: nil), from: .telemetry) == 5)
    #expect(both.new(in: sample(5), from: .plugin) == 0)
}

@Test func telemetryThatNamesNoSessionCountsOnlyWithoutThePlugin() {
    var both = ReportedTwice()
    #expect(both.new(in: sample(100, session: nil), from: .telemetry) == 100)
    #expect(both.new(in: sample(100, session: nil), from: .telemetry) == 100)
    #expect(both.new(in: sample(7), from: .plugin) == 7)
    #expect(both.new(in: sample(100, session: nil), from: .telemetry) == 0)
    #expect(both.new(in: sample(30, source: "auxiliary", session: nil), from: .telemetry) == 30)
}

@Test func manySessionsDoNotFillTheMemory() {
    var both = ReportedTwice()
    for number in 0..<256 { _ = both.new(in: sample(10, session: "\(number)"), from: .plugin) }
    // This one is in use, so another goes.
    #expect(both.new(in: sample(10, session: "0"), from: .telemetry) == 0)
    #expect(both.new(in: sample(10, session: "one more"), from: .plugin) == 10)
    #expect(both.count == 256)
    #expect(both.new(in: sample(5, session: "0"), from: .telemetry) == 5)
    #expect(both.new(in: sample(10, session: "2"), from: .telemetry) == 0)
    // The one that was silent for longest is new again.
    #expect(both.new(in: sample(10, session: "1"), from: .telemetry) == 10)
}

@Test func anInventedCountEndsNothing() {
    var both = ReportedTwice()
    #expect(both.new(in: sample(.max), from: .plugin) == .max)
    #expect(both.new(in: sample(.max), from: .plugin) == 0)
}
