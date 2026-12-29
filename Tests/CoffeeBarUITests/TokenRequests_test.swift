// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import CoffeeBarPower
import Foundation
import Testing
@testable import CoffeeBarUI

// What the token counter does with the requests that a plugin reports, which
// come with the hook events and not through a receiver.

private func request(_ id: String? = nil, session: String = recordedSession, in folder: String? = nil,
                     input: Int = 100, source: String = "main") -> HookEvent {
    HookEvent(hookEventName: "PostModelRequest", sessionID: session, cwd: folder,
              usage: RequestUsage(id: id, model: "m", source: source, counts: [.input: input, .cacheRead: 900]))
}

@MainActor
@Test func theFirstRequestStartsTheCounting() {
    let bench = TokenBench(wiring: .notWired)
    #expect(bench.store.claims == 0)
    #expect(bench.tap.foot == nil)
    bench.tap.hear(request(), from: .claudeCode)
    #expect(bench.today.tokens == [.claudeCode: 1_000])
    #expect(bench.today.cacheReadShare == 0.9)
    #expect(bench.tap.isCounting)
    #expect(bench.tap.foot == "1.0 K tokens today")
    #expect(bench.tap.lastCounted == [.claudeCode: bench.now])
    #expect(bench.claude.starts == 0, "a hook needs no receiver")
    bench.tick()
    #expect(bench.store.file?.rows.map(\.tokens) == [900, 100])
    #expect(bench.store.file?.rows.map(\.source) == ["main", "main"])
}

@MainActor
@Test func aRequestCountsForTheRepositoryOfItsSession() {
    let bench = TokenBench(wiring: .notWired)
    bench.sessions = [bench.session(in: "/Users/x/src/coffee-bar", tool: .codex)]
    bench.tick()
    // The agent changed the directory for one command.
    bench.tap.hear(request(in: "/tmp"), from: .codex)
    #expect(bench.today.repositories.map(\.name) == ["coffee-bar"])
    // This one started before coffee-bar did, so only its events say where it is.
    bench.tap.hear(request(session: "older", in: "/Users/x/src/other/Sources"), from: .codex)
    bench.tap.hear(request(session: "nowhere"), from: .codex)
    #expect(Set(bench.today.repositories.map(\.name)) == ["coffee-bar", "Sources", nil])
    #expect(bench.today.tokens == [.codex: 3_000])
}

// MARK: - Claude Code, from two sides

/// The request that `claude.bin` is about, as the plugin reports it.
private func recorded(session: String = recordedSession, model: String = "claude-haiku-5-5") -> HookEvent {
    HookEvent(hookEventName: "PostModelRequest", sessionID: session, usage: RequestUsage(
        id: nil, model: model, source: "main",
        counts: [.input: 2, .output: 4, .cacheRead: 28_434, .cacheWrite: 5_507]))
}

/// `claude.bin` with another session in it.
private func telemetry(session: String = recordedSession) throws -> Data {
    #expect(session.utf8.count == recordedSession.utf8.count)
    var message = try tokenFixture("claude.bin")
    while let place = message.range(of: Data(recordedSession.utf8)), session != recordedSession {
        message.replaceSubrange(place, with: Data(session.utf8))
    }
    return message
}

private let otherSession = "99999999-2222-3333-4444-555555555555"

@MainActor
@Test(arguments: [true, false])
func aRequestThatThePluginAndTheTelemetryReportCountsOnce(pluginFirst: Bool) throws {
    let bench = TokenBench()
    // The two need not spell the model in the same way.
    let hook = { bench.tap.hear(recorded(model: "claude-haiku-5-5[1m]"), from: .claudeCode) }
    if pluginFirst { hook() }
    bench.claude.send(try telemetry())
    if !pluginFirst { hook() }
    #expect(bench.today.total == claudeTotal)
    // And the next one, which comes in the same order.
    if pluginFirst { hook() }
    bench.claude.send(try telemetry())
    if !pluginFirst { hook() }
    #expect(bench.today.total == 2 * claudeTotal)
}

@MainActor
@Test func theTelemetryAddsWhatThePluginDidNotSee() throws {
    let bench = TokenBench()
    bench.tap.hear(HookEvent(hookEventName: "PostModelRequest", sessionID: recordedSession, usage: RequestUsage(
        id: nil, model: "m", source: "main", counts: [.input: 2, .output: 1, .cacheRead: 20_000])), from: .claudeCode)
    #expect(bench.today.total == 20_003)
    bench.claude.send(try telemetry())
    #expect(bench.today.total == claudeTotal)
}

