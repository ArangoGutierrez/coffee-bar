// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarCore

// What holds the Mac awake, and for how much silence. Numbers are literals here
// on purpose: the shipped limits are the promise, and a check that read them
// from the policy would move with it.

private let t0 = Date(timeIntervalSince1970: 1_000_000)
private let hour: TimeInterval = 3_600

/// A session whose last event came at 10,000 on the clock that stops in sleep.
private func session(_ state: SessionState = .working, calls: Set<String> = [],
                     background: Int = 0, isGuess: Bool = false,
                     promptedAwake: TimeInterval? = nil,
                     tool: AgentTool = .claudeCode, id: String = "s1") -> AgentSession {
    AgentSession(tool: tool, sessionID: id, cwd: nil, repoName: nil, pid: nil,
                 state: state, stateEnteredAt: t0, lastEventAt: t0,
                 lastEventAwake: 10_000, openCalls: calls, backgroundTasks: background,
                 backgroundIsGuess: isGuess, promptedAwake: promptedAwake, attentionSince: nil, turnCount: 0)
}

private func hold(_ session: AgentSession, silentFor silence: TimeInterval,
                  on source: PowerSource = .ac, secondsSinceInput: TimeInterval? = nil,
                  interrupts: Set<AgentTool> = [.claudeCode]) -> SessionHold? {
    SessionHub.holds([session], under: HoldConditions(
        awake: 10_000 + silence, powerSource: source,
        secondsSinceInput: secondsSinceInput, interruptsReported: interrupts)).first
}

/// The hold one second before the limit, and none at the limit.
private func expectLimit(_ limit: TimeInterval, for reason: SessionHold.Reason,
                         _ session: AgentSession, on source: PowerSource = .ac,
                         secondsSinceInput: TimeInterval? = nil,
                         interrupts: Set<AgentTool> = [.claudeCode],
                         sourceLocation: SourceLocation = #_sourceLocation) {
    let last = hold(session, silentFor: limit - 1, on: source,
                    secondsSinceInput: secondsSinceInput, interrupts: interrupts)
    #expect(last?.reason == reason, sourceLocation: sourceLocation)
    #expect(last?.remaining == 1, sourceLocation: sourceLocation)
    #expect(last?.silentFor == limit - 1, sourceLocation: sourceLocation)
    #expect(hold(session, silentFor: limit, on: source, secondsSinceInput: secondsSinceInput,
                 interrupts: interrupts) == nil, sourceLocation: sourceLocation)
}

// MARK: - The limits

@Test func aWorkingSessionHoldsForFifteenSilentMinutes() {
    expectLimit(900, for: .working, session(.working))
    expectLimit(900, for: .working, session(.working), on: .battery)
}

@Test func aSessionNobodyHasPromptedHoldsNothing() {
    // Named bug this catches: opening an agent and walking away kept the Mac
    // awake for 15 minutes. Measured with Claude Code 2.1.358, which reports the
    // start at once and the prompt separately.
    #expect(hold(session(.starting), silentFor: 0) == nil)
    #expect(hold(session(.starting), silentFor: 0, on: .battery, secondsSinceInput: 0) == nil)
}

@Test func anOpenCallHoldsForFourHoursWhenAnInterruptWouldBeSeen() {
    expectLimit(4 * hour, for: .toolCall, session(calls: ["a"]))
    expectLimit(4 * hour, for: .toolCall, session(calls: ["a"]), on: .battery)
}

@Test func anOpenCallHoldsForOneHourWhenAnInterruptWouldNotBeSeen() {
    // Escape cannot be told from a long build, so the wrong guess is bounded.
    expectLimit(hour, for: .toolCall, session(calls: ["a"]), interrupts: [])
    // Another tool's report says nothing about this one.
    expectLimit(hour, for: .toolCall, session(calls: ["a"], tool: .codex))
    // What the quick start promises to a launcher that sends an id.
    expectLimit(hour, for: .toolCall, session(calls: ["a"], tool: .activityBridge))
}

