// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import CoffeeBarPower
import Foundation
import Testing
@testable import CoffeeBarUI

@MainActor
private func lines(_ bench: WindowBench) -> [String] {
    bench.model.refresh()
    return bench.model.notices.map(\.line)
}

@MainActor
@Test func aHealthyMacHasNoWarning() {
    let bench = WindowBench()
    #expect(lines(bench).isEmpty)
    #expect(bench.model.pagesWithNotice.isEmpty)
}

@MainActor
@Test(arguments: [
    (HookHealthStatus.missing(["Stop"]), AgentSetUp(ownHooks: .some),
     "Some hooks for Claude Code are missing.", SettingsPage.byHand),
    (.missing(["Stop"]), AgentSetUp(), "coffee-bar found no hooks for Claude Code.", .agents),
    (.unreadable, AgentSetUp(), "coffee-bar found no hooks for Claude Code.", .agents),
    (.missing(["Stop"]), AgentSetUp(plugin: .off), "The plugin in Claude Code is switched off.", .agents),
    (.unreadable, AgentSetUp(plugin: .off), "The plugin in Claude Code is switched off.", .agents),
    (.missing(["Stop"]), AgentSetUp(plugin: .off, ownHooks: .some), "Some hooks for Claude Code are missing.", .byHand),
    (.unreadable, AgentSetUp(isBroken: true), "The settings of Claude Code cannot be read.", .byHand),
    (.strandedPlugin, AgentSetUp(plugin: .stranded), "The plugin in Claude Code does not find coffee-bar.", .agents),
])
func aWarningAboutAnAgentIsShortAndShowsThePageThatHelps(
    status: HookHealthStatus, setUp: AgentSetUp, line: String, page: SettingsPage) {
    let bench = WindowBench()
    bench.mac.hooks = [.claudeCode: status]
    bench.mac.agents = [.claudeCode: setUp]
    // `startMonitoring` and a refresh read them, as in the app.
    bench.model.refresh()
    #expect(bench.model.notices == [PanelNotice(id: "agent-claudeCode", line: line, page: page)])
    #expect(bench.model.pagesWithNotice == [page])
}

@MainActor
@Test func anAgentThatIsHeardHasNoWarning() throws {
    // Its hooks can stand in the settings of a project, which this app does not read. The
    // page says "Connected.", so a warning for as long as the app runs would be the opposite.
    let bench = WindowBench()
    bench.mac.hooks = [.claudeCode: .missing(["Stop"])]
    bench.mac.agents = [.claudeCode: AgentSetUp()]
    bench.model.refresh()
    #expect(bench.model.notices.map(\.line) == ["coffee-bar found no hooks for Claude Code."])
    bench.hear("SessionStart")
    bench.model.refresh()
    #expect(bench.model.notices == [])
    let row = try #require(bench.model.agentRows(folder: "/Applications", home: "/Users/x").first)
    #expect(row.tool == .claudeCode && row.mark == .connected)

    // Its own file has some of them, so what is missing is known.
    bench.mac.agents = [.claudeCode: AgentSetUp(ownHooks: .some)]
    bench.model.refresh()
    #expect(bench.model.notices.map(\.line) == ["Some hooks for Claude Code are missing."])
}

@MainActor
@Test func everyAgentHasItsOwnWarningAndOneThatIsNotUsedHasNone() {
    let bench = WindowBench()
    bench.mac.hooks = [.claudeCode: .missing(["Stop"]), .codex: .missing(["Stop"]), .cursor: .missing(["stop"])]
    bench.mac.agents = [.claudeCode: AgentSetUp(ownHooks: .some), .codex: AgentSetUp(ownHooks: .some),
                        .cursor: AgentSetUp(ownHooks: .some)]
    #expect(lines(bench) == ["Some hooks for Claude Code are missing.", "Some hooks for Codex are missing.",
                             "Some hooks for Cursor are missing."])
    bench.model.setAdvises(false, for: .codex)
    #expect(lines(bench) == ["Some hooks for Claude Code are missing.", "Some hooks for Cursor are missing."])
}

@MainActor
@Test func aWarningAboutTheHelperShowsThePageOfTheLid() {
    let bench = WindowBench()
    for (state, line) in [(PrivilegedHelperState.stale, "The installed probe is out of date."),
                          (.unverifiable, "The installed probe cannot be verified.")] {
        bench.mac.helper = state
        bench.model.refresh()
        #expect(bench.model.notices == [PanelNotice(id: "helper", line: line, page: .lidClosed)])
    }
}

@MainActor
@Test func aWarningThatNoPageRepeatsIsWhole() async {
    let bench = WindowBench()
    bench.mac.isListening = false
    bench.model.refresh()
    #expect(bench.model.notices == [
        PanelNotice(id: "listening",
                    line: "coffee-bar is not listening for agent events, so no agent session can reach it.", page: nil),
    ])
    bench.mac.isListening = true

    bench.mac.power = PowerReading(source: .battery, percent: 12)
    bench.model.refresh()
    bench.model.intent = .serve
    #expect(bench.model.notices == [
        PanelNotice(id: "refused", line: """
            At 12% \u{2014} coffee-bar does not hold at or below 15%. The hold you asked for was refused, so the \
            control is back on Auto.
            """, page: nil),
    ])
    #expect(bench.model.pagesWithNotice.isEmpty)
}

@MainActor
@Test func theFloorAloneIsInTheStatusAndNotSaidTwice() {
    let bench = WindowBench()
    bench.hear("UserPromptSubmit")
    bench.mac.power = PowerReading(source: .battery, percent: 12)
    #expect(lines(bench).isEmpty)
    #expect(bench.model.panelStatus.why == "Battery at its floor, 15%")
}

@MainActor
@Test func theEndOfALidHoldIsReportedInFull() async {
    let bench = WindowBench()
    await bench.arm(for: 3_600)
    #expect(bench.model.notices.isEmpty)
    bench.mac.sleepIsOff = false
    bench.pass(30)
    for _ in 0..<1_000 where bench.model.lidHoldEnded == nil { await Task.yield() }
    #expect(bench.model.notices == [
        PanelNotice(id: "lid", line: """
            Lid-closed mode has ended. It ends when its time is up, when the battery runs low or cannot be read, \
            when the Mac gets too hot, and when somebody turns sleep on again.
            """, page: nil),
    ])
}

@MainActor
@Test func aWarningAboutTheCountIsItsFirstSentenceAndTheRestIsOnItsPage() {
    let tokens = TokenBench(store: { $0.isElsewhere = true })
    let bench = WindowBench(tokens: tokens.tap)
    bench.model.refresh()
    #expect(tokens.tap.notices.contains {
        $0 == "Another copy of coffee-bar counts the tokens. This one counts none until that copy quits."
    })
    #expect(bench.model.notices == [
        PanelNotice(id: "tokens-0", line: "Another copy of coffee-bar counts the tokens.", page: .tokens),
    ])
    #expect(bench.model.pagesWithNotice == [.tokens])
}
