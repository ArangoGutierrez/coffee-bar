// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import CoffeeBarCore
import CoffeeBarPower
import Foundation
import SwiftUI
import Testing
@testable import CoffeeBarUI

// MARK: - What the foot says

@Test func theBatteryIsANumberAndASymbolWithTheRestInWords() {
    func battery(_ source: PowerSource, _ percent: Int?) -> PanelBattery {
        PanelBattery(PowerReading(source: source, percent: percent))
    }
    #expect(battery(.battery, 61) == PanelBattery(text: "61%", symbol: "battery.50", spoken: "61% · battery"))
    #expect(battery(.ac, 61) == PanelBattery(text: "61%", symbol: "battery.100.bolt", spoken: "61% · AC power"))
    #expect(battery(.ac, nil)
            == PanelBattery(text: "AC power", symbol: "powerplug", spoken: "no battery · AC power"))
    // The number is what somebody looks for here, so its absence is said in words.
    #expect(battery(.unknown, nil) == PanelBattery(text: "Battery unknown", symbol: "questionmark.circle",
                                                   spoken: "The battery cannot be read"))
    #expect(battery(.battery, nil).text == "Battery unknown" && battery(.unknown, 80).text == "Battery unknown")
    let steps: KeyValuePairs = [100: "battery.100", 88: "battery.100", 87: "battery.75", 63: "battery.75",
                                62: "battery.50", 38: "battery.50", 37: "battery.25", 13: "battery.25",
                                12: "battery.0", 0: "battery.0"]
    for (percent, symbol) in steps { #expect(battery(.battery, percent).symbol == symbol, "\(percent)") }
    for symbol in Set(steps.map(\.value)).union(["battery.100.bolt", "powerplug", "questionmark.circle"]) {
        #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(symbol)")
    }
}

@MainActor
@Test func theTimedHoldNamesItsLength() {
    let bench = WindowBench()
    #expect(ServingModel.startManualHoldLabel == "Keep awake for 30 minutes")
    bench.model.startManualHold()
    #expect(bench.model.endManualHoldLabel == "End (30 min)")
    bench.pass(8 * 60 + 1)
    #expect(bench.model.endManualHoldLabel == "End (22 min)")
    bench.model.endManualHold()
    #expect(bench.model.endManualHoldLabel == nil)
}

@MainActor
@Test func aNewerVersionIsOneLineInThePanel() {
    let settings = TokenMemorySettings()
    let bench = WindowBench(settings: settings)
    #expect(bench.model.newerVersionLine == nil)
    settings.setStringArray(["updateAvailable", "0.5.0"], forKey: SettingsKey.lastUpdateVerdict)
    #expect(WindowBench(settings: settings).model.newerVersionLine == "coffee-bar 0.5.0 is published.")
}

@Test func theSymbolsOfTheFootAreLargerThanTheWordsBesideThem() {
    let words = NSFont.preferredFont(forTextStyle: .caption1).pointSize
    #expect((1.10...1.15).contains(FootSymbol.size / words))
}

// MARK: - The size

@MainActor
@Suite(.serialized) struct PanelDrawingTests {
    /// What a day looks like, and what a bad one does.
    enum Day: String, CaseIterable { case atWork, quiet, problems, crowded, worktrees, fiveNamesOfTwoLines }