@Test func backgroundWorkHoldsForFourHoursOnPowerAndOneOnBattery() {
    for state in [SessionState.awaitingInput, .working] {
        expectLimit(4 * hour, for: .backgroundWork, session(state, background: 1), on: .ac)
        expectLimit(hour, for: .backgroundWork, session(state, background: 1), on: .battery)
        // The careful answer to a reading nobody has.
        expectLimit(hour, for: .backgroundWork, session(state, background: 1), on: .unknown)
    }
}

@Test func aCountThatNothingConfirmsHoldsForOneHour() {
    // The turn ended in an error or with Esc, so nobody said whether the task of
    // the turn before still runs. Named bug this catches: a build that had ended
    // held the Mac for four hours. Letting go at once would put it to sleep on a
    // build that had not.
    for source in [PowerSource.ac, .battery, .unknown] {
        expectLimit(hour, for: .backgroundWork,
                    session(.awaitingInput, background: 1, isGuess: true), on: source)
    }
    #expect(stateAfter(session(.awaitingInput, background: 1, isGuess: true),
                       silentFor: hour) == .awaitingInput, "it stays on the list of waiting sessions")
}

@Test func aPermissionPromptHoldsForFifteenMinutes() {
    expectLimit(900, for: .permissionPrompt,
                session(.awaitingPermission, calls: ["a"], promptedAwake: 10_000))
    // Without an id there is no call to remember the prompt by.
    expectLimit(900, for: .permissionPrompt, session(.awaitingPermission))
}

@Test func waitingForTheNextPromptHoldsNothing() {
    #expect(hold(session(.awaitingInput), silentFor: 0) == nil)
}

@Test func aFinishedSessionHoldsNothingWhateverItCarries() {
    for state in [SessionState.done, .failed, .stale] {
        #expect(hold(session(state, calls: ["a"], background: 3), silentFor: 0) == nil,
                "\(state.rawValue)")
    }
}

@Test func theLongestReasonWins() {
    // A session at work with a background task and an open call has three limits.
    let busy = session(calls: ["a"], background: 1)
    expectLimit(4 * hour, for: .backgroundWork, busy, interrupts: [])
    expectLimit(4 * hour, for: .toolCall, busy, on: .battery)
    // Equal limits name the call, which is what the user can go and look at.
    #expect(hold(busy, silentFor: 0)?.reason == .toolCall)
}

// MARK: - A prompt, and whether anybody was there to answer it

@Test func inputAfterThePromptCountsAsAnAnswer() {
    let prompted = session(.awaitingPermission, calls: ["a"], promptedAwake: 10_000)
    // 1,000 s after the prompt. Input 999 s ago came after it, 1,000 s ago did not.
    #expect(hold(prompted, silentFor: 1_000, secondsSinceInput: 999)?.reason == .toolCall)
    #expect(hold(prompted, silentFor: 1_000, secondsSinceInput: 1_000) == nil)
    #expect(hold(prompted, silentFor: 1_000, secondsSinceInput: nil) == nil)
    expectLimit(4 * hour, for: .toolCall, prompted, secondsSinceInput: 5)
}

@Test func aCallBesideAnUnansweredPromptDoesNotHoldForHours() {
    // Review Focus 1. Two calls run, one waits at a prompt, nobody is there. The
    // other one ends, which reads as work. The call left open is the one that
    // waits, and it must not hold the Mac for four hours.
    let left = session(.working, calls: ["b"], promptedAwake: 9_000)
    expectLimit(900, for: .working, left)
    #expect(hold(left, silentFor: 900, secondsSinceInput: 1)?.reason == .toolCall)
}

@Test func thePromptSurvivesUntilSomebodyComesBack() {
    // The same session after an hour alone. It holds nothing and it must still
    // be there, or the answer given on return would hold nothing either.
    let left = session(.working, calls: ["b"], promptedAwake: 9_000)
    let kept = SessionHub.expiring([left], at: Moment(date: t0, awake: 10_000 + hour),
                                   under: conditions(awake: 10_000 + hour))
    #expect(kept == [left])
    #expect(hold(kept[0], silentFor: hour, secondsSinceInput: 2)?.reason == .toolCall)
}

// MARK: - Retirement

private func conditions(awake: TimeInterval, on source: PowerSource = .ac,
                        secondsSinceInput: TimeInterval? = nil) -> HoldConditions {
    HoldConditions(awake: awake, powerSource: source, secondsSinceInput: secondsSinceInput,
                   interruptsReported: [.claudeCode])
}

