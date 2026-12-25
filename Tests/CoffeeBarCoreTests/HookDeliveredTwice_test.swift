// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarCore

// A user who has the plugin and still has the entries in their settings file
// sends every event twice. The agent waits for both before it goes on, so the
// two arrive next to each other.

private let fixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Fixtures/claude-hooks")

private func names() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: fixtures.path).filter { $0.hasSuffix(".json") }.sorted()
}

private func recorded(_ name: String) throws -> HookEvent {
    try JSONDecoder().decode(HookEvent.self, from: Data(contentsOf: fixtures.appending(path: name)))
}

private let start = Date(timeIntervalSince1970: 1_000_000)
private let arrival = Moment(date: start.addingTimeInterval(10), awake: 510)

private func session(_ id: String, _ state: SessionState) -> AgentSession {
    AgentSession(tool: .claudeCode, sessionID: id, cwd: nil, repoName: nil, state: state,
                 stateEnteredAt: start, lastEventAt: start, lastEventAwake: 500,
                 openCalls: ["other"], backgroundTasks: 2, attentionSince: nil, turnCount: 1)
}

@Test func aSecondCopyOfAnEventChangesNothing() throws {
    let recordings = try names()
    #expect(recordings.count >= 21)
    for name in recordings {
        let event = try recorded(name)
        for state in SessionState.allCases {
            let once = SessionHub.apply(from: .claudeCode, event, to: [session(event.sessionID, state)], at: arrival)
            let twice = SessionHub.apply(from: .claudeCode, event, to: once, at: arrival)
            #expect(twice == once, "\(name) in state \(state)")
        }
    }
}

@Test func aSecondCopyOfAChangeOfSessionKeepsTheWorkThatStillRuns() throws {
    // `/clear` ends one session and starts another in the same process. The
    // command that the first one left running goes on.
    for name in ["session-start-clear.json", "session-start-resume.json"] {
        let event = try recorded(name)
        let before = [session("the-one-before", .done)]
        let once = SessionHub.apply(from: .claudeCode, event, to: before, at: arrival)
        #expect(once.last?.backgroundTasks == 2, "\(name)")
        let twice = SessionHub.apply(from: .claudeCode, event, to: once, at: arrival)
        #expect(twice == once, "\(name)")
    }
}
