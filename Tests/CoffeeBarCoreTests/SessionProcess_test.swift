// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import CoffeeBarCore

// An agent that is killed sends no last event. A hook that names the process it
// ran under lets the app see for itself that the agent is gone.

private let t0 = Date(timeIntervalSince1970: 1_000_000)
private let agent = ProcIdentity(pid: 4242, startedAtSeconds: 900_000, startedAtMicroseconds: 17)
/// The same number, given to another process later.
private let reused = ProcIdentity(pid: 4242, startedAtSeconds: 990_000, startedAtMicroseconds: 17)

private func event(_ name: String, from process: ProcIdentity?, call: String? = nil,
                   background: Int = 0) -> HookEvent {
    var event = HookEvent(hookEventName: name, sessionID: "s", toolUseID: call,
                          runningBackgroundTasks: background)
    event.process = process
    return event
}

private func sessions(after events: [HookEvent]) -> [AgentSession] {
    events.reduce([]) { SessionHub.apply(from: .claudeCode, $1, to: $0, now: t0) }
}

private func ending(_ sessions: [AgentSession], alive: Set<ProcIdentity>) -> [AgentSession] {
    SessionHub.ending(sessions, at: Moment(t0.addingTimeInterval(60))) { !alive.contains($0) }
}

// MARK: - The header

@Test func aProcessGoesOverTheWireAndBack() {
    #expect(agent.headerValue == "4242.900000.17")
    #expect(ProcIdentity(headerValue: "4242.900000.17") == agent)
}

@Test(arguments: ["", "4242", "4242.900000", "4242.900000.17.1", "0.1.1", "1.1.1", "-5.1.1", "+5.1.1",
                  "a.1.1", "4242.1.", ".1.1", "4242.-1.1", "4242. 1.1", "99999999999.1.1", "٤٢.1.1",
                  "4242.99999999999999999999.1"])
func aHeaderThatNamesNoProcessIsNotRead(_ value: String) {
    #expect(ProcIdentity(headerValue: value) == nil)
}

@Test func theBodyOfAnEventCannotNameAProcess() throws {
    // Only the listener sets it, from a header that the hook command writes.
    let body = #"{"session_id":"s","hook_event_name":"Stop","process":{"pid":4242,"startedAtSeconds":1,"startedAtMicroseconds":1}}"#
    #expect(try JSONDecoder().decode(HookEvent.self, from: Data(body.utf8)).process == nil)
}

// MARK: - Which process a session belongs to

@Test func aSecondEventFromTheSameProcessConfirmsIt() {
    // A hook may be wrapped in a script that ends with the event. Its number is
    // different every time, and a session must not end with it.
    let one = sessions(after: [event("UserPromptSubmit", from: agent)])[0]
    #expect(one.process == agent)
    #expect(!one.processIsConfirmed)

    let two = sessions(after: [event("UserPromptSubmit", from: agent), event("PreToolUse", from: agent)])[0]
    #expect(two.process == agent)
    #expect(two.processIsConfirmed)
}

@Test func anotherProcessTakesOverWithItsSecondEvent() {
    let confirmed = [event("UserPromptSubmit", from: agent), event("PreToolUse", from: agent)]
    let once = sessions(after: confirmed + [event("PreToolUse", from: reused)])
    #expect(once[0].process == agent && once[0].processIsConfirmed)
    #expect(ending(once, alive: [reused]) == once, "the newcomer may be the agent now")
    let twice = sessions(after: confirmed + [event("PreToolUse", from: reused), event("PreToolUse", from: reused)])
    #expect(twice[0].process == reused && twice[0].processIsConfirmed)
    #expect(ending(twice, alive: [agent])[0].state == .done, "the first one no longer counts")
}

