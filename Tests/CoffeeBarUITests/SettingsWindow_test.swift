// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import CoffeeBarCore
import CoffeeBarPower
import Foundation
import SwiftUI
import Testing
@testable import CoffeeBarUI

// MARK: - What the sidebar says

@MainActor
@Test func theSidebarMarksThePageOfEachWarning() {
    let bench = WindowBench()
    bench.model.refresh()
    for page in SettingsPage.allCases {
        #expect(bench.model.mark(of: page) == SidebarMark(left: nil, needsAttention: false), "\(page)")
    }

    // Behind Agents, so the sidebar has it on Agents.
    bench.mac.agents = [.claudeCode: AgentSetUp(isBroken: true)]
    bench.mac.hooks = [.claudeCode: .unreadable]
    bench.model.refresh()
    #expect(bench.model.pagesWithNotice == [.byHand])
    #expect(SettingsPage.sidebar.joined().filter { bench.model.mark(of: $0).needsAttention } == [.agents])
}

@MainActor
@Test func aNewerVersionMarksGeneral() {
    let settings = TokenMemorySettings()
    settings.setStringArray(["updateAvailable", "0.5.0"], forKey: SettingsKey.lastUpdateVerdict)
    let bench = WindowBench(settings: settings)
    bench.model.refresh()
    #expect(SettingsPage.sidebar.joined().filter { bench.model.mark(of: $0).needsAttention } == [.general])
}

@MainActor
@Test func theTimeLeftOfTheLidStandsBesidePower() async {
    let bench = WindowBench()
    await bench.arm(for: 14_400)
    bench.pass(3_600)
    #expect(bench.model.mark(of: .power) == SidebarMark(left: "3 h", needsAttention: false))
    #expect(SettingsPage.sidebar.joined().filter { bench.model.mark(of: $0).left != nil } == [.power])
}

// MARK: - The size of the window

@MainActor
@Test func aFrameOfTheOldNarrowWindowIsWidened() {
    // Named bug this catches: macOS keeps the frame of the last window of that name. The one
    // of 0.3.1 was 420 wide, and the sidebar would have taken half of it.
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 100, y: 300, width: 420, height: 320),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    let top = window.frame.maxY
    SettingsWindow.prepare(window)
    #expect(window.contentRect(forFrameRect: window.frame).size == NSSize(width: 600, height: 400))
    #expect(window.frame.maxY == top, "it grows down, so the title bar stays where the user left it")
    #expect(window.styleMask.contains(.resizable))

    // One that the user made larger stays as it is.
    window.setContentSize(NSSize(width: 900, height: 420))
    SettingsWindow.prepare(window)
    #expect(window.contentRect(forFrameRect: window.frame).size == NSSize(width: 900, height: 420))
    window.close()
}

@MainActor
@Test func aWindowThatGrowsStaysOnItsScreen() {
    // Named bug this catches: a narrow window at the right edge grew past it, and the
    // controls at the end of each row were off the screen.
    let screen = NSRect(x: 0, y: 80, width: 1_440, height: 780)
    func grown(_ x: CGFloat, _ y: CGFloat, on screen: NSRect?) -> NSRect {
        SettingsWindow.frame(from: NSRect(x: x, y: y, width: 420, height: 348), to: NSSize(width: 600, height: 428),
                             on: screen)
    }
    #expect(grown(100, 300, on: screen) == NSRect(x: 100, y: 220, width: 600, height: 428))
    #expect(grown(1_020, 300, on: screen) == NSRect(x: 840, y: 220, width: 600, height: 428))
    #expect(grown(100, 90, on: screen) == NSRect(x: 100, y: 80, width: 600, height: 428))
    // Another screen, left of the first one.
    #expect(grown(-300, 300, on: NSRect(x: -1_920, y: 0, width: 1_920, height: 1_080))
            == NSRect(x: -600, y: 220, width: 600, height: 428))
    // Too small for the window: the title bar and the left edge count.
    #expect(grown(50, 50, on: NSRect(x: 0, y: 0, width: 500, height: 400))
            == NSRect(x: 0, y: -28, width: 600, height: 428))
    #expect(grown(1_020, 300, on: nil) == NSRect(x: 1_020, y: 220, width: 600, height: 428))
}

