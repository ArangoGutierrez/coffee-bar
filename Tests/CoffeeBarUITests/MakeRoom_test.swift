// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import Testing
import CoffeeBarCore
import CoffeeBarPower
@testable import CoffeeBarUI

private let music = RunningApp(id: "com.example.music", name: "Music", pid: 4_100)
private let browser = RunningApp(id: "com.example.browser", name: "Browser", pid: 4_200)
private let mail = RunningApp(id: "com.example.mail", name: "Mail", pid: 4_300)
private let shell = RunningApp(id: "com.apple.Terminal", name: "Terminal", pid: 4_400)
private let helper = RunningApp(id: "com.example.updater", name: "Updater", pid: 4_500, isInDock: false)

/// A desk with apps, on which nothing happens but what a test does.
final class MakeRoomDesk: RunningApplicationsProviding, AppControlling, QuitAppsStoring, ProcessInspecting,
                              @unchecked Sendable {
    var apps = [music, browser, mail, shell, helper]
    var front: pid_t? = mail.pid
    var table = [ProcessTable.Entry(pid: 4_201, parent: browser.pid, path: "/x/Helper")]
    var stubborn: Set<pid_t> = []
    /// What happened, in order.
    var log: [String] = []
    var file: [QuitApp] = []
    var refusesToSave = false
    private(set) var tables = 0, readings = 0

    func runningApplications() -> [RunningApp] {
        readings += 1
        return apps
    }
    func frontmostApplicationPID() -> pid_t? { front }
    func quit(_ app: RunningApp) {
        log.append("quit \(app.name)")
        if !stubborn.contains(app.pid) { apps.removeAll { $0.pid == app.pid } }
    }
    func open(_ app: QuitApp) { log.append("open \(app.id) at \(app.path)") }
    func name(of id: String) -> String? { [music, browser].first { $0.id == id }?.name }
    func load() -> [QuitApp] { file }
    func save(_ apps: [QuitApp]) throws {
        if refusesToSave { throw CocoaError(.fileWriteNoPermission) }
        log.append("save \(apps.map(\.name))")
        file = apps
    }
    func snapshot(of pid: pid_t) -> ProcSnapshot? { nil }
    func identity(of pid: pid_t) -> ProcIdentity? { nil }
    func coalition(of pid: pid_t) -> String? { nil }
    func processTable() -> ProcessTable {
        tables += 1
        return ProcessTable(table)
    }
}

@MainActor
final class MakeRoomBench {
    /// What the room reads, apart from the bench: a view that a test has closed can hold the
    /// room for a moment longer than the test holds its bench.
    @MainActor private final class Around {
        var time: TimeInterval = 10_000
        var awake: Set<pid_t> = []
    }
    private let around = Around()
    let desk = MakeRoomDesk(), settings = TokenMemorySettings()
    var time: TimeInterval {
        get { around.time }
        set { around.time = newValue }
    }
    var awake: Set<pid_t> {
        get { around.awake }
        set { around.awake = newValue }
    }
    private(set) var room: MakeRoom!

    init(listed: [String] = [music.id, browser.id], closed: [QuitApp] = []) {
        settings.setStringArray(listed, forKey: SettingsKey.listedApplications)
        desk.file = closed
        room = MakeRoom(applications: desk, control: desk, processes: desk, store: desk, settings: settings,
                        wakeful: { [around] in around.awake }, now: { [around] in around.time },
                        date: { Date(timeIntervalSince1970: 1_000_000) },
                        pause: { [around] in around.time += 1 })
    }

    func tick(after seconds: TimeInterval = 0, isNeeded: Bool = true, pressure: MemoryPressure = .warning,
              agents: Set<pid_t> = []) {
        time += seconds
        room.tick(isNeeded: isNeeded, pressure: pressure, agents: agents)
    }

    /// With both apps unused for long enough.
    static func offering(listed: [String] = [music.id, browser.id]) -> MakeRoomBench {
        let bench = MakeRoomBench(listed: listed)
        bench.tick()
        bench.tick(after: 600)
        return bench
    }
}

@MainActor @Suite struct MakeRoomTests {

    @Test(arguments: [(MemoryPressure.normal, nil), (.unknown, nil), (.warning, 2), (.critical, 2)])
    func anOfferComesWithTheWarningOfMacOS(pressure: MemoryPressure, count: Int?) {
        let bench = MakeRoomBench()
        bench.tick()
        bench.tick(after: 600, pressure: pressure)
        #expect(bench.room.appsToQuit == count)
        #expect(bench.desk.log.isEmpty, "an offer does nothing")
    }

    @Test func anAppOfAnAgentOrOneThatKeepsTheMacAwakeIsNotOffered() {
        let bench = MakeRoomBench.offering()
        #expect(bench.room.offer == .quit([music, browser]))
        bench.tick(agents: [4_201])
        #expect(bench.room.offer == .quit([music]), "the agent runs under the browser")
        bench.awake = [4_201]
        bench.tick()
        #expect(bench.room.offer == .quit([music]), "a helper of the browser plays something")
        bench.awake = [music.pid, 4_201]
        bench.tick()
        #expect(bench.room.offer == nil)
    }

