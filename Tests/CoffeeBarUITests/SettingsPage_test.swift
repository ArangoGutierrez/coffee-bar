// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import CoffeeBarCore
import CoffeeBarPower
import Foundation
import Testing
@testable import CoffeeBarUI

@Test func theSidebarHasSixPagesInThreeGroups() {
    #expect(SettingsPage.sidebar.map { $0.map(\.title) }
            == [["General", "Agents"], ["Power", "Lid closed", "Make room"], ["Tokens"]])
    // The seventh is behind Agents, and the sidebar shows it there.
    #expect(Set(SettingsPage.allCases).subtracting(SettingsPage.sidebar.joined()) == [.byHand])
    #expect(SettingsPage.byHand.inSidebar == .agents)
    #expect(SettingsPage.byHand.title == "Set up by hand")
    for page in SettingsPage.sidebar.joined() { #expect(page.inSidebar == page) }
}

@Test func everyPageHasASymbolThatThisMacCanDraw() {
    for page in SettingsPage.allCases {
        #expect(NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil) != nil, "\(page.symbol)")
    }
}

@MainActor
@Test func theWindowOpensOnGeneralAndStaysWhereItWas() {
    let bench = WindowBench()
    #expect(bench.model.settingsPage == .general)
    bench.model.settingsPage = .tokens
    bench.model.refresh()
    #expect(bench.model.settingsPage == .tokens)
}

// MARK: - A version that is out

@MainActor
@Test func aStoredNewsThatTheUpdateHasAnsweredIsNotShown() {
    // Named bug this catches: the first start after an update, with "coffee-bar 0.4.0 is
    // published" on every window of coffee-bar 0.4.0.
    func model(runs version: String) -> ServingModel {
        let settings = TokenMemorySettings()
        settings.setInteger(1_798_400_000, forKey: SettingsKey.lastUpdateCheck)
        settings.setStringArray(["updateAvailable", "0.4.0"], forKey: SettingsKey.lastUpdateVerdict)
        return WindowBench(settings: settings, version: version).model
    }
    #expect(model(runs: "0.3.1").newerVersion == "0.4.0")
    #expect(model(runs: "0.3.1").updateStatusLine.hasPrefix("coffee-bar 0.4.0 is published."))
    for version in ["0.4.0", "0.4.1"] {
        #expect(model(runs: version).newerVersion == nil)
        #expect(model(runs: version).updateStatusLine == "coffee-bar is up to date.")
    }
}

// MARK: - The first run

@MainActor
@Test(arguments: [
    (true, false, """
        On battery, coffee-bar stops at 20% and then puts an idle Mac to sleep, after a warning. The screen may sleep. \
        Change this in Settings, under Power.
        """),
    (false, false, """
        On battery, coffee-bar stops at 20%. The screen may sleep. Change this in Settings, under Power.
        """),
    (true, true, """
        On battery, coffee-bar stops at 20% and then puts an idle Mac to sleep, after a warning. The screen stays on \
        while the Mac is kept awake. Change this in Settings, under Power.
        """),
])
func theFirstRunStatesTheSettingsInForce(sleeps: Bool, screenOn: Bool, sentence: String) {
    // Whoever updates sees it too, with settings of their own.
    let settings = TokenMemorySettings()
    settings.setInteger(20, forKey: SettingsKey.batteryFloorPercent)
    settings.setBool(sleeps, forKey: SettingsKey.sleepsAtFloor)
    settings.setBool(screenOn, forKey: SettingsKey.holdDisplayAwake)
    let bench = WindowBench(settings: settings)
    bench.model.refresh()
    #expect(bench.model.floorSentence == sentence)
}
