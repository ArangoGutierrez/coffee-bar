// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation
import Testing
@testable import CoffeeBarUI

@MainActor
private func rows(_ bench: WindowBench) -> [PanelSession] {
    bench.model.refresh()
    return bench.model.panelSessions
}

@MainActor
@Test func aWorkingSessionShowsHowLongItsTurnRuns() {
    let bench = WindowBench()
    #expect(rows(bench).isEmpty)
    bench.hear("UserPromptSubmit")
    #expect(rows(bench) == [
        PanelSession(id: "claudeCode:s", group: .working, name: "claude · coffee-bar", below: nil, right: "<1 min",
                     spoken: "claude · coffee-bar, working for less than a minute", hold: nil),
    ])
    bench.pass(12 * 60 + 59)
    #expect(bench.model.panelSessions.map(\.right) == ["12 min"])
    #expect(bench.model.panelSessions.map(\.spoken) == ["claude · coffee-bar, working for 12 minutes"])
}

@MainActor
@Test func aSessionAtAPromptSaysWhatItWaitsFor() {
    let bench = WindowBench()
    bench.ask()
    bench.pass(125)
    #expect(bench.model.panelSessions == [
        PanelSession(id: "claudeCode:s", group: .waiting, name: "claude · coffee-bar", below: "asks for permission",
                     right: "2 min", spoken: "claude · coffee-bar, asks for permission, for 2 minutes", hold: nil),
    ])
}

@MainActor
@Test func theClickThatOpensThePanelAnswersNoPrompt() {
    let bench = WindowBench()
    bench.ask()
    bench.pass(125)
    bench.mac.idle = 0
    bench.pass(1)
    #expect(bench.model.panelSessions == [
        PanelSession(id: "claudeCode:s", group: .waiting, name: "claude · coffee-bar",
                     below: "asked for permission, maybe answered", right: "2 min",
                     spoken: "claude · coffee-bar, asked for permission, maybe answered, for 2 minutes", hold: nil),
    ])
    #expect(bench.model.panelStatus.why == "An agent asked for your permission")
    let status = bench.model.ingestStatus(version: "test")
    #expect(status.waiting == 1)
    #expect(status.working == 0)
}

@MainActor
@Test func aTurnThatIsSilentForTooLongDoesNotCountAsWork() {
    // Named bug this catches: "No agent is working" above a row under Working.
    let bench = WindowBench()
    bench.hear("PreToolUse", from: .codex, #","tool_name":"Bash","tool_use_id":"x""#)
    bench.pass(StalePolicy.standard.unwatchedCallTimeout)
    #expect(bench.model.panelSessions.map(\.group) == [.working])
    #expect(bench.model.panelSessions.map(\.below) == ["silent for too long to keep the Mac awake"])
    #expect(bench.model.panelStatus
            == PanelStatus(headline: "The Mac may sleep", why: "An agent has been silent for too long"))
    #expect(bench.model.ingestStatus(version: "test").working == 0)

    // It is not the reason either where something else holds.
    bench.ask("c")
    #expect(bench.model.panelStatus.why == "An agent asked for your permission")
}

@MainActor
@Test func aFailedTurnWaitsAndAFinishedOneSaysWhenItEnded() {
    let bench = WindowBench()
    bench.hear("UserPromptSubmit", "a", in: "/Users/x/src/a")
    bench.hear("UserPromptSubmit", "b", in: "/Users/x/src/b")
    bench.hear("StopFailure", "a", in: "/Users/x/src/a")
    bench.hear("Stop", "b", in: "/Users/x/src/b")
    let ended = bench.time()
    bench.pass(2 * 3_600 + 5 * 60)
    #expect(bench.model.panelSessions == [
        PanelSession(id: "claudeCode:a", group: .waiting, name: "claude · a", below: "stopped by an error",
                     right: "2 h 5 min", spoken: "claude · a, stopped by an error, for 2 hours 5 minutes", hold: nil),
        PanelSession(id: "claudeCode:b", group: .done, name: "claude · b", below: nil, right: ended,
                     spoken: "claude · b, done at \(ended)", hold: nil),
    ])
}