@Test(arguments: [true, false])
func aWrapperBesideThePluginDoesNotHideTheAgent(wrapperIsFirst: Bool) {
    // The plugin's copy names the agent. The copy from the settings file comes
    // through a script, which is another process every time.
    func wrapper(_ number: Int32) -> ProcIdentity {
        ProcIdentity(pid: 5000 + number, startedAtSeconds: 900_100, startedAtMicroseconds: 1)
    }
    let events = ["UserPromptSubmit", "PreToolUse"].enumerated().flatMap { index, name in
        let copies = [event(name, from: agent, call: "a"), event(name, from: wrapper(Int32(index)), call: "a")]
        return wrapperIsFirst ? copies.reversed() : copies
    }
    let working = sessions(after: events)
    #expect(working[0].process == agent && working[0].processIsConfirmed)
    #expect(ending(working, alive: [agent]) == working)
    #expect(ending(working, alive: [])[0].state == .done)
}

@Test func aSessionThatStartsAgainForgetsTheProcessItHad() {
    // The agent was killed and the conversation goes on in another process,
    // whose hook is wrapped in a script. Neither the first process nor the
    // script says that this one is gone.
    //
    // `ServingModel.ingest` looks for the first process before it takes in a
    // start, so the session is over by then.
    let killed = sessions(after: [event("UserPromptSubmit", from: agent), event("PreToolUse", from: agent)])
    for name in ["SessionStart", "UserPromptSubmit"] {
        let back = SessionHub.apply(from: .claudeCode, event(name, from: reused),
                                    to: ending(killed, alive: []), now: t0)
        #expect(back[0].process == reused && !back[0].processIsConfirmed, "\(name)")
        #expect(ending(back, alive: []) == back, "\(name)")
    }
}

/// `claude --resume` in a second window opens the same conversation again.
private let second = ProcIdentity(pid: 5151, startedAtSeconds: 900_500, startedAtMicroseconds: 3)

@Test(arguments: ["SessionStart", "SessionEnd"])
func aSecondWindowDoesNotEndTheWorkOfTheFirst(name: String) {
    // Named bug this catches: opening or closing the conversation somewhere else
    // cleared the open call, so the Mac slept under a build in the first window.
    let working = sessions(after: [event("Stop", from: agent, background: 2),
                                   event("PreToolUse", from: agent, call: "build")])
    let both = SessionHub.apply(from: .claudeCode, event(name, from: second), to: working, now: t0)[0]
    #expect(both.state == .working)
    #expect(both.openCalls == ["build"])
    #expect(both.backgroundTasks == 2)
    #expect(both.process == agent && both.processIsConfirmed)

    // The first window still ends the session when it goes. The second one is
    // open and idle, and would otherwise vouch for a call it never made.
    #expect(ending([both], alive: [second])[0].state == .done)
}

@Test func theWindowThatWorksNowCanEndTheSession() {
    // Named bug this catches: the second window sent a prompt and was closed. Its
    // end was ignored as one of an idle window, and the session "worked" on for as
    // long as the first window stayed open.
    let first = [event("PreToolUse", from: agent, call: "a"), event("PostToolUse", from: agent, call: "a")]
    let asked = sessions(after: first + [event("UserPromptSubmit", from: second)])
    #expect(asked[0].state == .working && asked[0].process == agent)
    let closed = SessionHub.apply(from: .claudeCode, event("SessionEnd", from: second), to: asked, now: t0)[0]
    #expect(closed.state == .done)

    // The first window worked since, so the second one is idle again.
    let back = SessionHub.apply(from: .claudeCode, event("PreToolUse", from: agent, call: "build"), to: asked, now: t0)
    let both = SessionHub.apply(from: .claudeCode, event("SessionEnd", from: second), to: back, now: t0)[0]
    #expect(both.state == .working)
    #expect(both.openCalls == ["build"])
}

@Test func anIdlePromptDoesNotMakeAWindowTheOneThatWorks() {
    // Named bug this catches: the first window waits, and the second one left a build
    // behind. The idle prompt of the first one, a minute later, made it the newest, so
    // closing it ended the hold on the build.
    var idle = HookEvent(hookEventName: "Notification", sessionID: "s", notification: .idlePrompt)
    idle.process = agent
    let working = sessions(after: [event("PreToolUse", from: agent), event("Stop", from: agent),
                                   event("UserPromptSubmit", from: second), event("PreToolUse", from: second, call: "b"),
                                   event("Stop", from: second, background: 1), idle])
    #expect(working[0].process == second && working[0].backgroundTasks == 1)
    let closed = SessionHub.apply(from: .claudeCode, event("SessionEnd", from: agent), to: working, now: t0)[0]
    #expect(closed.state == .awaitingInput)
    #expect(closed.backgroundTasks == 1)
}

