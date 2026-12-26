// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import CoffeeBarCore

private let music = RunningApp(id: "com.example.music", name: "Music", pid: 10, path: "/Applications/Music.app")
private let browser = RunningApp(id: "com.example.browser", name: "Browser", pid: 20,
                                 path: "/Applications/Browser.app")
private let mail = RunningApp(id: "com.example.mail", name: "Mail", pid: 30)
private let closed = Date(timeIntervalSince1970: 1_000_000)

/// Another process of Browser, from the same place unless a test says otherwise.
private func copy(_ pid: Int32, path: String = "/Applications/Browser.app") -> RunningApp {
    RunningApp(id: browser.id, name: "Browser", pid: pid, path: path)
}

/// What is written down when a click quits `app`.
private func quit(_ app: RunningApp, at date: Date = closed, pids: [Int32]? = nil,
                  others: [Int32] = []) -> QuitApp {
    QuitApp(id: app.id, name: app.name, quitAt: date, path: app.path, pids: pids ?? [app.pid], others: others)
}

/// A Mac on which an agent works and memory is short, unless a test says
/// otherwise. Music and Browser are listed, and Mail is not.
private struct Desk {
    var keeper = RoomKeeper()
    var apps = [music, browser, mail]
    var front: Int32? = 30
    var listed: Set<String> = [music.id, browser.id]
    var isNeeded = true, isShort = true
    var busy: Set<Int32> = []
    /// What an agent started. It is busy too, as in the app.
    var ofAgents: Set<Int32> = []
    var time: TimeInterval = 5_000