private func stateAfter(_ session: AgentSession, silentFor silence: TimeInterval,
                        on source: PowerSource = .ac) -> SessionState? {
    let awake = 10_000 + silence
    return SessionHub.expiring([session], at: Moment(date: t0.addingTimeInterval(silence), awake: awake),
                               under: conditions(awake: awake, on: source)).first?.state
}

@Test func aSessionIsRetiredWhenNothingCouldHoldForIt() {
    #expect(stateAfter(session(.working), silentFor: 899) == .working)
    #expect(stateAfter(session(.working), silentFor: 900) == .stale)
    #expect(stateAfter(session(calls: ["a"]), silentFor: 4 * hour - 1) == .working)
    #expect(stateAfter(session(calls: ["a"]), silentFor: 4 * hour) == .stale)
}

@Test func aWaitingSessionStaysOnTheListForFourHours() {
    for state in SessionState.attentionStates {
        #expect(stateAfter(session(state), silentFor: 4 * hour - 1) == state)
        #expect(stateAfter(session(state), silentFor: 4 * hour) == .stale)
    }
}

@Test func theChargerComingBackBringsTheHoldBack() {
    // Review Focus 4. Two hours into a background job on battery the hold has
    // ended. The session must not have been retired for it.
    let job = session(.awaitingInput, background: 1)
    #expect(hold(job, silentFor: 2 * hour, on: .battery) == nil)
    #expect(stateAfter(job, silentFor: 2 * hour, on: .battery) == .awaitingInput)
    #expect(hold(job, silentFor: 2 * hour, on: .ac)?.reason == .backgroundWork)

    // The same for a session whose last event was work.
    let busy = session(.working, background: 1)
    #expect(stateAfter(busy, silentFor: 2 * hour, on: .battery) == .working)
}

@Test func anInterruptEntryThatComesBackBringsTheHoldBack() {
    // Two hours into a build the settings file is unreadable for one tick, or
    // the entry is gone and somebody pastes it again. The hold ends for that
    // long. Retiring the session would lose the call for good.
    let build = session(calls: ["a"])
    #expect(hold(build, silentFor: 2 * hour, interrupts: []) == nil)
    let awake = 10_000 + 2 * hour
    let kept = SessionHub.expiring([build], at: Moment(date: t0, awake: awake),
                                   under: HoldConditions(awake: awake, powerSource: .ac,
                                                         secondsSinceInput: nil, interruptsReported: []))
    #expect(kept == [build])
}

@Test func anAnswerIsRememberedOnceSeen() throws {
    // Somebody approved a long build and then locked the Mac or switched user,
    // and from then on nobody can say when the last input was. Named bug this
    // catches: the approval forgotten, and the build cut off after 15 minutes.
    let prompted = session(.awaitingPermission, calls: ["a"], promptedAwake: 10_000)
    let seen = SessionHub.expiring([prompted], at: Moment(date: t0, awake: 10_060),
                                   under: conditions(awake: 10_060, secondsSinceInput: 5))
    let after = try #require(seen.first)
    #expect(after.state == .awaitingPermission, "it is still the row the person may have to answer")
    #expect(hold(after, silentFor: 2 * hour, secondsSinceInput: nil)?.reason == .toolCall)

    // Input before the prompt answers nothing.
    let unseen = SessionHub.expiring([prompted], at: Moment(date: t0, awake: 10_060),
                                     under: conditions(awake: 10_060, secondsSinceInput: 61))
    #expect(unseen == [prompted])
}

@Test func aNightAsleepRetiresNothing() {
    // Review Focus 2. Eight hours pass on the wall and none on the clock that
    // stops in sleep, so no time passed for the call.
    let sleeping = session(calls: ["a"])
    let out = SessionHub.expiring([sleeping],
                                  at: Moment(date: t0.addingTimeInterval(8 * hour), awake: 10_001),
                                  under: conditions(awake: 10_001))
    #expect(out == [sleeping])
}

