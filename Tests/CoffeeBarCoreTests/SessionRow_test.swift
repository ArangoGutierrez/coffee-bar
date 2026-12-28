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
    var source = PowerSource.ac
    var watched: Set<AgentTool> = [.claudeCode]

    var now: Date { start.addingTimeInterval(Double(minute) * 60) }

    mutating func send(_ name: String, _ id: String = "a", tool: AgentTool = .claudeCode, call: String? = nil, by agent: String? = nil,
                       notification: NotificationKind? = nil, background: Int = 0,
                       source: String? = nil, change: SessionSwitch? = nil) {
        minute += 1
        sessions = SessionHub.apply(from: tool, HookEvent(
            hookEventName: name, sessionID: id, source: source, sessionSwitch: change, toolUseID: call,
            agentID: agent, notification: notification, runningBackgroundTasks: background), to: sessions, at: Moment(now))
    }

    private var conditions: HoldConditions {
        HoldConditions(awake: Moment(now).awake, powerSource: source, secondsSinceInput: idle,
                       interruptsReported: watched)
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

/// Named bug this catches: the click that opens the panel is input too. It counted as the
/// answer, so whoever looked for the agents that wait found this one at work.
@Test func aPromptWaitsUntilItsCallEndsAndNotUntilSomebodyTouchesTheMac() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("PreToolUse", call: "1")
    bench.send("Notification", notification: .permissionPrompt)
    #expect(said(bench.rows()) == ["a waiting permission"])
    #expect(bench.rows().first?.since == at(3))

    // The message that began the turn was typed here, before the prompt.
    bench.idle = 120
    #expect(said(bench.rows()) == ["a waiting permission"])

    // An answer is input as well, and nothing reports it. So the row says both.
    bench.minute += 1
    bench.idle = 5
    #expect(said(bench.rows()) == ["a waiting maybeAnswered"])
    #expect(bench.rows().first?.since == at(3))
    #expect(bench.rows().first?.hold?.reason == .toolCall, "an approved build is not cut short")
    bench.idle = 300
    #expect(said(bench.rows()) == ["a waiting maybeAnswered"], "it does not become unanswered again")

    bench.send("PostToolUse", call: "1")
    #expect(said(bench.rows()) == ["a working -"])
    #expect(bench.rows().first?.since == at(1))
}

/// Agents of one session work side by side. What another one does says nothing about the
/// prompt.
@Test func aPromptWaitsWhileOtherAgentsWork() {
    for (asks, works) in [(String?.none, "x"), ("x", String?.none), ("x", "y")] {
        var bench = Bench()
        bench.send("UserPromptSubmit")
        bench.send("PreToolUse", call: "1", by: asks)
        bench.send("PreToolUse", call: "2", by: works)
        bench.send("Notification", notification: .permissionPrompt)
        bench.send("PostToolUse", call: "2", by: works)
        #expect(said(bench.rows()) == ["a waiting permission"])
        #expect(bench.rows().first?.since == at(4))
        bench.idle = 5
        #expect(said(bench.rows()) == ["a waiting maybeAnswered"])
        bench.send("PreToolUse", call: "3", by: works)
        #expect(said(bench.rows()) == ["a waiting maybeAnswered"])
        bench.send("PostToolUse", call: "1", by: asks)
        #expect(said(bench.rows()) == ["a working -"])
    }
}

/// Named bug this catches: "Waiting on you" for the rest of a turn that goes on. A call that
/// the user refused with a remark reports no end, and neither does one with a long result.
@Test func anAgentThatGoesOnHasItsAnswer() {
    for agent in [nil, "x"] {
        var bench = Bench()
        bench.send("UserPromptSubmit")
        bench.send("PreToolUse", call: "1", by: agent)
        bench.send("Notification", notification: .permissionPrompt)
        #expect(said(bench.rows()) == ["a waiting permission"])
        bench.send("PreToolUse", call: "2", by: agent)
        #expect(said(bench.rows()) == ["a working -"], "nobody touched the Mac: an answer from a phone")
    }
}

@Test func aCallWhoseEndWasLostDoesNotOutliveThePromptOfTheNext() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    // Refused by a rule, which no hook reports.
    bench.send("PreToolUse", call: "1")
    bench.send("PreToolUse", call: "2")
    bench.send("Notification", notification: .permissionPrompt)
    bench.send("PostToolUse", call: "2")
    #expect(said(bench.rows()) == ["a waiting permission"], "the prompt can be about either")
    bench.send("PreToolUse", call: "3")
    #expect(said(bench.rows()) == ["a working -"])
}

/// Whoever types the next message has the dialog of the prompt no longer in front.
@Test func aNewPromptEndsEveryWait() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("Stop", background: 1)
    bench.send("PreToolUse", call: "1", by: "x")
    bench.send("Notification", notification: .permissionPrompt)
    #expect(said(bench.rows()) == ["a waiting permission"])
    bench.send("UserPromptSubmit")
    #expect(said(bench.rows()) == ["a working -"])
}

