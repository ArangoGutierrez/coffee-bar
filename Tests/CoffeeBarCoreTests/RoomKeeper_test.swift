// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import CoffeeBarCore

private let music = RunningApp(id: "com.example.music", name: "Music", pid: 10)
private let browser = RunningApp(id: "com.example.browser", name: "Browser", pid: 20)
private let mail = RunningApp(id: "com.example.mail", name: "Mail", pid: 30)
private let closed = Date(timeIntervalSince1970: 1_000_000)

/// A Mac on which an agent works and memory is short, unless a test says
/// otherwise. Music and Browser are listed, and Mail is not.
private struct Desk {
    var keeper = RoomKeeper()
    var apps = [music, browser, mail]
    var front: Int32? = 30
    var listed: Set<String> = [music.id, browser.id]
    var isNeeded = true, isShort = true
    var busy: Set<Int32> = []
    var time: TimeInterval = 5_000

    mutating func pass(_ seconds: TimeInterval) -> RoomKeeper.Offer? {
        time += seconds
        keeper.look(at: apps, front: front, listed: listed, isNeeded: isNeeded, isShort: isShort, time: time) {
            [busy] in busy.contains($0.pid)
        }
        return keeper.offer
    }

    /// Long enough for every app to count as unused.
    static func waiting() -> Desk {
        var desk = Desk()
        _ = desk.pass(0)
        return desk
    }
}

@Test func anAppIsOfferedAfterTenMinutesWithoutUse() {
    var desk = Desk()
    #expect(desk.pass(0) == nil, "coffee-bar has just started and does not know what was used")
    #expect(desk.pass(599) == nil)
    #expect(desk.pass(1) == .quit([music, browser]))
}

@Test func theAppInFrontCountsAsUsedUntilTheUserLeavesIt() {
    var desk = Desk()
    desk.front = music.pid
    _ = desk.pass(0)
    #expect(desk.pass(600) == .quit([browser]))
    desk.keeper.applicationCameToFront(mail.pid, time: desk.time + 20)
    desk.front = mail.pid
    #expect(desk.pass(619) == .quit([browser]))
    #expect(desk.pass(1) == .quit([music, browser]))
    desk.keeper.applicationCameToFront(browser.pid, time: desk.time)
    desk.front = browser.pid
    #expect(desk.pass(0) == .quit([music]))
}

@Test func nothingIsOfferedUnlessAnAgentNeedsTheMemory() {
    for (needed, short) in [(false, true), (true, false), (false, false)] {
        var desk = Desk.waiting()
        (desk.isNeeded, desk.isShort) = (needed, short)
        #expect(desk.pass(600) == nil)
    }
}

@Test func onlyListedAppsThatAreNotBusyAreOffered() {
    var desk = Desk.waiting()
    desk.busy = [browser.pid]
    #expect(desk.pass(600) == .quit([music]))
    desk.listed = []
    #expect(desk.pass(0) == nil)
    let finder = RunningApp(id: "com.apple.finder", name: "Finder", pid: 40)
    desk.apps.append(finder)
    desk.listed = [finder.id]
    _ = desk.pass(0)
    #expect(desk.pass(600) == nil, "a protected app stays, also when it is listed")
}

@Test func theOfferIsSilentForAnHourAfterNotNow() {
    var desk = Desk.waiting()
    _ = desk.pass(600)
    desk.keeper.snooze(time: desk.time)
    #expect(desk.keeper.offer == nil)
    #expect(desk.pass(3_599) == nil)
    #expect(desk.pass(1) == .quit([music, browser]))
}

@Test func anAppThatWasAskedToQuitGetsHalfAMinute() {
    var desk = Desk.waiting()
    _ = desk.pass(600)
    desk.keeper.asked([music, browser], at: closed, time: desk.time)
    #expect(desk.keeper.offer == .waiting([music, browser]))
    #expect(desk.keeper.quitApps.map(\.id) == [music.id, browser.id], "both are written down before they are gone")
    desk.apps = [browser, mail]
    #expect(desk.pass(29) == .waiting([browser]))
    #expect(desk.keeper.stillOpen == [])
    #expect(desk.keeper.quitApps.map(\.id) == [music.id, browser.id], "Browser can go at any moment now")
    // It asks the user whether to save.
    #expect(desk.pass(1) == nil, "and it is not asked again at once")
    #expect(desk.keeper.stillOpen == [browser])
    #expect(desk.keeper.quitApps == [QuitApp(id: music.id, name: "Music", quitAt: closed)])
}