@MainActor
@Test func aSessionThatWasOpenWhenTheLinesWerePastedIsStillCounted() throws {
    // Named bug this catches: such a session reads the lines never, so its telemetry
    // does not come, and the plugin was not believed any more.
    let bench = TokenBench(wiring: .notWired)
    bench.tap.hear(recorded(), from: .claudeCode)
    bench.wiring = .wired
    bench.tap.readSettings()
    bench.tap.hear(recorded(), from: .claudeCode)
    #expect(bench.today.total == 2 * claudeTotal)
    // The next session has both.
    bench.tap.hear(recorded(session: otherSession), from: .claudeCode)
    bench.claude.send(try telemetry(session: otherSession))
    #expect(bench.today.total == 3 * claudeTotal)
    // The lines are gone again, and nothing that was said is forgotten.
    bench.wiring = .notWired
    bench.tap.readSettings()
    bench.tap.hear(recorded(session: otherSession), from: .claudeCode)
    #expect(bench.today.total == 4 * claudeTotal)
}

@MainActor
@Test func twoSessionsAtOnceAreNotTakenForOne() throws {
    let bench = TokenBench()
    bench.tap.hear(recorded(), from: .claudeCode)
    bench.claude.send(try telemetry(session: otherSession))
    #expect(bench.today.total == 2 * claudeTotal)
    bench.tap.hear(recorded(session: otherSession), from: .claudeCode)
    bench.claude.send(try telemetry())
    #expect(bench.today.total == 2 * claudeTotal)
}

@MainActor
@Test func aRequestBeforeMidnightIsNotCountedAgainAfterIt() throws {
    let bench = TokenBench()
    bench.tick(after: 12 * 3_600 - 1)
    bench.tap.hear(recorded(), from: .claudeCode)
    bench.tick(after: 60)
    bench.claude.send(try telemetry())
    #expect(bench.today.total == 0)
    #expect(bench.tap.summary(of: .week).total == claudeTotal)
}

@MainActor
@Test func codexIsCountedByItsHookAlone() throws {
    let bench = TokenBench()
    bench.claude.send(try telemetry())
    for _ in 0..<2 { bench.tap.hear(request(), from: .codex) }
    #expect(bench.today.tokens == [.claudeCode: claudeTotal, .codex: 2_000])
}

@MainActor
@Test func theGapIsNamedOnlyWhereThereIsOne() throws {
    let bench = TokenBench(wiring: .notWired)
    #expect(!bench.tap.missesOwnRequests, "nothing is counted yet")
    bench.tap.readSettings(reporters: [.codex])
    #expect(!bench.tap.missesOwnRequests, "Codex reports all of its requests")
    bench.tap.readSettings(reporters: [.claudeCode])
    #expect(bench.tap.missesOwnRequests)
    bench.wiring = .wired
    bench.tap.readSettings()
    #expect(!bench.tap.missesOwnRequests, "the telemetry has them")
    // A session that was open before the lines were pasted sends none.
    bench.tap.hear(request(), from: .claudeCode)
    #expect(bench.tap.missesOwnRequests)
    bench.claude.open()
    bench.claude.send(try telemetry())
    #expect(!bench.tap.missesOwnRequests)
    bench.wiring = .notWired
    bench.tap.setOn(false)
    bench.tap.readSettings()
    #expect(!bench.tap.missesOwnRequests)
}

@MainActor
@Test func aRequestReportedTwiceIsCountedOnce() {
    // The plugin and pasted hooks may both be there.
    let bench = TokenBench(wiring: .notWired)
    for _ in 0..<2 { bench.tap.hear(request("r1"), from: .codex) }
    #expect(bench.today.total == 1_000)
    bench.tap.hear(request("r2"), from: .codex)
    #expect(bench.today.total == 2_000)
    for _ in 0..<2 { bench.tap.hear(request(nil), from: .codex) }
    #expect(bench.today.total == 4_000, "without an id nothing says that they are the same")
    // Many sessions at once may come between the two reports, and a month of
    // them must not fill the memory.
    for number in 0..<300 { bench.tap.hear(request("n\(number)"), from: .codex) }
    bench.tap.hear(request("n60"), from: .codex)
    #expect(bench.today.total == 304_000)
    bench.tap.hear(request("r1"), from: .codex)
    #expect(bench.today.total == 305_000)
}

@MainActor
@Test func whatThePluginCountedIsStillKnownAfterTheSettingsAreRead() {
    // Named bug this catches: "Last count at 15:12" that goes away with the next
    // look at the settings, because no telemetry line is in them.
    let bench = TokenBench(wiring: .notWired)
    bench.tap.hear(request(), from: .claudeCode)
    bench.tap.readSettings()
    #expect(bench.tap.lastCounted == [.claudeCode: bench.now])
    #expect(bench.tap.isCounting)
}