@MainActor
@Test func aTurnThatTheUserEndedSaysSoAndOneFromYesterdayNamesItsDay() {
    let bench = WindowBench()
    bench.hear("UserPromptSubmit")
    bench.hear("Interrupt")
    #expect(rows(bench).map(\.below) == ["you stopped it"])
    #expect(bench.model.panelSessions.map(\.spoken) == ["claude · coffee-bar, you stopped it, done at \(bench.time())"])

    let ended = Date(timeIntervalSince1970: bench.mac.now)
    #expect(PanelSession.end(ended, now: ended.addingTimeInterval(60), zone: .gmt, locale: Locale(identifier: "en_GB"))
            == "14:00")
    #expect(PanelSession.end(ended, now: ended.addingTimeInterval(36_000), zone: .gmt,
                             locale: Locale(identifier: "en_GB")) == "28 Dec")
}

@MainActor
@Test func workLeftOverIsNamedAndAQuietHoldSaysUntilWhen() {
    // Named bug this catches: a line that belongs to one session under the row of
    // another, now that every row can have its own.
    let bench = WindowBench()
    bench.mac.power = .init(source: .ac, percent: 80)
    bench.hear("UserPromptSubmit", "a", in: "/Users/x/src/a")
    bench.hear("UserPromptSubmit", "b", in: "/Users/x/src/b")
    bench.hear("Stop", "b", in: "/Users/x/src/b",
               #","background_tasks":[{"type":"local_bash","status":"running"}]"#)
    let end = bench.time(in: 4 * 3_600)
    bench.pass(840)
    bench.hear("PostToolUse", "a", in: "/Users/x/src/a", #","tool_name":"Read","tool_use_id":"r""#)
    #expect(rows(bench).map(\.hold) == [nil, nil])
    #expect(bench.model.panelSessions.map(\.below) == [nil, "in the background"])
    bench.pass(61)
    #expect(bench.model.panelSessions.map(\.hold) == [nil, "background work, held until \(end)"])
    // Off holds nothing, so a time until which it holds would be false.
    bench.model.intent = .stop
    #expect(rows(bench).map(\.hold) == [nil, nil])
}

@MainActor
@Test func twoSessionsInOneRepositoryStayApart() {
    let bench = WindowBench()
    bench.hear("UserPromptSubmit", "aaaa-1")
    bench.hear("UserPromptSubmit", "bbbb-2")
    bench.hear("Stop", "bbbb-2")
    // One works and one is done: the names are chosen over all groups together.
    let names = rows(bench).map(\.name)
    #expect(Set(names).count == 2, "\(names)")
    #expect(names.allSatisfy { $0.hasPrefix("claude · coffee-bar (") })
}

@Test func eachGroupHasItsHeading() {
    #expect(SessionRow.Group.allCases.map(\.title) == ["Waiting on you", "Working", "Done"])
    #expect(PanelSession.none == "No agent session is open.")
}

@Test(arguments: [(0, "<1 min", "less than a minute"), (59, "<1 min", "less than a minute"),
                  (60, "1 min", "1 minute"), (3_599, "59 min", "59 minutes"), (3_600, "1 h", "1 hour"),
                  (7_500, "2 h 5 min", "2 hours 5 minutes"), (90_000, "25 h", "25 hours")])
func aLengthOfTimeIsShortToReadAndWholeToHear(seconds: Int, short: String, spoken: String) {
    #expect(LengthOfTime.short(seconds) == short)
    #expect(LengthOfTime.spoken(seconds) == spoken)
}

@Test func aNameBreaksAtItsSpacesAndNotInsideAFolder() {
    // Named bug this catches: "claude · coffee-bar [release-" on one line and "v040]" on the next.
    let row = PanelSession(id: "a", group: .working, name: "claude · coffee-bar [release-v040] (87ed91c1)",
                           below: nil, right: "", spoken: "", hold: nil)
    #expect(row.drawnName == "claude · coffee\u{2011}bar [release\u{2011}v040] (87ed91c1)")
}