@Test func theLineAboutAnOpenAppGoesWhenItIsNoLongerTrue() {
    func refused() -> Desk {
        var desk = Desk.waiting()
        _ = desk.pass(600)
        desk.keeper.asked([music, browser], at: closed, time: desk.time)
        desk.apps = [browser, mail]
        _ = desk.pass(30)
        return desk
    }
    var gone = refused()
    gone.apps = [mail]
    _ = gone.pass(1)
    #expect(gone.keeper.stillOpen == [])
    var used = refused()
    used.keeper.applicationCameToFront(browser.pid, time: used.time + 1)
    #expect(used.keeper.stillOpen == [])
    var later = refused()
    #expect(later.pass(599) == nil)
    #expect(later.keeper.stillOpen == [browser])
    #expect(later.pass(1) == .quit([browser]), "after ten more minutes it may be asked again")
    #expect(later.keeper.stillOpen == [])
}

@Test func anAppThatWasQuitIsOfferedAgainFiveMinutesAfterTheLastWork() {
    var desk = Desk.waiting()
    _ = desk.pass(600)
    desk.keeper.asked([music], at: closed, time: desk.time)
    desk.apps = [browser, mail]
    desk.isShort = false
    #expect(desk.pass(3_600) == nil, "the agent still works")
    desk.isNeeded = false
    #expect(desk.pass(299) == nil)
    #expect(desk.pass(1) == .reopen([QuitApp(id: music.id, name: "Music", quitAt: closed)]))
    desk.isNeeded = true
    #expect(desk.pass(0) == nil)
}

@Test func anAppThatRunsAgainIsNotOfferedAgain() {
    var desk = Desk.waiting()
    _ = desk.pass(600)
    desk.keeper.asked([music, browser], at: closed, time: desk.time)
    (desk.apps, desk.isNeeded) = ([mail], false)
    _ = desk.pass(1)
    // The user opened it by hand, so it is another process.
    desk.apps.append(RunningApp(id: music.id, name: "Music", pid: 11))
    #expect(desk.pass(400) == .reopen([QuitApp(id: browser.id, name: "Browser", quitAt: closed)]))
    desk.keeper.leaveClosed()
    #expect(desk.keeper.offer == nil && desk.keeper.quitApps.isEmpty)
    #expect(desk.pass(400) == nil)
}

@Test func afterACrashTheAppsAreOfferedAndNothingElseHappens() {
    var desk = Desk()
    desk.keeper = RoomKeeper(quitApps: [QuitApp(id: music.id, name: "Music", quitAt: closed),
                                        QuitApp(id: browser.id, name: "Browser", quitAt: closed)])
    (desk.apps, desk.isNeeded) = ([browser, mail], false)
    #expect(desk.pass(0) == nil)
    #expect(desk.keeper.quitApps.map(\.id) == [music.id], "Browser never quit, or is back")
    #expect(desk.pass(299) == nil)
    #expect(desk.pass(1) == .reopen([QuitApp(id: music.id, name: "Music", quitAt: closed)]))
}

@Test func anAppThatIsBeingOpenedIsNotOfferedMeanwhile() {
    var desk = Desk()
    let app = QuitApp(id: music.id, name: "Music", quitAt: closed)
    desk.keeper = RoomKeeper(quitApps: [app])
    (desk.apps, desk.isNeeded) = ([mail], false)
    _ = desk.pass(0)
    #expect(desk.pass(300) == .reopen([app]))
    desk.keeper.opened(time: desk.time)
    #expect(desk.keeper.offer == nil)
    #expect(desk.pass(29) == nil)
    #expect(desk.pass(1) == .reopen([app]), "it did not open, so the offer comes back")
}

@Test func anAppThatIsQuitASecondTimeIsWrittenDownOnce() {
    var desk = Desk.waiting()
    desk.keeper = RoomKeeper(quitApps: [QuitApp(id: music.id, name: "Music", quitAt: closed)])
    desk.keeper.asked([music], at: closed.addingTimeInterval(60), time: desk.time)
    #expect(desk.keeper.quitApps == [QuitApp(id: music.id, name: "Music", quitAt: closed.addingTimeInterval(60))])
}
