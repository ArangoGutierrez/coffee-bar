// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarCore

// What a session record keeps beside its state: the open tool calls, the
// background tasks, and when a permission prompt appeared. The state alone
// could not say that work was still running after a turn, or that a silent
// session was inside a long call.
//
// Every transition below is driven by a payload captured from Claude Code.

private let t0 = Date(timeIntervalSince1970: 1_000_000)

private var fixtures: URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/claude-hooks")
}

private func recorded(_ name: String) throws -> HookEvent {
    try JSONDecoder().decode(HookEvent.self,
                             from: Data(contentsOf: fixtures.appending(path: name)))
}

/// The id every captured tool call carries, read from the corpus.
private func recordedCall() throws -> String {
    try #require(try recorded("pre-tool-use.json").toolUseID)
}

/// A session in the middle of a turn: one call open that no fixture closes, and
/// two background tasks that no fixture reports.
private func midTurn(_ state: SessionState = .working,
                     openCalls: Set<String> = ["other"],
                     backgroundTasks: Int = 2,
                     promptedAwake: TimeInterval? = nil) throws -> AgentSession {
    AgentSession(tool: .claudeCode, sessionID: try recorded("stop.json").sessionID,
                 cwd: nil, repoName: nil, pid: nil, state: state, stateEnteredAt: t0,
                 lastEventAt: t0, lastEventAwake: 500, openCalls: openCalls,
                 backgroundTasks: backgroundTasks, promptedAwake: promptedAwake,
                 attentionSince: nil, turnCount: 0)
}

private func apply(_ event: HookEvent, to session: AgentSession,
                   awake: TimeInterval = 600) throws -> AgentSession {
    let out = SessionHub.apply(from: session.tool, event, to: [session],
                               at: Moment(date: t0.addingTimeInterval(100), awake: awake))
    #expect(out.count == 1)
    return try #require(out.first)
}

private func call(_ name: String, _ id: String?) throws -> HookEvent {
    HookEvent(hookEventName: name, sessionID: try recorded("stop.json").sessionID, toolUseID: id)
}

// MARK: - One row of the design's table each

@Test func aToolCallIsOpenFromItsStartToItsEnd() throws {
    let id = try recordedCall()
    let during = try apply(recorded("pre-tool-use.json"), to: midTurn())
    #expect(during.state == .working)
    #expect(during.openCalls == ["other", id])
    #expect(during.backgroundTasks == 2)

    let after = try apply(recorded("post-tool-use.json"), to: during)
    #expect(after.state == .working)
    #expect(after.openCalls == ["other"])
    #expect(after.backgroundTasks == 2)
}

@Test func aFailedCommandClosesItsCallToo() throws {
    // A command that exits with an error sends this and never `PostToolUse`.
    // Left unwired, its call stays open for hours after it ended.
    let out = try apply(recorded("post-tool-use-failure.json"),
                        to: midTurn(openCalls: ["other", recordedCall()]))
    #expect(out.state == .working)
    #expect(out.openCalls == ["other"])
    #expect(out.backgroundTasks == 2)
}

@Test func aDeniedCallIsClosedAndTheAgentCarriesOn() throws {
    // The auto mode classifier refused the call. Nobody was asked, and the agent
    // tries something else. The old rule let the Mac sleep here and told the
    // user that the agent was waiting for them.
    let denied = try recorded("permission-denied.json")
    let id = try #require(denied.toolUseID)
    let out = try apply(denied, to: midTurn(openCalls: ["other", id]))
    #expect(out.state == .working)
    #expect(out.openCalls == ["other"])
    #expect(out.attentionSince == nil)
    #expect(AttentionList.rows(from: [out]).isEmpty)
}

@Test func aPromptStartsWorkAndLeavesNoCallFromTheTurnBefore() throws {
    let out = try apply(recorded("user-prompt-submit.json"), to: midTurn(.awaitingInput))
    #expect(out.state == .working)
    #expect(out.openCalls.isEmpty)
    #expect(out.backgroundTasks == 2, "a new prompt does not end background work")
}

