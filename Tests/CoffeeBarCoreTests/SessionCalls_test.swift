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
                 cwd: nil, repoName: nil, state: state, stateEnteredAt: t0,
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
        #expect(out.backgroundIsGuess, "\(name) left a count that nothing confirms")
    }
}

@Test func theCountIsAGuessOnlyAfterATurnThatDidNotReportIt() throws {
    // The turn before said that two tasks run. A turn that ends without a list
    // leaves that number, and the tasks may have ended in between.
    let guessed = try apply(recorded("interrupt.json"), to: midTurn())
    #expect(guessed.backgroundIsGuess)
    // It stays one through the next turn and until a turn reports its own list.
    let next = try apply(recorded("user-prompt-submit.json"), to: guessed)
    #expect(next.backgroundIsGuess)
    #expect(!(try apply(recorded("stop-background-task.json"), to: next).backgroundIsGuess))

    // An idle prompt a minute after a turn that DID report is no such turn.
    let reported = try apply(recorded("stop-background-task.json"), to: midTurn())
    #expect(!(try apply(recorded("notification-idle-prompt.json"), to: reported).backgroundIsGuess))
    // Nothing counted, nothing guessed.
    #expect(!(try apply(recorded("interrupt.json"), to: midTurn(backgroundTasks: 0)).backgroundIsGuess))
}

@Test func anIdlePromptAfterAReportedTurnLeavesTheWorkOfASubagent() throws {
    // Named bug this catches: a subagent in the background starts a call after
    // the turn is over, which reads as work again. The idle prompt a minute later
    // then counted as the end of a second turn: it dropped the call, made the
    // count a guess, and cut the hold from four hours to one.
    let ended = try apply(recorded("stop-background-task.json"), to: midTurn(), awake: 600)
    let busy = try apply(call("PreToolUse", "subagent"), to: ended, awake: 620)
    #expect(busy.state == .working)
    let out = try apply(recorded("notification-idle-prompt.json"), to: busy, awake: 660)
    #expect(out.state == .awaitingInput)
    #expect(out.openCalls == ["subagent"])
    #expect(out.backgroundTasks == 1)
    #expect(!out.backgroundIsGuess)
}

@Test func anIdlePromptEndsACallThatNoBackgroundWorkCanHaveOpened() throws {
    // Named bug this catches: a turn that starts without a prompt, over nothing in
    // the background. Its call is the agent's own, so after Esc the idle prompt has
    // to close it. It read as a subagent's, and held the Mac for four hours.
    let ended = try apply(recorded("interrupt.json"), to: midTurn(backgroundTasks: 0), awake: 600)
    let busy = try apply(call("PreToolUse", "own"), to: ended, awake: 620)
    #expect(busy.openCalls == ["own"])
    let out = try apply(recorded("notification-idle-prompt.json"), to: busy, awake: 680)
    #expect(out.state == .awaitingInput)
    #expect(out.openCalls.isEmpty)
}

@Test func anIdlePromptEndsATurnWhoseStopWasLost() throws {
    let ended = try apply(recorded("stop-background-task.json"), to: midTurn())
    let asked = try apply(recorded("user-prompt-submit.json"), to: ended)
    let busy = try apply(call("PreToolUse", "lost"), to: asked)
    let out = try apply(recorded("notification-idle-prompt.json"), to: busy)
    #expect(out.state == .awaitingInput)
    #expect(out.openCalls.isEmpty)
    #expect(out.backgroundIsGuess)
}

@Test func aQuestionFromAnMCPServerWaitsOnThePersonUntilItIsAnswered() throws {
    // Named bug this catches: a form nobody fills in read as a tool call that
    // runs, and held the Mac for four hours.
    for name in ["notification-elicitation-dialog.json", "notification-elicitation-url-dialog.json"] {
        let asked = try apply(recorded(name), to: midTurn(), awake: 640)
        #expect(asked.state == .awaitingPermission, "\(name)")
        #expect(asked.openCalls == ["other"], "\(name)")
        #expect(asked.promptedAwake == 640, "\(name)")

        let answered = try apply(recorded("notification-elicitation-response.json"), to: asked)
        #expect(answered.state == .working, "\(name)")
        #expect(answered.openCalls == ["other"], "\(name)")
        #expect(answered.promptedAwake == nil, "\(name)")
    }
}