    @Test func aClickWritesThemDownAndThenAsksEachOne() async {
        let bench = MakeRoomBench.offering()
        await bench.room.quit()?.value
        #expect(bench.desk.log == [#"save ["Music", "Browser"]"#, "quit Music", "quit Browser"])
        #expect(bench.room.hasOffer == false, "nothing waits for a click")
        #expect(bench.room.offer == nil && bench.room.stillOpen.isEmpty)
        #expect(bench.desk.file.map(\.id) == [music.id, browser.id])
        #expect(bench.time == 10_601, "it looks every second, and is done at the first")
    }

    @Test func anAppThatStaysOpenIsNamedAndNeverForced() async {
        let bench = MakeRoomBench.offering()
        bench.desk.stubborn = [browser.pid]
        await bench.room.quit()?.value
        #expect(bench.time == 10_630)
        #expect(bench.room.stillOpen == [browser])
        #expect(bench.desk.log.filter { $0.hasPrefix("quit") } == ["quit Music", "quit Browser"])
        #expect(bench.desk.file.map(\.id) == [music.id, browser.id], "Browser can still quit when the user answers")
    }

    /// An agent runs under Mail and tests a page in a browser of its own. Mail is what the
    /// agent runs in and not what it started.
    @Test func whatAnAgentStartsIsNotTheAppOfTheUser() async {
        let bench = MakeRoomBench.offering(listed: [browser.id])
        bench.desk.table = [.init(pid: 4_301, parent: mail.pid, path: "/x/claude"),
                            .init(pid: 4_202, parent: 4_301, path: "/x/Browser")]
        await bench.room.quit()?.value
        bench.desk.apps.append(RunningApp(id: browser.id, name: "Browser", pid: 4_202))
        bench.tick(after: 10)
        #expect(bench.desk.file.map(\.id) == [browser.id])
        bench.desk.table = [.init(pid: 4_203, parent: 1, path: "/x/Browser")]
        bench.desk.apps.append(RunningApp(id: browser.id, name: "Browser", pid: 4_203))
        bench.tick(after: 10)
        #expect(bench.desk.file.isEmpty, "the user opened this one")
    }

    /// The user opens the browser again and lets an agent work in it.
    @Test func anAppInWhichAnAgentRunsIsTheAppOfTheUser() async {
        let bench = MakeRoomBench.offering(listed: [browser.id])
        await bench.room.quit()?.value
        #expect(bench.desk.file.map(\.id) == [browser.id])
        bench.desk.table = [.init(pid: 4_203, parent: 1, path: "/x/Browser"),
                            .init(pid: 4_301, parent: 4_203, path: "/x/claude")]
        bench.desk.apps.append(RunningApp(id: browser.id, name: "Browser", pid: 4_203))
        bench.tick(after: 10)
        #expect(bench.desk.file.isEmpty)
    }

    /// Which app is in front is nobody's business until an app is listed.
    @Test func withoutAListNothingIsRememberedAboutWhatIsInFront() {
        let bench = MakeRoomBench(listed: [])
        bench.room.applicationCameToFront(music.pid)
        bench.room.applicationCameToFront(mail.pid)
        bench.time += 1_200
        bench.settings.setStringArray([music.id], forKey: SettingsKey.listedApplications)
        bench.tick()
        #expect(bench.room.offer == nil, "it knows since when Music was not used")
        bench.tick(after: 600)
        #expect(bench.room.offer == .quit([music]))
    }

    /// What was used while nothing was listed is not known, so the time before that must
    /// not count as unused.
    @Test func anEmptiedListForgetsWhenTheAppsWereUsed() {
        let bench = MakeRoomBench(listed: [music.id])
        bench.tick()
        bench.settings.setStringArray([], forKey: SettingsKey.listedApplications)
        bench.time += 1_200
        bench.room.applicationCameToFront(music.pid)
        bench.room.applicationCameToFront(mail.pid)
        bench.settings.setStringArray([music.id], forKey: SettingsKey.listedApplications)
        bench.tick()
        #expect(bench.room.offer == nil, "Music was in front a moment ago")
    }

    @Test func aClickQuitsNothingThatTheUserWentBackToMeanwhile() async {
        let bench = MakeRoomBench.offering()
        bench.room.applicationCameToFront(music.pid)
        bench.desk.front = music.pid
        await bench.room.quit()?.value
        #expect(bench.desk.log == [#"save ["Browser"]"#, "quit Browser"])
    }

    @Test func aClickQuitsNoAppThatTheOfferDidNotName() async {
        let bench = MakeRoomBench.offering(listed: [music.id])
        bench.settings.setStringArray([music.id, browser.id], forKey: SettingsKey.listedApplications)
        await bench.room.quit()?.value
        #expect(bench.desk.log.contains("quit Music") && !bench.desk.log.contains("quit Browser"))
    }