@Test func theEndOfATurnReportsWhatIsStillRunning() throws {
    let busy = try apply(recorded("stop-background-task.json"), to: midTurn(backgroundTasks: 0))
    #expect(busy.state == .awaitingInput)
    #expect(busy.openCalls.isEmpty)
    #expect(busy.backgroundTasks == 1)

    let idle = try apply(recorded("stop.json"), to: midTurn(backgroundTasks: 2))
    #expect(idle.state == .awaitingInput)
    #expect(idle.backgroundTasks == 0, "the count is replaced, not added to")
}

@Test func anInterruptAndAnAPIErrorEndTheTurn() throws {
    // Neither sends `Stop`. Without them the Mac stays awake for the length of
    // the timeout after the work is over.
    for name in ["interrupt.json", "stop-failure.json"] {
        let out = try apply(recorded(name), to: midTurn())
        #expect(out.state == .awaitingInput, "\(name)")
        #expect(out.openCalls.isEmpty, "\(name)")
        #expect(out.backgroundTasks == 2, "\(name) says nothing about background tasks")
    }
}

@Test func aPermissionPromptWaitsOnThePersonAndKeepsItsCall() throws {
    let out = try apply(recorded("notification-permission-prompt.json"), to: midTurn(), awake: 640)
    #expect(out.state == .awaitingPermission)
    #expect(out.openCalls == ["other"])
    #expect(out.backgroundTasks == 2)
    #expect(out.promptedAwake == 640)
    #expect(AttentionList.rows(from: [out]).count == 1)
}

@Test func anIdlePromptCoversAStopThatNeverArrived() throws {
    let out = try apply(recorded("notification-idle-prompt.json"), to: midTurn())
    #expect(out.state == .awaitingInput)
    #expect(out.openCalls.isEmpty)
    #expect(out.backgroundTasks == 2)
    #expect(out.promptedAwake == nil)
}

