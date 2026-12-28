// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import CoffeeBarCore

// What the panel lists: every open session once, as waiting, working or done.

private let start = Date(timeIntervalSince1970: 1_000_000)

/// One session, driven by the events a tool sends, a minute apart.
private struct Bench {
    var sessions: [AgentSession] = []
    var minute = 0
    /// Seconds since somebody used the Mac. `nil` when nobody can tell.
    var idle: TimeInterval?

    var now: Date { start.addingTimeInterval(Double(minute) * 60) }

    mutating func send(_ name: String, _ id: String = "a", tool: AgentTool = .claudeCode, call: String? = nil,
                       notification: NotificationKind? = nil, background: Int = 0,
                       source: String? = nil) {
        minute += 1
        sessions = SessionHub.apply(from: tool, HookEvent(
            hookEventName: name, sessionID: id, source: source, toolUseID: call, notification: notification,
            runningBackgroundTasks: background), to: sessions, at: Moment(now))
    }

    private var conditions: HoldConditions {
        HoldConditions(awake: Moment(now).awake, powerSource: .ac, secondsSinceInput: idle,
                       interruptsReported: [.claudeCode])
    }

    mutating func rows() -> [SessionRow] {
        sessions = SessionHub.expiring(sessions, at: Moment(now), under: conditions)
        return SessionRow.rows(of: sessions, holds: SessionHub.holds(sessions, under: conditions))
    }
}

private func at(_ minute: Int) -> Date { start.addingTimeInterval(Double(minute) * 60) }

private func said(_ rows: [SessionRow]) -> [String] {
    rows.map { row in "\(row.session.sessionID) \(row.group) \(row.note.map { "\($0)" } ?? "-")" }
}

@Test func aSessionIsWorkingFromThePromptToTheEndOfTheTurn() {
    var bench = Bench()
    bench.send("SessionStart")
    #expect(bench.rows() == [], "a session that nobody has prompted has nothing to show")
    bench.send("UserPromptSubmit")
    #expect(said(bench.rows()) == ["a working -"])
    bench.send("Stop")
    #expect(said(bench.rows()) == ["a done -"])
    #expect(bench.rows().first?.since == at(3), "the time at which the turn ended")
    bench.send("SessionEnd")
    #expect(bench.rows() == [])
}

@Test func howATurnEndedIsRemembered() {
    for (event, ending, row) in [("Stop", AgentSession.TurnEnding.finished, "a done -"),
                                 ("Interrupt", .stopped, "a done stopped"),
                                 ("StopFailure", .failed, "a waiting failed")] {
        var bench = Bench()
        bench.send("UserPromptSubmit")
        #expect(bench.sessions.first?.turnEnding == nil)
        bench.send(event)
        #expect(bench.sessions.first?.turnEnding == ending)
        #expect(said(bench.rows()) == [row])
        // The reminder that comes a minute later says nothing new.
        bench.send("Notification", notification: .idlePrompt)
        #expect(said(bench.rows()) == [row])
        bench.send("UserPromptSubmit")
        #expect(bench.sessions.first?.turnEnding == nil, "the next turn has not ended")
        #expect(said(bench.rows()) == ["a working -"])
    }
}

@Test func theEndOfATurnOfCursorIsOneToo() {
    var sessions = SessionHub.apply(from: .cursor, HookEvent(hookEventName: "beforeSubmitPrompt", sessionID: "c"),
                                    to: [], at: Moment(at(1)))
    #expect(sessions.first?.turnBeganAt == at(1))
    sessions = SessionHub.apply(from: .cursor, HookEvent(hookEventName: "stop", sessionID: "c"),
                                to: sessions, at: Moment(at(2)))
    #expect(sessions.first?.turnEnding == .finished)
    // Cursor names the prompt in its own way, and the turn after it counts from there.
    sessions = SessionHub.apply(from: .cursor, HookEvent(hookEventName: "beforeSubmitPrompt", sessionID: "c"),
                                to: sessions, at: Moment(at(9)))
    #expect(sessions.first?.turnBeganAt == at(9))
    #expect(sessions.first?.turnEnding == nil)
}

@Test func aTurnCountsFromItsPromptAndNotFromTheLastPermission() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("PreToolUse", call: "1")
    bench.send("Notification", notification: .permissionPrompt)
    bench.send("PostToolUse", call: "1")
    #expect(bench.sessions.first?.stateEnteredAt == at(4))
    #expect(bench.rows().first?.since == at(1))
}

