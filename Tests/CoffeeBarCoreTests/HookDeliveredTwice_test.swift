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

private func session(_ id: String, _ state: SessionState, tasks: Int = 2, awake: TimeInterval = 500) -> AgentSession {
    AgentSession(tool: .claudeCode, sessionID: id, cwd: nil, repoName: nil, state: state,
                 stateEnteredAt: start, lastEventAt: start, lastEventAwake: awake,
                 openCalls: ["other"], backgroundTasks: tasks, attentionSince: nil, turnCount: 1)
}

private let agent = ProcIdentity(pid: 4242, startedAtSeconds: 900_000, startedAtMicroseconds: 17)
private let script = ProcIdentity(pid: 4300, startedAtSeconds: 900_050, startedAtMicroseconds: 17)

/// Everything but the process, for which a second event is news.
private func withoutProcess(_ sessions: [AgentSession]) -> [AgentSession] {
    sessions.map {
        var session = $0
        (session.process, session.otherProcess, session.processIsConfirmed) = (nil, nil, false)
        session.newestProcess = nil
        return session
    }
}

/// Which process each of the two copies names: none from the `curl` line, the
/// agent from the plugin, and a script that someone put around the hook.
@Test(arguments: [(nil, nil), (agent, nil), (nil, agent), (agent, agent), (agent, script), (script, agent)]
      as [(ProcIdentity?, ProcIdentity?)])
func aSecondCopyOfAnEventChangesNothing(first: ProcIdentity?, second: ProcIdentity?) throws {
    let recordings = try names()
    #expect(recordings.count >= 21)
    for name in recordings {
        var event = try recorded(name)
        for state in SessionState.allCases {
            event.process = first
            let once = SessionHub.apply(from: .claudeCode, event, to: [session(event.sessionID, state)], at: arrival)
            event.process = second
            let twice = SessionHub.apply(from: .claudeCode, event, to: once, at: arrival)
            #expect(withoutProcess(twice) == withoutProcess(once), "\(name) in state \(state)")
        }
    }
}

@Test func aStartThatIsNoCopyLeavesNoWorkBehind() throws {
    // Killed before its first prompt and resumed: what ran is not this
    // process's, and nothing would ever report its end.
    let event = try recorded("session-start.json")
    func tasks(after state: SessionState, silentFor seconds: TimeInterval) -> Int? {
        SessionHub.apply(from: .claudeCode, event, to: [session(event.sessionID, state, awake: 510 - seconds)],
                         at: arrival).last?.backgroundTasks
    }
    #expect(tasks(after: .starting, silentFor: 5) == 2, "a hook may take 5 s")
    #expect(tasks(after: .starting, silentFor: 5.1) == 0)
    #expect(tasks(after: .working, silentFor: 0) == 0)
}

@Test func aSecondCopyDoesNotTakeTheWorkOfAnotherWindow() throws {
    // Two windows change their session at the same time.
    let event = try recorded("session-start-clear.json")
    let before = [session("window-1", .done, tasks: 1, awake: 505), session("window-2", .done, tasks: 2, awake: 509)]
    let once = SessionHub.apply(from: .claudeCode, event, to: before, at: arrival)
    #expect(once.map(\.backgroundTasks) == [1, 0, 2])
    #expect(SessionHub.apply(from: .claudeCode, event, to: once, at: arrival) == once)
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