@Test func aNotificationOfAnyOtherKindChangesNothing() throws {
    // Named bug this catches: every notification read as "the agent waits". An
    // authentication notice in the middle of a build would let the Mac sleep.
    let before = try midTurn()
    let raw = Data(#"{"hook_event_name":"Notification","session_id":"\#(before.sessionID)","notification_type":"auth_success"}"#.utf8)
    let event = try JSONDecoder().decode(HookEvent.self, from: raw)
    #expect(try apply(event, to: before) == before)
}

@Test func aCompactionLeavesTheSessionAsItWas() throws {
    // A compaction sends `SessionStart` too, in the middle of a turn or typed at
    // an idle prompt. Named bug this catches: reading it as a new session, so
    // that the Mac sleeps on a long turn at the moment its context fills up, or
    // stays awake because somebody typed /compact and left.
    let compaction = try recorded("session-start-compact.json")
    for state in [SessionState.starting, .working, .awaitingPermission, .awaitingInput] {
        let before = try midTurn(state, promptedAwake: 550)
        let out = try apply(compaction, to: before)
        #expect(out.state == state)
        #expect(out.openCalls == ["other"])
        #expect(out.backgroundTasks == 2)
        #expect(out.promptedAwake == 550)
        #expect(out.stateEnteredAt == before.stateEnteredAt)
        #expect(out.lastEventAwake == 600, "a compaction is a sign of life")
    }
}

@Test func aCompactionOfASessionNotFollowedMeansWork() throws {
    // coffee-bar was started in the middle of a turn, or it had given up on the
    // session. Nothing says which kind of compaction this is, so the work wins.
    let compaction = try recorded("session-start-compact.json")
    let new = SessionHub.apply(from: .claudeCode, compaction, to: [],
                               at: Moment(date: t0, awake: 600))
    #expect(new.map(\.state) == [.working])
    #expect(try apply(compaction, to: midTurn(.stale)).state == .working)
}

@Test func aSessionThatOpensHasNothingRunning() throws {
    // A resumed session is a new process. What the old one had running is gone.
    let out = try apply(recorded("session-start.json"), to: midTurn(promptedAwake: 550))
    #expect(out.state == .starting)
    #expect(out.openCalls.isEmpty)
    #expect(out.backgroundTasks == 0)
    #expect(out.promptedAwake == nil)
}

@Test func anEndedSessionCarriesNothing() throws {
    let out = try apply(recorded("session-end.json"), to: midTurn(promptedAwake: 550))
    #expect(out.state == .done)
    #expect(out.openCalls.isEmpty)
    #expect(out.backgroundTasks == 0)
    #expect(out.promptedAwake == nil)
}

// MARK: - Call ids that do not pair up

@Test func anEventWithoutACallIDOpensNothing() throws {
    // Cursor and the activity bridge send no id. A call opened without one is a
    // call that nothing can close.
    for name in ["PreToolUse", "PostToolUse"] {
        let out = try apply(call(name, nil), to: midTurn())
        #expect(out.state == .working)
        #expect(out.openCalls == ["other"], "\(name)")
    }
}

@Test func aRepeatedCallIDIsOneCall() throws {
    let once = try apply(call("PreToolUse", "a"), to: midTurn(openCalls: []))
    let twice = try apply(call("PreToolUse", "a"), to: once)
    #expect(twice.openCalls == ["a"])
    #expect(try apply(call("PostToolUse", "a"), to: twice).openCalls.isEmpty)
}

@Test func closingACallNobodyOpenedChangesNoOther() throws {
    let out = try apply(call("PostToolUse", "never-seen"), to: midTurn())
    #expect(out.openCalls == ["other"])
}

@Test func aSessionFirstSeenInTheMiddleOfACallHasThatCall() throws {
    // coffee-bar started, or restarted, while the agent was already working.
    let out = SessionHub.apply(from: .claudeCode, try recorded("pre-tool-use.json"), to: [],
                               at: Moment(date: t0, awake: 77))
    #expect(out.first?.openCalls == [try recordedCall()])
    #expect(out.first?.lastEventAwake == 77)

    let ended = SessionHub.apply(from: .claudeCode, try recorded("stop-background-task.json"), to: [],
                                 at: Moment(date: t0, awake: 77))
    #expect(ended.first?.backgroundTasks == 1)
}

// MARK: - How long a prompt is remembered

@Test func anotherCallEndingDoesNotForgetThePrompt() throws {
    // Two calls run side by side and one of them waits at a prompt. The state
    // follows the newest event, so the record is what still knows.
    let both = try midTurn(.awaitingPermission, openCalls: ["a", "b"], promptedAwake: 550)
    let out = try apply(call("PostToolUse", "a"), to: both)
    #expect(out.state == .working)
    #expect(out.openCalls == ["b"])
    #expect(out.promptedAwake == 550)
}

@Test func thePromptIsForgottenOnceNoCallIsOpen() throws {
    let one = try midTurn(.awaitingPermission, openCalls: ["a"], promptedAwake: 550)
    #expect(try apply(call("PostToolUse", "a"), to: one).promptedAwake == nil)
    #expect(try apply(recorded("interrupt.json"), to: one).promptedAwake == nil)
    #expect(try apply(recorded("user-prompt-submit.json"), to: one).promptedAwake == nil)
}

// MARK: - The second clock

@Test func everyAcceptedEventMovesBothClocks() throws {
    let out = try apply(recorded("pre-tool-use.json"), to: midTurn(), awake: 912)
    #expect(out.lastEventAt == t0.addingTimeInterval(100))
    #expect(out.lastEventAwake == 912)
}

@Test func anIgnoredEventMovesNeither() throws {
    let before = try midTurn()
    for name in ["PreCompact", "SomeFutureEvent"] {
        #expect(try apply(call(name, nil), to: before) == before, "\(name)")
    }
}