    private func bench(_ day: Day) async -> WindowBench {
        let bench = await (day == .atWork ? Situation.signedWithAHold : .allConnected).bench()
        if day != .quiet {
            bench.model.tokens?.hear(HookEvent(
                hookEventName: "PostModelRequest", sessionID: "a",
                usage: RequestUsage(id: "r", model: "m", source: "main", counts: [.input: 123_456_789])), from: .claudeCode)
        }
        switch day {
        case .quiet:
            break
        case .atWork:
            bench.ask("a", in: "/Users/x/src/website")
            bench.pass(240)
            bench.hear("UserPromptSubmit", "b", in: "/Users/x/src/api-server")
            bench.hear("UserPromptSubmit", "c", in: "/Users/x/src/notes", from: .codex)
            bench.hear("UserPromptSubmit", "d", in: "/Users/x/src/api-server", from: .codex)
            bench.pass(120)
            bench.hear("Stop", "d", in: "/Users/x/src/api-server", from: .codex)
            // As it is while somebody looks: the click that opened the panel was input.
            bench.mac.idle = 0
        case .problems:
            bench.mac.hooks = [.claudeCode: .missing(["Stop"]), .codex: .strandedPlugin]
            bench.mac.agents = [.claudeCode: AgentSetUp(ownHooks: .some), .codex: AgentSetUp(plugin: .stranded)]
            bench.mac.isListening = false
            // The longest foot there is: "Battery unknown" and "not counting".
            bench.mac.power = PowerReading(source: .unknown, percent: nil)
            bench.model.tokens?.setOn(false)
        case .worktrees:
            // Three agents in one worktree, so each name ends with a part of its session id.
            let folder = "/Users/x/src/coffee-bar/.worktrees/release-v040"
            for id in ["87ed91c1", "c58f8e54", "186e0561"] {
                bench.hear("UserPromptSubmit", id, in: folder + "/" + id)
            }
            bench.ask("87ed91c1", in: folder + "/87ed91c1")
            bench.hear("Stop", "186e0561", in: folder + "/186e0561")
            bench.mac.idle = 0
        case .fiveNamesOfTwoLines:
            // A morning of 29 December 2026: two at a prompt, two at work and one done.
            let folder = "/Users/x/src/coffee-bar/.worktrees/release-v040"
            for id in ["87ed91c1", "c58f8e54", "186e0561", "497cd406", "7d3fd2b6"] {
                bench.hear("UserPromptSubmit", id, in: folder + "/" + id)
            }
            for id in ["497cd406", "7d3fd2b6"] { bench.ask(id, in: folder + "/" + id) }
            bench.hear("Stop", "186e0561", in: folder + "/186e0561")
            bench.mac.idle = 0
        case .crowded:
            for index in 0..<14 {
                bench.hear("UserPromptSubmit", "s\(index)", in: "/Users/x/src/project-\(index)")
                if index > 9 { bench.hear("Stop", "s\(index)", in: "/Users/x/src/project-\(index)") }
            }
        }
        bench.model.refresh()
        return bench
    }

    @Test(arguments: Day.allCases)
    func thePanelStaysOnTheScreen(day: Day) async throws {
        // Named bug this catches: the list of sessions pushing the foot out of a screen, where
        // nobody can reach Settings or Quit any more. It has happened with twelve sessions.
        let bench = await bench(day)
        let drawing = try await Drawing(PanelView(model: bench.model), width: PanelView.width)
        #expect(drawing.height > 150)
        #expect(drawing.height < 640, "a 13-inch screen has 800 points under the menu bar")
        if day == .crowded {
            let list = try #require(drawing.scroll)
            #expect(bench.model.panelSessions.count == 14)
            #expect(list.content > list.visible, "all of them are drawn, and the rest is to scroll to")
            #expect(list.visible > 180, "about six rows are in sight")
        }
        if day == .fiveNamesOfTwoLines {
            // Named bug this catches: the heading "Waiting on you" cut off at the top of a list
            // of five, because a name took two lines and the list had the height of six short ones.
            let list = try #require(drawing.scroll)
            #expect(bench.model.panelSessions.count == 5)
            #expect(list.content <= list.visible, "nobody has to scroll to who waits")
        }
        try drawing.close(savingAs: "panel-\(day)")
    }

    @Test func aNameTooLongForItsLineGetsASecondOne() async throws {
        // Named bug this catches: three agents in one worktree, each drawn as
        // "claude · coffee…40] (87ed91c1)", with the project and the worktree cut out.
        func height(_ name: String) async throws -> CGFloat {
            let row = PanelSession(id: name, group: .working, name: name, below: nil, right: "<1 min",
                                   spoken: name, hold: nil)
            let width = PanelView.width - 28
            let drawing = try await Drawing(SessionListView(sessions: [row]).frame(width: width), width: width)
            defer { drawing.window.close() }
            return drawing.height
        }
        let short = try await height("claude · coffee-bar")
        #expect(try await height("claude · coffee-bar [release-v040] (87ed91c1)") >= short + 12)
        // And a name that somebody made endless does not push the others out.
        let two = try await height("claude · coffee-bar [release-v040] (87ed91c1)")
        #expect(try await height("claude · " + String(repeating: "worktree ", count: 40)) == two)
    }

    @Test(arguments: Situation.allCases)
    func theFirstRunFitsWithoutScrolling(situation: Situation) async throws {
        let bench = await situation.bench()
        let drawing = try await Drawing(QuickStartView(model: bench.model), width: QuickStartView.size.width,
                                        height: QuickStartView.size.height)
        let scroll = try #require(drawing.scroll)
        #expect(scroll.content > 150)
        #expect(scroll.content <= scroll.visible)
        try drawing.close(savingAs: "first-\(situation)")
    }
}