@MainActor
@Test(.enabled("there is no screen here") { await MainActor.run { NSScreen.main != nil } })
func theWindowItselfStaysOnItsScreen() throws {
    let screen = try #require(NSScreen.main).visibleFrame
    let window = NSWindow(contentRect: NSRect(x: screen.maxX - 420, y: screen.midY, width: 420, height: 320),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    // As in the app: the view is in its window before the window is in front.
    SettingsWindow.prepare(window)
    #expect(window.frame.width == 600)
    #expect(window.frame.maxX == screen.maxX)
    window.close()
}

// MARK: - Every page, in every state

/// What the windows look like depends on five situations. Each is a Mac of its own.
enum Situation: String, CaseIterable {
    case nothingSetUp, allConnected, signedWithAHold, signedWithoutHelper, unsigned

    var availability: HelperAvailability { self == .unsigned ? .unavailable : .registrable }

    @MainActor
    func bench() async -> WindowBench {
        let tokens = TokenBench(wiring: self == .nothingSetUp ? .notWired : .wired)
        let room = MakeRoomBench()
        let bench = WindowBench(tokens: tokens.tap, room: room.room)
        switch self {
        case .nothingSetUp:
            bench.mac.agents = [:]
            bench.mac.hooks = [.claudeCode: .missing(["Stop"])]
        case .allConnected:
            bench.mac.agents = [.claudeCode: AgentSetUp(plugin: .on, reportsTokens: true),
                                .codex: AgentSetUp(plugin: .on), .cursor: AgentSetUp()]
            bench.mac.hooks = [.claudeCode: .wired, .codex: .wired, .cursor: .wired]
        case .signedWithAHold:
            await bench.arm(for: 14_400)
            bench.pass(3_600)
        case .signedWithoutHelper, .unsigned:
            break
        }
        bench.model.refresh()
        return bench
    }
}

@MainActor
@Suite(.serialized) struct EveryPageTests {
    @Test(arguments: Situation.allCases)
    func aPageFitsInTheWindowAsItOpens(situation: Situation) async throws {
        // Eduardo's words for the window before this one: "has grown too large". What fits
        // needs no scrolling to be found.
        let bench = await situation.bench()
        for page in SettingsPage.allCases {
            bench.model.settingsPage = page
            let size = SettingsView.defaultSize
            let drawing = try await Drawing(
                SettingsPageView(model: bench.model, availability: situation.availability),
                width: size.width - SettingsView.sidebarWidth - 1, height: size.height - 28)
            let scroll = try #require(drawing.scroll, "\(page) does not scroll")
            #expect(scroll.content > 80, "\(page) is empty")
            // As long as a list that has no limit, or read once.
            if ![.byHand, .tokens].contains(page), !bench.model.mark(of: page).needsAttention {
                #expect(scroll.content <= scroll.visible, "\(page) in \(situation)")
            }
            try drawing.close(savingAs: "\(situation)-\(page)")
        }
    }

    @Test func theWindowHasTheSidebarAndThePage() async throws {
        let bench = await Situation.signedWithAHold.bench()
        bench.model.settingsPage = .power
        let size = SettingsView.defaultSize
        let drawing = try await Drawing(SettingsView(model: bench.model, availability: .registrable),
                                        width: size.width, height: size.height)
        // Named bug this catches: rows that are known by another value than the one that is
        // selected. Nothing is marked then, and a click opens nothing.
        let list = try #require(drawing.first(NSTableView.self))
        #expect(list.numberOfRows >= 5)
        let marked = list.selectedRow
        #expect(marked >= 0, "the page that is open is not marked")
        bench.model.settingsPage = .general
        try await Task.sleep(for: .milliseconds(100))
        #expect(list.selectedRow < marked, "the mark does not follow the page")
        list.selectRowIndexes([marked], byExtendingSelection: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(bench.model.settingsPage == .power, "a click opens nothing")
        try drawing.close(savingAs: "window")
    }
}