    @Test func whatCannotBeWrittenDownIsNotQuit() async {
        let bench = MakeRoomBench.offering()
        bench.desk.refusesToSave = true
        #expect(bench.room.quit() == nil)
        #expect(bench.desk.log.isEmpty)
        #expect(bench.room.couldNotWrite)
        #expect(bench.room.offer == .quit([music, browser]))
        bench.desk.refusesToSave = false
        await bench.room.quit()?.value
        #expect(!bench.room.couldNotWrite)
    }

    @Test func thatNothingWasWrittenDownIsSaidOnlyWithTheOffer() {
        let bench = MakeRoomBench.offering()
        bench.desk.refusesToSave = true
        bench.room.quit()
        bench.tick()
        #expect(bench.room.couldNotWrite, "the offer is still there")
        bench.tick(pressure: .normal)
        #expect(!bench.room.couldNotWrite)
        bench.tick()
        bench.room.quit()
        #expect(bench.room.couldNotWrite)
        bench.room.notNow()
        #expect(!bench.room.couldNotWrite)
    }

    @Test func notNowIsSilentForAnHour() {
        let bench = MakeRoomBench.offering()
        bench.room.notNow()
        #expect(bench.room.offer == nil && bench.room.appsToQuit == nil)
        bench.tick(after: 3_599)
        #expect(bench.room.offer == nil)
        bench.tick(after: 1)
        #expect(bench.room.offer == .quit([music, browser]))
    }

    @Test func theAppsAreOpenedAgainWithOneClick() {
        let closed = QuitApp(id: "com.example.game", name: "Game", quitAt: Date(timeIntervalSince1970: 1),
                             path: "/x/Game.app", pids: [8])
        let bench = MakeRoomBench(listed: [], closed: [closed])
        bench.tick(isNeeded: false)
        #expect(bench.room.offer == nil && !bench.room.hasOffer && bench.desk.log.isEmpty, "a start opens nothing")
        bench.tick(after: 300, isNeeded: false)
        #expect(bench.room.offer == .reopen([closed]))
        #expect(bench.room.appsToQuit == nil && bench.room.hasOffer)
        bench.room.reopen()
        #expect(bench.desk.log == ["open com.example.game at /x/Game.app"] && !bench.room.hasOffer)
        bench.desk.apps.append(RunningApp(id: closed.id, name: "Game", pid: 9))
        bench.tick(after: 30, isNeeded: false)
        #expect(bench.room.offer == nil && bench.desk.file.isEmpty)
    }

    @Test func leaveClosedForgetsThem() {
        let closed = QuitApp(id: "com.example.game", name: "Game", quitAt: Date(timeIntervalSince1970: 1),
                             path: "/x/Game.app", pids: [8])
        let bench = MakeRoomBench(listed: [], closed: [closed])
        bench.tick(isNeeded: false)
        bench.tick(after: 300, isNeeded: false)
        bench.room.leaveClosed()
        #expect(bench.room.offer == nil && bench.desk.file.isEmpty)
        #expect(bench.desk.log == ["save []"])
    }

    @Test func aMacWithoutAListAsksNothing() {
        let bench = MakeRoomBench(listed: [])
        bench.tick()
        bench.tick(after: 600)
        #expect(bench.desk.readings == 0 && bench.desk.tables == 0)
        let offering = MakeRoomBench(listed: [mail.id])
        offering.tick()
        offering.tick(after: 600)
        #expect(offering.desk.tables == 0, "the only listed app is in front")
    }

    // MARK: - The list

    @Test func theUserAddsAnAppThatRunsAndTakesItOff() {
        let bench = MakeRoomBench(listed: [music.id])
        #expect(bench.room.listed == [ListedApp(id: music.id, name: "Music")])
        #expect(bench.room.choices() == [browser, mail], "no terminal, nothing outside of the Dock, by name")
        bench.room.add(browser)
        bench.room.add(browser)
        #expect(bench.settings.listedApplications() == [music.id, browser.id])
        #expect(bench.room.choices() == [mail])
        bench.room.remove(music.id)
        #expect(bench.settings.listedApplications() == [browser.id])
        #expect(bench.room.listed == [ListedApp(id: browser.id, name: "Browser")])
    }

    @Test func aNameFromOutsideIsCutInTheList() {
        let bench = MakeRoomBench(listed: ["com.example.gone\n\u{202E}x"])
        #expect(bench.room.listed.map(\.name) == ["com.example.gone x"])
    }

    @Test func anAppThatWasDeletedKeepsItsIdentifierInTheList() {
        let bench = MakeRoomBench(listed: ["com.example.gone"])
        #expect(bench.room.listed == [ListedApp(id: "com.example.gone", name: "com.example.gone")])
    }
}