/// A subagent in the background goes on after the turn, and its prompt does too.
@Test func thePromptOfASubagentOutlivesTheTurn() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("PreToolUse", call: "1", by: "x")
    bench.send("Notification", notification: .permissionPrompt)
    bench.send("Stop", background: 1)
    #expect(said(bench.rows()) == ["a waiting permission"])
    #expect(bench.rows().first?.since == at(3))
    bench.idle = 5
    #expect(said(bench.rows()) == ["a waiting maybeAnswered"])
    bench.send("PreToolUse", call: "2", by: "x")
    #expect(said(bench.rows()) == ["a working -"])

    // The agent that the user talks to has ended its turn, so it has no prompt.
    bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("PreToolUse", call: "1")
    bench.send("Notification", notification: .permissionPrompt)
    bench.send("Stop", background: 1)
    #expect(said(bench.rows()) == ["a working background"])
}

@Test func aSecondPromptStartsTheWaitAgainOnlyWhereTheFirstMayBeAnswered() {
    for (idle, since) in [(TimeInterval?.none, 4), (30, 6)] {
        var bench = Bench()
        bench.send("UserPromptSubmit")
        bench.send("PreToolUse", call: "1")
        bench.send("PreToolUse", call: "2")
        bench.send("Notification", notification: .permissionPrompt)
        bench.minute += 1
        bench.idle = idle
        _ = bench.rows()
        bench.idle = nil
        bench.send("Notification", notification: .permissionPrompt)
        #expect(said(bench.rows()) == ["a waiting permission"])
        #expect(bench.rows().first?.since == at(since), "somebody at the Mac: \(idle != nil)")
    }
}

/// `/clear` and `/resume` open a session that has had no prompt, and what the one before
/// left running goes on. It keeps the Mac awake, so it is in the list.
@Test func aNewSessionThatTookOverWorkIsAtWork() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("Stop", background: 1)
    bench.send("SessionEnd", change: .clear)
    bench.minute -= 1
    bench.send("SessionStart", "b", source: "clear", change: .clear)
    #expect(said(bench.rows()) == ["b working background"])
    #expect(bench.rows().first?.since == at(3))
    #expect(bench.rows().first?.hold?.reason == .backgroundWork)
    bench.source = .battery
    bench.minute += 61
    #expect(said(bench.rows()) == [], "nothing holds, and nobody has prompted it")
}

/// A turn that is silent for longer than the Mac waits for it stays in the list, and the
/// row says that it no longer counts.
@Test func aTurnThatIsSilentForTooLongSaysThatItHoldsNothing() {
    var bench = Bench()
    bench.watched = []
    bench.send("UserPromptSubmit", tool: .codex)
    bench.send("PreToolUse", tool: .codex, call: "1")
    #expect(said(bench.rows()) == ["a working -"])
    bench.minute += Int(StalePolicy.standard.unwatchedCallTimeout / 60) - 1
    #expect(said(bench.rows()) == ["a working -"])
    bench.minute += 1
    #expect(said(bench.rows()) == ["a working silent"])
    #expect(bench.rows().first?.hold == nil)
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

@Test func aFormOfAServerKeepsItsTimeWhileItIsUp() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("PreToolUse", call: "1")
    bench.send("Notification", notification: .permissionPrompt)
    bench.minute += 1
    bench.idle = 5
    _ = bench.rows()
    bench.idle = nil
    bench.send("PostToolUse", call: "1")
    // Each wait counts from its own prompt, also after a compaction in between.
    bench.send("Notification", notification: .elicitationDialog)
    bench.send("SessionStart", source: "compact")
    #expect(said(bench.rows()) == ["a waiting permission"])
    #expect(bench.rows().first?.since == at(6))
    // Any sign of work ends one that belongs to no call.
    bench.send("PreToolUse", call: "2")
    #expect(said(bench.rows()) == ["a working -"])
}

@Test func aPromptThatStoodForHoursLeavesTheListWithItsSession() {
    var bench = Bench()
    bench.send("UserPromptSubmit")
    bench.send("PreToolUse", call: "1")
    bench.send("Notification", notification: .permissionPrompt)
    bench.minute += 239
    #expect(said(bench.rows()) == ["a waiting permission"])
    bench.minute += 1
    #expect(said(bench.rows()) == [])
}

@Test func theEndOfATurnEndsItsPrompt() {
    for (event, row) in [("Stop", "a done -"), ("Interrupt", "a done stopped"), ("StopFailure", "a waiting failed"),
                         ("UserPromptSubmit", "a working -")] {
        var bench = Bench()
        bench.send("UserPromptSubmit")
        bench.send("PreToolUse", call: "1")
        bench.send("Notification", notification: .permissionPrompt)
        bench.send(event)
        #expect(said(bench.rows()) == [row], "after \(event)")
    }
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