@Test func theOwnProcessStillStartsAndEndsItsSession() {
    let working = sessions(after: [event("PreToolUse", from: agent, call: "a"), event("PreToolUse", from: agent)])
    let restarted = SessionHub.apply(from: .claudeCode, event("SessionStart", from: agent), to: working, now: t0)[0]
    #expect(restarted.state == .starting && restarted.openCalls.isEmpty)
    let over = SessionHub.apply(from: .claudeCode, event("SessionEnd", from: agent), to: working, now: t0)[0]
    #expect(over.state == .done)
    // The `curl` line names nobody, so its word counts.
    let unnamed = SessionHub.apply(from: .claudeCode, event("SessionEnd", from: nil), to: working, now: t0)[0]
    #expect(unnamed.state == .done)
}

@Test func anEventThatNamesNoProcessChangesNothing() {
    // The user may have wired the `curl` line beside the plugin.
    let confirmed = [event("UserPromptSubmit", from: agent), event("PreToolUse", from: agent)]
    let after = sessions(after: confirmed + [event("PostToolUse", from: nil)])[0]
    #expect(after.process == agent)
    #expect(after.processIsConfirmed)
}

@Test func aSessionThatComesBackWithoutAProcessForgetsTheOldOne() {
    // `claude --resume` keeps the session id. The hooks may be the `curl` lines
    // by then, and the process of the first run is gone for good.
    let first = [event("UserPromptSubmit", from: agent), event("PreToolUse", from: agent),
                 event("SessionEnd", from: agent)]
    let back = sessions(after: first + [event("UserPromptSubmit", from: nil)])
    #expect(back[0].process == nil)
    #expect(!back[0].processIsConfirmed)
    #expect(ending(back, alive: []).map(\.state) == [.working])
}

// MARK: - The end of the process

@Test func aSessionEndsWithItsProcess() {
    let working = sessions(after: [event("Stop", from: agent, background: 2),
                                   event("PreToolUse", from: agent, call: "a")])
    #expect(working[0].openCalls == ["a"])
    #expect(working[0].backgroundTasks == 2)
    #expect(ending(working, alive: [agent]) == working)

    let ended = ending(working, alive: [])[0]
    #expect(ended.state == .done)
    #expect(ended.stateEnteredAt == t0.addingTimeInterval(60))
    #expect(ended.openCalls.isEmpty)
    #expect(ended.backgroundTasks == 0)
    #expect(ended.lastEventAt == t0)
    #expect(holds([ended]).isEmpty)
}

@Test func aNumberThatWasGivenToAnotherProcessIsNotTheAgent() {
    let working = sessions(after: [event("PreToolUse", from: agent), event("PreToolUse", from: agent)])
    #expect(ending(working, alive: [reused])[0].state == .done)
}

@Test func anUnconfirmedProcessEndsNothing() {
    let working = sessions(after: [event("PreToolUse", from: agent)])
    #expect(ending(working, alive: []) == working)
    let unnamed = sessions(after: [event("PreToolUse", from: nil), event("PreToolUse", from: nil)])
    #expect(ending(unnamed, alive: []) == unnamed)
}

@Test func aSessionThatIsOverKeepsTheTimeItEnded() {
    let done = sessions(after: [event("Stop", from: agent), event("SessionEnd", from: agent)])
    #expect(done[0].processIsConfirmed)
    #expect(ending(done, alive: []) == done)
}

@Test func aSessionThatWaitedOnAPersonStopsWaiting() {
    let waiting = sessions(after: [event("PreToolUse", from: agent), event("Stop", from: agent)])
    #expect(waiting[0].attentionSince == t0)
    #expect(ending(waiting, alive: [])[0].attentionSince == nil)
}
