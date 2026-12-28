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
    #expect(!bench.tap.isShown)
    bench.tap.count(request(), from: .claudeCode)
    #expect(bench.today.tokens == [.claudeCode: 1_000])
    #expect(bench.today.cacheReadShare == 0.9)
    #expect(bench.tap.isCounting)
    #expect(bench.tap.isShown)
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
    bench.tap.count(request(in: "/tmp"), from: .codex)
    #expect(bench.today.repositories.map(\.name) == ["coffee-bar"])
    // This one started before coffee-bar did, so only its events say where it is.
    bench.tap.count(request(session: "older", in: "/Users/x/src/other/Sources"), from: .codex)
    bench.tap.count(request(session: "nowhere"), from: .codex)
    #expect(Set(bench.today.repositories.map(\.name)) == ["coffee-bar", "Sources", nil])
    #expect(bench.today.tokens == [.codex: 3_000])
}

@MainActor
@Test func claudeCodeIsNotCountedTwiceBesideItsTelemetry() throws {
    let bench = TokenBench()
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tap.count(request(), from: .claudeCode)
    #expect(bench.today.total == claudeTotal, "the telemetry has this request already")
    // Half way through a save the sessions still send here.
    bench.wiring = .ownUnreadable
    bench.tap.readSettings()
    bench.tap.count(request(), from: .claudeCode)
    #expect(bench.today.total == claudeTotal)
    // Codex is counted by its own hook all the same.
    bench.tap.count(request(), from: .codex)
    #expect(bench.today.tokens == [.claudeCode: claudeTotal, .codex: 1_000])
    // The lines are gone.
    bench.wiring = .notWired
    bench.tap.readSettings()
    bench.tap.count(request(), from: .claudeCode)
    #expect(bench.today.tokens[.claudeCode] == claudeTotal + 1_000)
}

@MainActor
@Test func theGapIsNamedOnlyWhereThereIsOne() {
    let bench = TokenBench(wiring: .notWired)
    #expect(!bench.tap.missesOwnRequests, "nothing is counted yet")
    bench.tap.readSettings(reporters: [.codex])
    #expect(!bench.tap.missesOwnRequests, "Codex reports all of its requests")
    bench.tap.readSettings(reporters: [.claudeCode])
    #expect(bench.tap.missesOwnRequests)
    bench.wiring = .wired
    bench.tap.readSettings()
    #expect(!bench.tap.missesOwnRequests, "the telemetry has them")
    bench.wiring = .notWired
    bench.tap.setOn(false)
    bench.tap.readSettings()
    #expect(!bench.tap.missesOwnRequests)
}

@MainActor
@Test func aRequestReportedTwiceIsCountedOnce() {
    // The plugin and pasted hooks may both be there.
    let bench = TokenBench(wiring: .notWired)
    for _ in 0..<2 { bench.tap.count(request("r1"), from: .codex) }
    #expect(bench.today.total == 1_000)
    bench.tap.count(request("r2"), from: .codex)
    #expect(bench.today.total == 2_000)
    for _ in 0..<2 { bench.tap.count(request(nil), from: .codex) }
    #expect(bench.today.total == 4_000, "without an id nothing says that they are the same")
    // Many sessions at once may come between the two reports, and a month of
    // them must not fill the memory.
    for number in 0..<300 { bench.tap.count(request("n\(number)"), from: .codex) }
    bench.tap.count(request("n60"), from: .codex)
    #expect(bench.today.total == 304_000)
    bench.tap.count(request("r1"), from: .codex)
    #expect(bench.today.total == 305_000)
}

@MainActor
@Test func whatThePluginCountedIsStillKnownAfterTheSettingsAreRead() {
    // Named bug this catches: "Last count at 15:12" that goes away with the next
    // look at the settings, because no telemetry line is in them.
    let bench = TokenBench(wiring: .notWired)
    bench.tap.count(request(), from: .claudeCode)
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
    bench.tap.count(request(), from: .codex)
    #expect(bench.today.total == claudeTotal, "what was counted stays, and nothing is added")
    #expect(bench.tap.isShown)

    // It is remembered, and a copy of the app that starts now asks for nothing.
    let next = TokenBench(settings: bench.settings)
    #expect(!next.tap.isOn)
    next.tap.count(request(), from: .codex)
    #expect(next.store.claims == 0 && next.claude.starts == 0)
    #expect(!next.tap.isShown)

    next.tap.setOn(true)
    #expect(next.claude.isRunning)
    next.tap.count(request(), from: .codex)
    #expect(next.today.total == 1_000)
}

@MainActor
@Test func anInstalledPluginIsEnoughToWait() {
    // After a restart the panel must not say that nothing is being counted, only
    // because no request has come yet.
    let bench = TokenBench(wiring: .notWired)
    bench.tap.readSettings(reporters: [.codex])
    #expect(bench.tap.isCounting && bench.tap.isShown)
    #expect(bench.tap.isCounted(.codex) && !bench.tap.isCounted(.claudeCode))
    // Preferences reads the settings again and knows nothing of plugins.
    bench.tap.readSettings()
    #expect(bench.tap.isCounted(.codex))
    bench.tap.readSettings(reporters: [])
    #expect(!bench.tap.isCounting)
    // Its hooks may be wired by hand, and then the first request says so.
    bench.tap.count(request(), from: .claudeCode)
    #expect(bench.tap.isCounted(.claudeCode))
    #expect(TokenBench().tap.isCounted(.claudeCode), "the telemetry lines are in place")
}

@MainActor
@Test func aSecondCopyOfTheAppCountsNoRequest() {
    let bench = TokenBench(wiring: .notWired) { $0.isElsewhere = true }
    bench.tap.count(request(), from: .codex)
    #expect(bench.today.total == 0)
    #expect(bench.tap.lastCounted == [:])
    #expect(bench.tap.notices == [TokenText.anotherCopyCounts])
}