@Test func anAnswerThatArrivesLateStartsNothing() throws {
    // Each hook is its own process. Captured from Claude Code 2.1.358: the
    // answer and the end of its call left within the same millisecond.
    let over = try midTurn(.awaitingInput)
    let out = try apply(recorded("notification-elicitation-response.json"), to: over)
    #expect(out.state == .awaitingInput)
    #expect(out.stateEnteredAt == over.stateEnteredAt)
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

// MARK: - One process, two sessions

/// The payload with another session id, because every fixture carries the same.
private func recorded(_ name: String, session id: String) throws -> HookEvent {
    let url = fixtures.appending(path: name)
    var fields = try #require(
        try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    fields["session_id"] = id
    return try JSONDecoder().decode(HookEvent.self,
                                    from: JSONSerialization.data(withJSONObject: fields))
}

/// Ends session `old` with one payload and opens `new` with another.
private func change(_ end: String, _ start: String, from sessions: [AgentSession],
                    secondsBetween gap: TimeInterval = 1) throws -> [AgentSession] {
    let old = try #require(sessions.last).sessionID
    let ended = SessionHub.apply(from: .claudeCode, try recorded(end, session: old), to: sessions,
                                 at: Moment(date: t0.addingTimeInterval(100), awake: 600))
    return SessionHub.apply(from: .claudeCode, try recorded(start, session: "new"), to: ended,
                            at: Moment(date: t0.addingTimeInterval(100 + gap), awake: 600 + gap))
}

@Test func theSessionThatFollowsInTheSameProcessTakesTheBackgroundWork() throws {
    // Measured with Claude Code 2.1.358: a shell left in the background is still
    // running after /clear and after /resume, and the next turn of the new
    // session lists it. Named bug this catches: the Mac going to sleep on a
    // build because somebody typed /clear and left.
    for word in ["clear", "resume"] {
        var before = try midTurn(.awaitingInput)
        before.backgroundIsGuess = true
        let out = try switchSession(word, from: [before])
        #expect(out.map(\.state) == [.done, .starting], "\(word)")
        #expect(out.map(\.backgroundTasks) == [0, 2], "\(word)")
        #expect(out.map(\.backgroundIsGuess) == [false, true], "\(word)")
        #expect(out.map(\.openCalls) == [[], []], "\(word)")
    }
}

private func switchSession(_ word: String, from sessions: [AgentSession],
                     secondsBetween gap: TimeInterval = 1) throws -> [AgentSession] {
    try change("session-end-\(word).json", "session-start-\(word).json", from: sessions,
               secondsBetween: gap)
}

@Test func resumingTheSameSessionKeepsItsOwnBackgroundWork() throws {
    let id = try recorded("stop.json").sessionID
    var sessions = try [midTurn(.awaitingInput)]
    for name in ["session-end-resume.json", "session-start-resume.json"] {
        sessions = SessionHub.apply(from: .claudeCode, try recorded(name), to: sessions,
                                    at: Moment(date: t0, awake: 600))
    }
    #expect(sessions.map(\.sessionID) == [id])
    #expect(sessions.map(\.state) == [.starting])
    #expect(sessions.map(\.backgroundTasks) == [2])
}

@Test func aProcessThatEndedLeavesNothingToTake() throws {
    // `claude --resume` in a new process opens with the same word, and what the
    // old process had running is gone with it.
    let out = try change("session-end.json", "session-start-resume.json",
                         from: [midTurn(.awaitingInput)])
    #expect(out.map(\.backgroundTasks) == [0, 0])
}

@Test func aSessionThatOpensMuchLaterTakesNothing() throws {
    // The start that belonged to this end never arrived.
    let near = try switchSession("clear", from: [midTurn(.awaitingInput)], secondsBetween: 29)
    #expect(near.map(\.backgroundTasks) == [0, 2])
    let far = try switchSession("clear", from: [midTurn(.awaitingInput)], secondsBetween: 31)
    #expect(far.last?.backgroundTasks == 0)
}

@Test func anotherToolsSessionIsNotTheOneThatFollows() throws {
    let old = AgentSession(tool: .codex, sessionID: "codex", cwd: nil, repoName: nil,
                           state: .awaitingInput, stateEnteredAt: t0, lastEventAt: t0,
                           lastEventAwake: 500, backgroundTasks: 1, attentionSince: nil, turnCount: 0)
    let ended = SessionHub.apply(from: .codex, try recorded("session-end-clear.json", session: "codex"),
                                 to: [old], at: Moment(date: t0, awake: 600))
    let out = SessionHub.apply(from: .claudeCode, try recorded("session-start-clear.json", session: "new"),
                               to: ended, at: Moment(date: t0, awake: 601))
    #expect(out.last?.backgroundTasks == 0)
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

@Test func theRecordOfOpenCallsHasALimit() throws {
    // Any program of this user can post to the socket, and an id is a string of
    // its choosing.
    var one = try midTurn(openCalls: [])
    for number in 0 ..< 300 { one = try apply(call("PreToolUse", "call-\(number)"), to: one) }
    #expect(one.openCalls.count == 256)
    #expect(one.openCalls.contains("call-0"))
    // The calls it does know still close.
    #expect(try apply(call("PostToolUse", "call-0"), to: one).openCalls.count == 255)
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