/// Where the prompt has no hook, the first call after a rest is the first word of a turn.
/// With work in the background it can be the call of a subagent, which starts nothing.
@Test func aCallWithoutAPromptStartsATurnOnlyAfterARest() {
    for (background, began, ending) in [(0, 3, nil), (1, 1, AgentSession.TurnEnding.finished)] {
        var bench = Bench()
        bench.send("UserPromptSubmit")
        bench.send("Stop", background: background)
        bench.send("PreToolUse", call: "1")
        #expect(bench.sessions.first?.turnBeganAt == at(began), "with \(background) in the background")
        #expect(bench.sessions.first?.turnEnding == ending)
        #expect(bench.rows().first?.group == .working)
        #expect(bench.rows().first?.since == at(began))
    }
}

@Test func aSessionThatStartsAgainHasHadNoTurn() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("StopFailure")
    bench.send("SessionEnd")
    bench.send("SessionStart")
    #expect(bench.sessions.first?.turnBeganAt == nil)
    #expect(bench.sessions.first?.turnEnding == nil)
    #expect(bench.rows() == [])
}

@Test func anUnansweredPromptWaitsAndAnAnsweredOneWorks() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("PreToolUse", call: "1")
    bench.send("Notification", notification: .permissionPrompt)
    #expect(said(bench.rows()) == ["a waiting permission"])
    #expect(bench.rows().first?.since == at(3))

    // Nothing reports the answer. Somebody has used the Mac since, and the call is still open.
    bench.minute += 1
    bench.idle = 5
    #expect(said(bench.rows()) == ["a working -"])
    #expect(bench.rows().first?.since == at(1))
}

/// Named bug this catches: the hold of a session names its longest reason, and with a server
/// left running that is the background. The panel then said that nobody waits.
@Test func aPromptWaitsAlsoWhileWorkOfAnEarlierTurnRuns() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("Stop", background: 1)
    #expect(said(bench.rows()) == ["a working background"])
    bench.send("UserPromptSubmit")
    #expect(said(bench.rows()) == ["a working -"])
    bench.send("PreToolUse", call: "1")
    bench.send("Notification", notification: .permissionPrompt)
    #expect(said(bench.rows()) == ["a waiting permission"])
    #expect(bench.rows().first?.hold?.reason == .backgroundWork)
}

@Test func aFailedTurnWaitsAlsoWhileWorkIsLeft() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("Stop", background: 1)
    bench.send("UserPromptSubmit")
    bench.send("StopFailure")
    #expect(said(bench.rows()) == ["a waiting failed"])
}

@Test func aFormOfAServerWaitsWithoutAnyCall() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("Notification", notification: .elicitationDialog)
    #expect(said(bench.rows()) == ["a waiting permission"])
    // The conversation is compacted while the form is up, and no call stands for it.
    bench.send("SessionStart", source: "compact")
    #expect(said(bench.rows()) == ["a waiting permission"])
    bench.send("Notification", notification: .elicitationResponse)
    #expect(said(bench.rows()) == ["a working -"])
}

@Test func thoseThatWaitComeFirstAndTheLongestOfThemFirst() {
    var bench = Bench()
    for id in ["w1", "w2", "p1", "p2", "d1", "d2"] { bench.send("UserPromptSubmit", id) }
    for id in ["d1", "d2"] { bench.send("Stop", id) }
    for id in ["p1", "p2"] { bench.send("Notification", id, notification: .permissionPrompt) }
    #expect(said(bench.rows()) == [
        "p1 waiting permission", "p2 waiting permission", "w1 working -", "w2 working -", "d2 done -", "d1 done -",
    ])
}

@Test func twoSessionsOfTheSameMomentKeepTheirPlaces() {
    // Named bug this catches: rows that change places at every tick.
    let twins = ["b", "a"].map {
        AgentSession(tool: .codex, sessionID: $0, cwd: nil, repoName: nil, state: .awaitingInput, stateEnteredAt: start,
                     lastEventAt: start, attentionSince: start, turnCount: 1)
    }
    #expect(SessionRow.rows(of: twins, holds: []).map(\.session.sessionID) == ["a", "b"])
    #expect(SessionRow.rows(of: twins.reversed(), holds: []).map(\.session.sessionID) == ["a", "b"])
}