@Test func aRetiredSessionCarriesNoWork() throws {
    let out = SessionHub.expiring([session(calls: ["a"], background: 2, promptedAwake: 9_999)],
                                  at: Moment(date: t0, awake: 10_000 + 5 * hour),
                                  under: conditions(awake: 10_000 + 5 * hour))
    let retired = try #require(out.first)
    #expect(retired.state == .stale)
    #expect(retired.openCalls.isEmpty)
    #expect(retired.backgroundTasks == 0)
    #expect(retired.promptedAwake == nil)
}

// MARK: - The five sequences of the audit, end to end

/// Drives a list of events and ticks through the hub and the broker, and returns
/// whether the Mac was held after each one.
private func replay(_ steps: [(at: TimeInterval, event: HookEvent?)],
                    from tool: AgentTool = .claudeCode,
                    secondsSinceInput: TimeInterval? = nil) -> [Bool] {
    var sessions: [AgentSession] = []
    return steps.map { step in
        let now = Moment(date: t0.addingTimeInterval(step.at), awake: 50_000 + step.at)
        if let event = step.event {
            sessions = SessionHub.apply(from: tool, event, to: sessions, at: now)
        }
        let under = HoldConditions(awake: now.awake, powerSource: .ac,
                                   secondsSinceInput: secondsSinceInput,
                                   interruptsReported: [.claudeCode])
        sessions = SessionHub.expiring(sessions, at: now, under: under)
        return PowerBroker.decide(PowerInputs(holds: SessionHub.holds(sessions, under: under),
                                              powerSource: .ac, batteryPercent: 80)).idleSleepAssertion
    }
}

private func event(_ name: String, call: String? = nil, notification: NotificationKind? = nil,
                   background: Int = 0) -> HookEvent {
    HookEvent(hookEventName: name, sessionID: "s1", toolUseID: call,
              notification: notification, runningBackgroundTasks: background)
}

@Test func h1BackgroundWorkOutlivesTheTurn() {
    #expect(replay([(0, event("SessionStart")),
                    (5, event("PreToolUse", call: "a")),
                    (6, event("PostToolUse", call: "a")),
                    (10, event("Stop", background: 1)),
                    (600, nil),
                    (3_000, event("UserPromptSubmit")),
                    (3_010, event("Stop"))])
            == [false, true, true, true, true, true, false])
}

@Test func h2ALongAnswerWithNoToolCallIsProtected() {
    #expect(replay([(0, event("SessionStart")),
                    (60, event("Stop")),
                    (120, event("UserPromptSubmit")),
                    (420, nil),
                    (430, event("PreToolUse", call: "a"))])
            == [false, false, true, true, true])
}

@Test func h3ACallLongerThanTheOldTimeoutKeepsItsHold() {
    #expect(replay([(0, event("SessionStart")),
                    (5, event("PreToolUse", call: "a")),
                    (906, nil),
                    (1_800, nil),
                    (1_801, event("PostToolUse", call: "a")),
                    (1_802, event("Stop"))])
            == [false, true, true, true, true, false])
}

@Test func h4AnAgentThatWasRefusedCarriesOn() {
    #expect(replay([(0, event("PreToolUse", call: "a")),
                    (1, event("PermissionDenied", call: "a")),
                    (120, nil),
                    (130, event("PreToolUse", call: "b"))])
            == [true, true, true, true])
}

@Test func h5APromptNobodyAnswersLetsTheMacGo() {
    let prompt: [(at: TimeInterval, event: HookEvent?)] = [
        (0, event("PreToolUse", call: "a")),
        (6, event("Notification", notification: .permissionPrompt)),
        (905, nil),
        (906, nil),
        (5_000, nil)]
    #expect(replay(prompt) == [true, true, true, false, false])
    // Somebody typed after the prompt, so it may be the approval of a long call.
    #expect(replay(prompt, secondsSinceInput: 1) == [true, true, true, true, true])
}

@Test func aFormNobodyFillsInLetsTheMacGo() {
    #expect(replay([(0, event("PreToolUse", call: "a")),
                    (6, event("Notification", notification: .elicitationDialog)),
                    (905, nil),
                    (906, nil)])
            == [true, true, true, false])
}

@Test func aSenderWithoutCallIDsKeepsTheOldLimit() {
    // Review Focus 5. Cursor and the activity bridge.
    #expect(replay([(0, event("PreToolUse")), (899, nil), (900, nil)], from: .activityBridge)
            == [true, true, false])
}