@MainActor
@Test func nothingIsCountedWhileTheSwitchIsOff() throws {
    let bench = TokenBench()
    #expect(bench.tap.isOn, "it is on until somebody turns it off")
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tap.setOn(false)
    #expect(!bench.tap.isOn && !bench.tap.isCounting)
    #expect(!bench.claude.isRunning)
    bench.tap.hear(request(), from: .codex)
    #expect(bench.today.total == claudeTotal, "what was counted stays, and nothing is added")
    #expect(bench.tap.foot != nil)

    // It is remembered, and a copy of the app that starts now asks for nothing.
    let next = TokenBench(settings: bench.settings)
    #expect(!next.tap.isOn)
    next.tap.hear(request(), from: .codex)
    #expect(next.store.claims == 0 && next.claude.starts == 0)
    #expect(next.tap.foot == nil)

    next.tap.setOn(true)
    #expect(next.claude.isRunning)
    next.tap.hear(request(), from: .codex)
    #expect(next.today.total == 1_000)
}

@MainActor
@Test func anInstalledPluginIsEnoughToWait() {
    // After a restart the panel must not say that nothing is being counted, only
    // because no request has come yet.
    let bench = TokenBench(wiring: .notWired)
    bench.tap.readSettings(reporters: [.codex])
    #expect(bench.tap.isCounting)
    #expect(bench.tap.isCounted(.codex) && !bench.tap.isCounted(.claudeCode))
    // Settings reads the settings again and knows nothing of plugins.
    bench.tap.readSettings()
    #expect(bench.tap.isCounted(.codex))
    bench.tap.readSettings(reporters: [])
    #expect(!bench.tap.isCounting)
    // Its hooks may be wired by hand, and then the first request says so.
    bench.tap.hear(request(), from: .claudeCode)
    #expect(bench.tap.isCounted(.claudeCode))
    #expect(TokenBench().tap.isCounted(.claudeCode), "the telemetry lines are in place")
}

@MainActor
@Test func aSecondCopyOfTheAppCountsNoRequest() {
    let bench = TokenBench(wiring: .notWired) { $0.isElsewhere = true }
    bench.tap.hear(request(), from: .codex)
    #expect(bench.today.total == 0)
    #expect(bench.tap.lastCounted == [:])
    #expect(bench.tap.notices == [TokenText.anotherCopyCounts])
}

// MARK: - What is wrong with a plugin

private func event(_ name: String, session: String = recordedSession) -> HookEvent {
    HookEvent(hookEventName: name, sessionID: session)
}

@MainActor
private func count(_ bench: TokenBench, _ tool: AgentTool) -> AgentState.Count {
    // Without the locale the clock is that of whoever runs the test, with "PM" on many a Mac.
    bench.tap.state(of: tool, now: bench.now, zone: TimeZone(identifier: "GMT")!, locale: Locale(identifier: "en_GB"))
}

@MainActor
@Test func aCostInAnotherShapeIsSaidAsForTheTelemetry() throws {
    let bench = TokenBench(wiring: .notWired)
    bench.tap.readSettings(reporters: [.codex])
    bench.tap.hear(HookEvent(hookEventName: "PostModelRequest", sessionID: "s", usageIsMisread: true), from: .codex)
    #expect(bench.tap.notices == [TokenText.notUnderstood(.codex)])
    #expect(bench.today.total == 0)
    // What can be read of it counts.
    let half = RequestUsage(id: nil, model: "m", source: "main", counts: [.input: 5])
    bench.tap.hear(HookEvent(hookEventName: "PostModelRequest", sessionID: "s", usage: half, usageIsMisread: true),
                   from: .codex)
    #expect(bench.tap.notices == [TokenText.notUnderstood(.codex)])
    #expect(bench.today.total == 5)
    // The next one is read, and that is all that was wrong.
    bench.tap.hear(request(), from: .codex)
    #expect(bench.tap.notices == [])
}

@MainActor
@Test func whatTheTelemetryBringsDoesNotHideAPluginThatCannotBeRead() throws {
    let bench = TokenBench()
    bench.tap.hear(HookEvent(hookEventName: "PostModelRequest", sessionID: "s", usageIsMisread: true), from: .claudeCode)
    bench.claude.send(try telemetry())
    #expect(bench.tap.notices == [TokenText.notUnderstood(.claudeCode)])
}