    mutating func pass(_ seconds: TimeInterval) -> RoomKeeper.Offer? {
        time += seconds
        keeper.look(at: apps, front: front, listed: listed, isNeeded: isNeeded, isShort: isShort, time: time,
                    isOfAgent: { [ofAgents] in ofAgents.contains($0.pid) },
                    isBusy: { [busy, ofAgents] in busy.union(ofAgents).contains($0.pid) })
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
    #expect(desk.keeper.quitApps == [quit(music), quit(browser)], "it can still quit when the user answers")
}

@Test func anAppThatAnswersLateIsOfferedAgainToo() {
    var desk = Desk.waiting()
    _ = desk.pass(600)
    desk.keeper.asked([music, browser], at: closed, time: desk.time)
    desk.apps = [browser, mail]
    _ = desk.pass(30)
    #expect(desk.keeper.stillOpen == [browser])
    // The user goes there, saves, and it quits.
    desk.keeper.applicationCameToFront(browser.pid, time: desk.time + 15)
    (desk.apps, desk.isNeeded) = ([mail], false)
    #expect(desk.pass(20) == nil)
    #expect(desk.pass(300) == .reopen([quit(music), quit(browser)]))
}

@Test func anAppThatTheUserKeepsIsForgottenAfterTenMinutes() {
    var desk = Desk.waiting()
    _ = desk.pass(600)
    desk.keeper.asked([browser], at: closed, time: desk.time)
    _ = desk.pass(40)
    // The user goes there, says Cancel and works on.
    (desk.front, desk.isNeeded) = (browser.pid, false)
    _ = desk.pass(0)
    _ = desk.pass(599)
    #expect(desk.keeper.quitApps == [quit(browser)])
    _ = desk.pass(1)
    #expect(desk.keeper.quitApps == [])
    (desk.apps, desk.front) = ([music, mail], mail.pid)
    #expect(desk.pass(400) == nil, "the user quit it, and not coffee-bar")
}

@Test func anAppThatWasAnsweredAtOnceIsNotSaidToAsk() {
    var desk = Desk.waiting()
    _ = desk.pass(600)
    desk.keeper.asked([browser], at: closed, time: desk.time)
    desk.keeper.applicationCameToFront(browser.pid, time: desk.time + 5)
    desk.keeper.applicationCameToFront(mail.pid, time: desk.time + 12)
    #expect(desk.pass(30) == .quit([music]))
    #expect(desk.keeper.stillOpen == [])
}

@Test func anotherCopyOfAnAppDoesNotMakeItForgotten() {
    // The other one plays something, so it is not asked.
    var desk = Desk()
    (desk.apps, desk.busy) = ([browser, copy(21), mail], [21])
    _ = desk.pass(0)
    #expect(desk.pass(600) == .quit([browser]))
    desk.keeper.asked([browser], at: closed, time: desk.time)
    desk.apps = [copy(21), mail]
    #expect(desk.pass(1) == nil)
    #expect(desk.keeper.quitApps == [quit(browser, others: [21])])
    desk.isNeeded = false
    #expect(desk.pass(400) == nil, "macOS would only show the copy that runs")
    desk.apps = [mail]
    #expect(desk.pass(1) == .reopen([quit(browser, others: [21])]))
    desk.apps = [copy(22), mail]
    #expect(desk.pass(1) == nil)
    #expect(desk.keeper.quitApps == [])
}

@Test func aCopyThatAnAgentStartsDoesNotMakeTheAppForgotten() {
    var desk = Desk.waiting()
    _ = desk.pass(600)
    desk.keeper.asked([browser], at: closed, time: desk.time)
    // The agent tests a page in a browser of its own, and then in another one.
    (desk.apps, desk.ofAgents) = ([copy(22), mail], [22])
    _ = desk.pass(60)
    (desk.apps, desk.ofAgents) = ([copy(23), mail], [23])
    _ = desk.pass(60)
    // The agent ends before its browser does, and nothing says any more whose it was.
    (desk.ofAgents, desk.isNeeded) = ([], false)
    _ = desk.pass(300)
    #expect(desk.keeper.quitApps == [quit(browser)])
    desk.apps = [mail]
    #expect(desk.pass(1) == .reopen([quit(browser)]))
}

@Test func aCopyThatAnAgentStartsIsNoUseByTheUser() {
    var desk = Desk()
    (desk.apps, desk.listed) = ([browser, mail], [browser.id])
    _ = desk.pass(0)
    (desk.apps, desk.ofAgents) = ([browser, copy(21), mail], [21])
    _ = desk.pass(500)
    #expect(desk.pass(100) == .quit([browser]))
    // The user looks at what the agent does there.
    desk.keeper.applicationCameToFront(21, time: desk.time)
    desk.keeper.applicationCameToFront(mail.pid, time: desk.time + 5)
    #expect(desk.pass(604) == nil)
    #expect(desk.pass(1) == .quit([browser]))
    desk.ofAgents = []
    #expect(desk.pass(1) == .quit([browser]), "nobody would want the one of the agent back")
}

@Test func twoCopiesFromTwoPlacesAreBothOpenedAgain() {
    let beta = copy(21, path: "/Applications/Browser Beta.app")
    var desk = Desk()
    (desk.apps, desk.listed) = ([browser, beta, mail], [browser.id])
    _ = desk.pass(0)
    #expect(desk.pass(600) == .quit([browser, beta]))
    desk.keeper.asked([browser, beta], at: closed, time: desk.time)
    (desk.apps, desk.isNeeded) = ([mail], false)
    let both = [quit(browser, others: [21]), quit(beta, others: [20])]
    #expect(desk.pass(400) == .reopen(both))
    desk.apps = [copy(30_001), mail]
    _ = desk.pass(1)
    #expect(desk.keeper.quitApps == [both[1]], "the other one has not opened yet")
    desk.apps = [copy(30_001), copy(30_002, path: "/Users/someone/Browser.app"), mail]
    _ = desk.pass(1)
    #expect(desk.keeper.quitApps == [], "the user has it from another place now")
}

@Test func aCopyThatIsQuitLaterDoesNotReplaceTheOther() {
    let beta = copy(21, path: "/Applications/Browser Beta.app")
    var desk = Desk()
    (desk.apps, desk.listed, desk.busy) = ([browser, beta, mail], [browser.id], [21])
    _ = desk.pass(0)
    _ = desk.pass(600)
    desk.keeper.asked([browser], at: closed, time: desk.time)
    (desk.apps, desk.busy) = ([beta, mail], [])
    #expect(desk.pass(1) == .quit([beta]))
    desk.keeper.asked([beta], at: closed, time: desk.time)
    #expect(desk.keeper.quitApps == [quit(browser, others: [21]), quit(beta)])
}

@Test func afterARestartOnlyWhatWasAskedCountsAsAsked() {
    var desk = Desk()
    desk.keeper = RoomKeeper(quitApps: [quit(browser, others: [21])])
    (desk.apps, desk.front) = ([copy(21), mail], 21)
    _ = desk.pass(0)
    desk.front = mail.pid
    _ = desk.pass(601)
    #expect(desk.keeper.quitApps == [quit(browser, others: [21])], "the user looked at the other copy")
    (desk.apps, desk.isNeeded) = ([mail], false)
    #expect(desk.pass(300) == .reopen([quit(browser, others: [21])]))
}

@Test func theUseOfOneCopyCountsForTheOthers() {
    let other = copy(21)
    var desk = Desk()
    (desk.apps, desk.front, desk.listed) = ([browser, other, mail], other.pid, [browser.id])
    _ = desk.pass(0)
    #expect(desk.pass(600) == nil, "the panel would say that the app in front is not used")
    desk.front = mail.pid
    #expect(desk.pass(600) == .quit([browser, other]))
}

@Test func anAppThatStillAsksWhenCoffeeBarStartsAgainIsKeptInMind() {
    var desk = Desk()
    desk.keeper = RoomKeeper(quitApps: [quit(browser)])
    (desk.apps, desk.isNeeded) = ([browser, mail], false)
    #expect(desk.pass(0) == nil)
    #expect(desk.keeper.quitApps == [quit(browser)])
    #expect(desk.keeper.stillOpen == [], "nobody knows any more whether the user has been there")
    var kept = desk
    desk.apps = [mail]
    #expect(desk.pass(300) == .reopen([quit(browser)]))
    kept.keeper.applicationCameToFront(browser.pid, time: kept.time)
    kept.keeper.applicationCameToFront(mail.pid, time: kept.time + 5)
    _ = kept.pass(599)
    #expect(kept.keeper.quitApps == [quit(browser)])
    _ = kept.pass(1)
    #expect(kept.keeper.quitApps == [], "the user went there and kept it")
}

@Test func aCopyThatTheUserKeepsDoesNotMakeTheOtherForgotten() {
    let other = copy(21)
    var desk = Desk()
    desk.apps = [browser, other, mail]
    _ = desk.pass(0)
    #expect(desk.pass(600) == .quit([browser, other]))
    desk.keeper.asked([browser, other], at: closed, time: desk.time)
    desk.isNeeded = false
    desk.keeper.applicationCameToFront(other.pid, time: desk.time)
    desk.keeper.applicationCameToFront(mail.pid, time: desk.time)
    _ = desk.pass(600)
    #expect(desk.keeper.quitApps == [quit(browser, pids: [20, 21])], "Browser still asks whether to save")
    desk.apps = [other, mail]
    #expect(desk.pass(1) == nil)
    desk.apps = [mail]
    #expect(desk.pass(1) == .reopen([quit(browser, pids: [20, 21])]))
}

@Test func leaveClosedIsAboutTheAppsThatWereNamed() {
    var desk = Desk.waiting()
    _ = desk.pass(600)
    desk.keeper.asked([music, browser], at: closed, time: desk.time)
    (desk.apps, desk.isNeeded) = ([browser, mail], false)
    _ = desk.pass(1)
    #expect(desk.pass(300) == .reopen([quit(music)]))
    desk.keeper.leaveClosed()
    #expect(desk.keeper.quitApps == [quit(browser)], "Browser still asks whether to save")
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
    #expect(desk.pass(1) == .reopen([quit(music)]))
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
    desk.apps.append(RunningApp(id: music.id, name: "Music", pid: 11, path: music.path))
    #expect(desk.pass(400) == .reopen([quit(browser)]))
    desk.keeper.leaveClosed()
    #expect(desk.keeper.offer == nil && desk.keeper.quitApps.isEmpty)
    #expect(desk.pass(400) == nil)
}

@Test func afterACrashTheAppsAreOfferedAndNothingElseHappens() {
    var desk = Desk()
    desk.keeper = RoomKeeper(quitApps: [quit(music), quit(browser, pids: [19])])
    (desk.apps, desk.isNeeded) = ([browser, mail], false)
    #expect(desk.pass(0) == nil)
    #expect(desk.keeper.quitApps.map(\.id) == [music.id], "Browser runs again")
    #expect(desk.pass(299) == nil)
    #expect(desk.pass(1) == .reopen([quit(music)]))
}

@Test func anAppThatIsBeingOpenedIsNotOfferedMeanwhile() {
    var desk = Desk()
    let app = quit(music)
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
    desk.keeper = RoomKeeper(quitApps: [quit(music, pids: [9])])
    desk.keeper.asked([music], at: closed.addingTimeInterval(60), time: desk.time)
    #expect(desk.keeper.quitApps == [quit(music, at: closed.addingTimeInterval(60))])
}