@MainActor
@Test func aTurnWithoutACountIsNoticed() {
    let bench = TokenBench(wiring: .notWired)
    bench.tap.readSettings(reporters: [.claudeCode, .codex])
    func turn(_ tool: AgentTool, counted: Bool) {
        bench.tap.hear(event("UserPromptSubmit"), from: tool)
        if counted { bench.tap.hear(request(), from: tool) }
        bench.tap.hear(event("Stop"), from: tool)
    }
    #expect(count(bench, .codex) == .none(since: .launch))
    turn(.codex, counted: false)
    #expect(count(bench, .codex) == .missedATurn)
    #expect(count(bench, .claudeCode) == .none(since: .launch), "that was the turn of another agent")
    turn(.codex, counted: true)
    #expect(count(bench, .codex) == .last("at 12:00"))
    turn(.codex, counted: false)
    #expect(count(bench, .codex) == .missedATurn, "an update may have broken what worked before")
    // A cost that cannot be read has words of its own.
    bench.tap.hear(HookEvent(hookEventName: "PostModelRequest", sessionID: "s", usageIsMisread: true), from: .codex)
    #expect(count(bench, .codex) == .last("at 12:00"))
}

@MainActor
@Test func aTurnThatWasNotSeenWholeSaysNothing() {
    let bench = TokenBench(wiring: .notWired)
    bench.tap.readSettings(reporters: [.claudeCode])
    // The app started in the middle of it, and the requests came before.
    bench.tap.hear(event("Stop"), from: .claudeCode)
    #expect(count(bench, .claudeCode) == .none(since: .launch))
    // One that failed never reached the model.
    bench.tap.hear(event("UserPromptSubmit"), from: .claudeCode)
    bench.tap.hear(event("StopFailure"), from: .claudeCode)
    bench.tap.hear(event("Stop", session: otherSession), from: .claudeCode)
    #expect(count(bench, .claudeCode) == .none(since: .launch))
    // Nor is it known what a turn cost that began with the switch off.
    let paused = TokenBench(wiring: .notWired)
    paused.tap.readSettings(reporters: [.claudeCode])
    paused.tap.hear(event("UserPromptSubmit"), from: .claudeCode)
    paused.tap.setOn(false)
    paused.tap.setOn(true)
    paused.tap.hear(event("Stop"), from: .claudeCode)
    #expect(count(paused, .claudeCode) == .none(since: .launch))
}

@MainActor
@Test func onlyWhoeverShouldReportCanMissATurn() {
    // Hooks that were pasted have no event for a request, and the telemetry comes a
    // minute later.
    for (wiring, reporters) in [(TapWiring.notWired, Set<AgentTool>()), (.wired, [.claudeCode])] {
        let bench = TokenBench(wiring: wiring)
        bench.tap.readSettings(reporters: reporters)
        bench.tap.hear(event("UserPromptSubmit"), from: .claudeCode)
        bench.tap.hear(event("Stop"), from: .claudeCode)
        #expect(count(bench, .claudeCode) != .missedATurn, "\(wiring)")
    }
}

@MainActor
@Test func whatASetUpBroughtIsNotSaidOfTheNextOne() {
    let bench = TokenBench(wiring: .notWired)
    bench.tap.readSettings(reporters: [.codex])
    bench.tap.hear(request(), from: .codex)
    #expect(count(bench, .codex) == .last("at 12:00"))
    #expect(bench.tap.hasCounts(of: .codex) && !bench.tap.hasCounts(of: .claudeCode))
    bench.tap.forget(.codex)
    #expect(count(bench, .codex) == .none(since: .setUp))
    #expect(bench.today.total == 1_000 && bench.tap.hasCounts(of: .codex), "the counts stay")
    // The plugin is gone, and a request that came once does not say otherwise.
    bench.tap.forget(.codex)
    bench.tap.readSettings(reporters: [])
    #expect(count(bench, .codex) == .notReported && !bench.tap.isCounting)
}

@MainActor
@Test func theTelemetryAndThePluginAreForgottenEachByItself() throws {
    let bench = TokenBench()
    bench.claude.send(try telemetry())
    bench.now += 60
    bench.tap.hear(request(), from: .claudeCode)
    #expect(bench.tap.lastTelemetry == bench.now - 60)
    #expect(bench.tap.lastCounted == [.claudeCode: bench.now])
    bench.tap.forget(.claudeCode)
    #expect(bench.tap.lastCounted == [.claudeCode: bench.now - 60])
    bench.wiring = .notWired
    bench.tap.readSettings()
    #expect(bench.tap.lastTelemetry == nil && bench.tap.lastCounted == [:])
}

@MainActor
@Test func anAgentWithoutARowIsNotCounted() {
    // Named bug this catches: tokens in the total of the panel that no line under it has.
    let bench = TokenBench(wiring: .notWired)
    for tool in [AgentTool.activityBridge, .cursor] { bench.tap.hear(request(), from: tool) }
    #expect(bench.today.total == 0 && bench.store.claims == 0)
}
