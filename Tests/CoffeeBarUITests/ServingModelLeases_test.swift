// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import CoffeeBarCore
import CoffeeBarIngest
import CoffeeBarPower
@testable import CoffeeBarUI

private final class Reader: PowerReadingProviding, @unchecked Sendable {
    var next = PowerReading(source: .ac, percent: 80)
    func read() -> PowerReading { next }
}

private final class Holder: AssertionHolding, @unchecked Sendable {
    var refuses = false
    func acquire(displaySleep: Bool) -> Bool { !refuses }
    func release() {}
}

private final class Listener: IngestListening, @unchecked Sendable {
    var isReady = false
    /// A bind that takes a while: `start` returns before it is done.
    var bindsLater = false
    private(set) var answer: (@Sendable (ControlRequest) -> ControlAnswer?)?
    func start(onEvent: @escaping @Sendable (AgentTool, HookEvent) -> Void) throws { isReady = !bindsLater }
    func stop() { isReady = false }
    func serveControl(_ answer: @escaping @Sendable (ControlRequest) -> ControlAnswer?) { self.answer = answer }
}

private final class Settings: SettingsStoring, @unchecked Sendable {
    private var values: [String: Any] = [:]
    func bool(forKey key: String) -> Bool? { values[key] as? Bool }
    func setBool(_ value: Bool, forKey key: String) { values[key] = value }
    func integer(forKey key: String) -> Int? { values[key] as? Int }
    func setInteger(_ value: Int, forKey key: String) { values[key] = value }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func setStringArray(_ value: [String], forKey key: String) { values[key] = value }
}

private struct Hooks: HookHealthProviding {
    func setUps() -> [AgentTool: AgentSetUp] { [:] }
    func status() -> HookHealthStatus { .wired }
    func statuses(advising tools: Set<AgentTool>) -> [AgentTool: HookHealthStatus] {
        [.claudeCode: .wired, .codex: .missing(["Stop"])]
    }
    func reportsInterrupts() -> Bool? { true }
}

private final class Processes: ProcessInspecting, @unchecked Sendable {
    var running: [pid_t: ProcIdentity] = [:]
    /// Processes that run as somebody else. The kernel says that they are there
    /// and not when they started.
    var foreign: Set<pid_t> = []
    func processTable() -> ProcessTable { ProcessTable([.init(pid: 41, parent: 1, path: "/x/builder")]) }
    func snapshot(of pid: pid_t) -> ProcSnapshot? {
        guard foreign.contains(pid) || running[pid] != nil else { return nil }
        return ProcSnapshot(pid: pid, uid: 0, ppid: 1, pgid: pid, name: "x", flags: 0)
    }
    func identity(of pid: pid_t) -> ProcIdentity? { running[pid] }
    func coalition(of pid: pid_t) -> String? { nil }
}

private struct Machine: MachineReading {
    func pressure() -> MemoryPressure { .warning }
    func loadPerCore() -> Double? { 1.5 }
    func heat() -> MachineHeat { .fair }
    func lidCausesSleep() -> Bool? { true }
    func sleepDisabled() -> Bool? { false }
}

/// Two apps that the user listed, and what they are asked.
private final class Desk: RunningApplicationsProviding, AppControlling, QuitAppsStoring, @unchecked Sendable {
    let music = RunningApp(id: "com.example.music", name: "Music", pid: 70)
    let builder = RunningApp(id: "com.example.builder", name: "Builder", pid: 41)
    var front: pid_t?
    var closed: Set<pid_t> = []
    func runningApplications() -> [RunningApp] { [music, builder].filter { !closed.contains($0.pid) } }
    func frontmostApplicationPID() -> pid_t? { front }
    func quit(_ app: RunningApp) { closed.insert(app.pid) }
    func open(_ app: QuitApp) {}
    func name(of id: String) -> String? { nil }
    func load() -> [QuitApp] { [] }
    func save(_ apps: [QuitApp]) throws {}
}

private final class Clock: @unchecked Sendable {
    var now: TimeInterval = 10_000
    /// How much of `now` the Mac slept through.
    private(set) var slept: TimeInterval = 0
    func sleep(_ seconds: TimeInterval) { now += seconds; slept += seconds }
}

@MainActor private final class Bench {
    let reader = Reader(), holder = Holder(), listener = Listener(), settings = Settings()
    let clock = Clock(), processes = Processes(), desk = Desk()
    let room: MakeRoom, model: ServingModel

    init() {
        let clock = clock
        settings.setStringArray([desk.music.id, desk.builder.id], forKey: SettingsKey.listedApplications)
        room = MakeRoom(applications: desk, control: desk, processes: processes, store: desk, settings: settings,
                        wakeful: { [] }, now: { clock.now }, date: { Date(timeIntervalSince1970: clock.now) },
                        pause: {})
        model = ServingModel(holder: holder, reader: reader, health: Hooks(), settings: settings,
                             listener: listener, now: { Date(timeIntervalSince1970: clock.now) },
                             monotonicNow: { clock.now }, awakeNow: { clock.now - clock.slept },
                             room: room, processes: processes, machine: Machine())
    }

    var status: IngestStatus { model.ingestStatus(version: "test") }
    func work() { model.ingest(from: .claudeCode, hook("UserPromptSubmit")) }
}

private func hook(_ name: String) -> HookEvent {
    try! JSONDecoder().decode(HookEvent.self, from: Data(#"{"session_id":"s","hook_event_name":"\#(name)"}"#.utf8))
}

// MARK: - Why the Mac is held, or is not

@Test @MainActor func theStatusSaysWhyNothingIsHeld() {
    let bench = Bench()
    bench.model.refresh()
    #expect(bench.status.because == .nothingToDo)
    #expect(bench.status.power == .init(source: .ac, charge: 80, floor: 15))
    #expect(bench.status.standing == .auto)
    #expect(bench.status.memoryPressure == .warning)
    #expect(bench.status.heavyWork.against == [.memory, .processors])
    #expect(bench.status.heavyWork.loadPerCore == 1.5)
    #expect(bench.status.heavyWork.heat == .fair)
    #expect(bench.status.lidCausesSleep == true)
    #expect(bench.status.sleepDisabled == false)
    #expect(bench.status.hooks == ["claude-code": .wired, "codex": .missing])

    bench.model.intent = .stop
    #expect(bench.status.because == .off)
    bench.work()
    #expect(bench.status.because == .off, "Off is why, whoever works")

    bench.model.intent = .auto
    #expect(bench.status.because == .sessions)
    #expect(bench.status.holding)

    bench.reader.next = PowerReading(source: .battery, percent: 15)
    bench.model.refresh()
    #expect(bench.status.because == .floor)
    #expect(!bench.status.holding)
    bench.reader.next = PowerReading(source: .battery, percent: nil)
    bench.model.refresh()
    #expect(bench.status.because == .unknownPower)

    bench.reader.next = PowerReading(source: .ac, percent: 80)
    bench.holder.refuses = true
    bench.model.refresh()
    #expect(bench.status.because == .notHeld)
}

@Test @MainActor func onIsWhyEvenWhileAnAgentWorks() {
    let bench = Bench()
    bench.work()
    bench.model.intent = .serve
    #expect(bench.status.because == .on)
    #expect(bench.status.standing == .auto)
}

@Test @MainActor func aFloorThatRefusedLongAgoIsNotWhyNothingIsHeldNow() {
    // `lastSuppression` outlives the hold it ended. With nobody working, the
    // battery is not what a reader has to fix.
    let bench = Bench()
    bench.work()
    bench.reader.next = PowerReading(source: .battery, percent: 10)
    bench.model.refresh()
    bench.model.ingest(from: .claudeCode, hook("Stop"))
    #expect(bench.status.because == .nothingToDo)
}

@Test @MainActor func aPromptThatNobodyAnsweredIsNoWork() throws {
    let bench = Bench()
    bench.work()
    let prompt = #"{"session_id":"s","hook_event_name":"Notification","notification_type":"permission_prompt"}"#
    bench.model.ingest(from: .claudeCode, try JSONDecoder().decode(HookEvent.self, from: Data(prompt.utf8)))
    #expect(bench.status.because == .sessions && bench.status.working == 0 && bench.status.attention == 1)
    // What goes on after the prompt has timed out is the better reason.
    _ = bench.model.answer(try ask())
    #expect(bench.status.because == .requests)
    bench.work()
    #expect(bench.status.because == .sessions)
}

@Test @MainActor func theStatusSaysWhatANewRequestWouldBeTold() throws {
    // An agent reads the status before a long job, also when nothing is held.
    let bench = Bench()
    #expect(bench.status.refuses == nil)
    bench.reader.next = PowerReading(source: .battery, percent: 15)
    bench.model.refresh()
    #expect(bench.status.because == .nothingToDo)
    #expect(bench.status.refuses == .floor)
    bench.reader.next = PowerReading(source: .ac, percent: 15)
    bench.model.refresh()
    bench.model.intent = .stop
    #expect(bench.status.refuses == .off)
    bench.model.startManualHold(for: 600)
    #expect(bench.status.because == .on)
    #expect(bench.status.refuses == .off, "Off comes back when On ends")
}

@Test @MainActor func whetherSomebodyListensIsAskedAndNotRemembered() throws {
    let bench = Bench()
    bench.listener.bindsLater = true
    try bench.model.startMonitoring(interval: 3_600, version: "test")
    bench.model.refresh()
    #expect(!bench.status.listening)
    // Bound since then, and the next tick is half a minute away.
    bench.listener.isReady = true
    #expect(bench.status.listening, "a reader that got an answer was told that nobody listens")
}

@Test @MainActor func theStatusIsRightBeforeTheFirstTick() throws {
    let bench = Bench()
    try bench.model.startMonitoring(interval: 3_600, version: "test")
    #expect(bench.status.listening, "a reader that got an answer was told that nobody listens")
    #expect(bench.status.hookHealth == .wired)
}

// MARK: - An agent asks

private let alive = ProcIdentity(pid: 41, startedAtSeconds: 7, startedAtMicroseconds: 8)

private func ask(_ id: String = "a", for seconds: Int = 600, pid: Int32? = nil, caller: Int32? = nil,
                 because reason: String = "release build") throws -> ControlRequest {
    .hold(try LeaseRequest(id: id, holder: "Codex", reason: reason, seconds: seconds, pid: pid, caller: caller))
}

@Test @MainActor func theModelIsWhatAnswersARequest() throws {
    let bench = Bench()
    try bench.model.startMonitoring(interval: 3_600, version: "test")
    let request = try ask()
    let handler = try #require(bench.listener.answer)
    #expect(handler(request) == .granted(id: "a", seconds: 600, lidCausesSleep: true))
    #expect(bench.model.isServing)
}

@Test @MainActor func aGrantedRequestHoldsAtOnceAndEndsOnTime() throws {
    let bench = Bench()
    #expect(bench.model.answer(try ask()) == .granted(id: "a", seconds: 600, lidCausesSleep: true))
    #expect(bench.model.isServing)
    #expect(bench.status.because == .requests)
    #expect(bench.status.working == 0, "a request is not a session")

    bench.clock.now += 540
    #expect(bench.status.leases == [.init(id: "a", holder: "Codex", reason: "release build", secondsLeft: 60)])
    bench.model.refresh()
    #expect(bench.model.isServing)
    bench.clock.now += 60
    bench.model.refresh()
    #expect(!bench.model.isServing)
    #expect(bench.status.leases.isEmpty)
}

@Test @MainActor func theTimeOfARequestRunsWhileTheMacSleeps() throws {
    // Named bug this catches: on the clock that stops with the Mac, a request goes
    // on past the time that its caller and the panel were told.
    let bench = Bench()
    _ = bench.model.answer(try ask(for: 600))
    bench.clock.sleep(540)
    #expect(bench.status.leases.map(\.secondsLeft) == [60])
    bench.clock.sleep(60)
    bench.model.refresh()
    #expect(!bench.model.isServing)
    #expect(bench.status.leases.isEmpty)

    _ = bench.model.answer(try ask("b"))
    bench.model.revokeLease("b")
    bench.clock.sleep(3_540)
    #expect(bench.model.answer(try ask("c")) == .refused(.paused, seconds: 60))
    bench.clock.sleep(60)
    #expect(bench.model.answer(try ask("c")) == .granted(id: "c", seconds: 600, lidCausesSleep: true))
}

@Test @MainActor func anExtensionIsAnsweredWithTheTimeThatIsLeft() throws {
    let bench = Bench()
    _ = bench.model.answer(try ask(for: 600))
    bench.clock.now += 100
    #expect(bench.model.answer(try ask(for: 60)) == .granted(id: "a", seconds: 500, lidCausesSleep: true))
}

@Test @MainActor func releasingLetsTheMacGoAtOnce() throws {
    let bench = Bench()
    _ = bench.model.answer(try ask())
    #expect(bench.model.answer(.release(id: "a")) == .released)
    #expect(!bench.model.isServing)
    #expect(bench.model.answer(.release(id: "a")) == .unknown)
}

@Test @MainActor func grantedIsNeverSaidWhileMacOSRefuses() throws {
    let bench = Bench()
    bench.holder.refuses = true
    #expect(bench.model.answer(try ask()) == .refused(.notHeld))
    bench.holder.refuses = false
    bench.model.refresh()
    #expect(!bench.model.isServing, "a request that was refused holds the Mac later")
}

@Test @MainActor func offEndsEveryRequestAndRefusesTheNext() throws {
    let bench = Bench()
    _ = bench.model.answer(try ask("a"))
    _ = bench.model.answer(try ask("b"))
    bench.model.intent = .stop
    #expect(!bench.model.isServing)
    #expect(bench.model.answer(try ask()) == .refused(.off))
    bench.model.intent = .auto
    #expect(!bench.model.isServing, "Off paused the requests instead of ending them")
}

@Test @MainActor func underOnThePositionBelowDecides() throws {
    let bench = Bench()
    bench.model.startManualHold(for: 600)
    #expect(bench.model.answer(try ask(for: 900)) == .granted(id: "a", seconds: 900, lidCausesSleep: true))
    bench.clock.now += 600
    bench.model.refresh()
    #expect(bench.model.intent == .auto)
    #expect(bench.model.isServing, "the request ended with On")

    bench.model.intent = .stop
    bench.model.startManualHold(for: 600)
    #expect(bench.model.answer(try ask()) == .refused(.off))
}

@Test @MainActor func theFloorEndsEveryRequestForGood() throws {
    let bench = Bench()
    bench.reader.next = PowerReading(source: .battery, percent: 16)
    _ = bench.model.answer(try ask())
    #expect(bench.model.isServing)
    bench.reader.next = PowerReading(source: .battery, percent: 15)
    bench.model.refresh()
    #expect(!bench.model.isServing)
    #expect(bench.model.answer(try ask("b")) == .refused(.floor, charge: 15, floor: 15))

    bench.reader.next = PowerReading(source: .ac, percent: 15)
    bench.model.refresh()
    #expect(!bench.model.isServing, "a charger brought back a request that was over")
}

@Test @MainActor func theFloorIsReadWhenSomebodyAsksAndNotOnlyOnTheTick() throws {
    let bench = Bench()
    bench.model.refresh()
    bench.reader.next = PowerReading(source: .battery, percent: 12)
    #expect(bench.model.answer(try ask()) == .refused(.floor, charge: 12, floor: 15))
}

@Test @MainActor func oneUnknownReadingEndsNoRequest() throws {
    let bench = Bench()
    _ = bench.model.answer(try ask())
    bench.reader.next = PowerReading(source: .unknown, percent: nil)
    bench.model.refresh()
    #expect(!bench.model.isServing)
    #expect(bench.model.answer(try ask("b")) == .refused(.unknownPower))
    bench.reader.next = PowerReading(source: .ac, percent: 80)
    bench.model.refresh()
    #expect(bench.model.isServing)
}

// MARK: - The process that asked

@Test @MainActor func aRequestEndsWithItsProcess() throws {
    let bench = Bench()
    bench.processes.running = [41: alive]
    _ = bench.model.answer(try ask(pid: 41))
    bench.model.refresh()
    #expect(bench.model.isServing)

    // The number is in use again, by somebody else.
    bench.processes.running = [41: ProcIdentity(pid: 41, startedAtSeconds: 9, startedAtMicroseconds: 8)]
    bench.model.refresh()
    #expect(!bench.model.isServing)
}

@Test @MainActor func theAnswerNamesTheProcessThatTheRequestEndsWith() throws {
    let bench = Bench()
    let server = ProcIdentity(pid: 50, startedAtSeconds: 1, startedAtMicroseconds: 1)
    bench.processes.running = [41: alive, 50: server]
    #expect(bench.model.answer(try ask("a", pid: 41, caller: 50))
            == .granted(id: "a", seconds: 600, pid: 41, lidCausesSleep: true))
    #expect(bench.model.answer(try ask("b", caller: 50)) == .granted(id: "b", seconds: 600, pid: 50, lidCausesSleep: true))
    // Asked again without the process, it still waits for the build.
    #expect(bench.model.answer(try ask("a", caller: 50)) == .granted(id: "a", seconds: 600, pid: 41, lidCausesSleep: true))
    #expect(bench.model.answer(try ask("a", pid: 50)) == .refused(.taken))

    // The agent goes and the build goes on.
    bench.processes.running = [41: alive]
    bench.model.refresh()
    #expect(bench.status.leases.map(\.id) == ["a"])
}

@Test @MainActor func aProcessThatBecameAnotherUsersIsStillThere() throws {
    // A script asks for itself and then runs `exec sudo`. The number stays, and
    // the kernel no longer says when it started.
    let bench = Bench()
    bench.processes.running = [41: alive]
    _ = bench.model.answer(try ask(pid: 41))
    bench.processes.running = [:]
    bench.processes.foreign = [41]
    bench.model.refresh()
    #expect(bench.model.isServing)
    bench.processes.foreign = []
    bench.model.refresh()
    #expect(!bench.model.isServing)
}

@Test @MainActor func aProcessThatIsNotThereMakesTheRequestInvalid() throws {
    let bench = Bench()
    #expect(bench.model.answer(try ask(caller: 41)) == .invalid("There is no process 41 of yours."))
    #expect(bench.model.answer(try ask(pid: 41)) == .invalid("There is no process 41 of yours."))
    #expect(bench.status.leases.isEmpty)
}

@Test @MainActor func theMacIsLetGoWhenTheAgentIsKilled() {
    // The agent sends no last event, and its call would hold the Mac for hours.
    let bench = Bench()
    let agent = ProcIdentity(pid: 41, startedAtSeconds: 5, startedAtMicroseconds: 6)
    bench.processes.running = [41: agent]
    for name in ["UserPromptSubmit", "PreToolUse"] {
        var event = hook(name)
        event.process = agent
        bench.model.ingest(from: .claudeCode, event)
    }
    bench.model.refresh()
    #expect(bench.model.isServing)

    bench.processes.running = [:]
    bench.model.refresh()
    #expect(!bench.model.isServing)
    #expect(bench.model.sessions.map(\.state) == [.done])
}

// MARK: - What the user sees and can do

@Test @MainActor func everyRequestIsARowWithItsReasonAndItsEnd() throws {
    let bench = Bench()
    _ = bench.model.answer(try ask("a", for: 600))
    _ = bench.model.answer(try ask("b", for: 7_200, because: "tests"))
    let ends = [10_600, 17_200].map { ClockTime.text(Date(timeIntervalSince1970: $0)) }
    #expect(bench.model.leaseRows == [
        LeaseRow(id: "a", what: "Codex: release build", until: "until \(ends[0])"),
        LeaseRow(id: "b", what: "Codex: tests", until: "until \(ends[1])"),
    ])
    // Room for three at two lines each, and not for sixteen.
    #expect((120...260).contains(LeaseRowsView.maximumListHeight))
}

@Test @MainActor func revokeEndsOneAndSaysHowLongItRefuses() throws {
    let bench = Bench()
    _ = bench.model.answer(try ask("a"))
    _ = bench.model.answer(try ask("b"))
    #expect(bench.model.requestsPaused == nil)

    bench.model.revokeLease("a")
    #expect(bench.model.leaseRows.map(\.id) == ["b"])
    let end = ClockTime.text(Date(timeIntervalSince1970: 13_600))
    #expect(bench.model.requestsPaused == "Agent requests paused until \(end)")
    bench.clock.now += 60
    #expect(bench.model.answer(try ask("c")) == .refused(.paused, seconds: 3_540))
    #expect(bench.status.requestsPausedFor == 3_540)

    bench.model.allowRequests()
    #expect(bench.model.requestsPaused == nil)
    #expect(bench.model.answer(try ask("c")) == .granted(id: "c", seconds: 600, lidCausesSleep: true))

    bench.model.revokeLease("b")
    bench.model.revokeLease("c")
    #expect(!bench.model.isServing, "the last request was revoked and the Mac is still held")
}

@Test @MainActor func theLineAboutThePauseGoesWhenThePauseIsOver() throws {
    let bench = Bench()
    _ = bench.model.answer(try ask())
    bench.model.revokeLease("a")
    bench.clock.now += 3_600
    bench.model.refresh()
    #expect(bench.model.requestsPaused == nil)
    #expect(bench.status.requestsPausedFor == nil)
}

// MARK: - Room for the work

@Test @MainActor func theOfferNeedsAnAgentThatWorksOrAsked() throws {
    let bench = Bench()
    bench.model.refresh()
    bench.clock.now += 600
    bench.model.refresh()
    #expect(bench.room.offer == nil, "nobody needs the memory")
    #expect(bench.status.appsToQuit == nil && !bench.model.hasOffer)
    bench.work()
    #expect(bench.room.offer == .quit([bench.desk.music, bench.desk.builder]))
    #expect(bench.status.appsToQuit == 2 && bench.model.hasOffer)
    bench.model.ingest(from: .claudeCode, hook("Stop"))
    #expect(bench.room.offer == nil)
    _ = bench.model.answer(try ask())
    #expect(bench.room.offer == .quit([bench.desk.music, bench.desk.builder]))
}

@Test @MainActor func theIconAlsoShowsTheOfferToOpenTheAppsAgain() async {
    let bench = Bench()
    bench.model.refresh()
    bench.clock.now += 600
    bench.work()
    await bench.room.quit()?.value
    #expect(!bench.model.hasOffer, "the agent works, and nothing waits for a click")
    bench.model.ingest(from: .claudeCode, hook("Stop"))
    bench.clock.now += 300
    bench.model.refresh()
    #expect(bench.model.hasOffer)
    #expect(bench.status.appsToQuit == nil, "an agent has nothing to ask the user for")
}

@Test @MainActor func anAppWhoseWorkAnAgentAskedForIsNotOffered() throws {
    let bench = Bench()
    bench.processes.running = [41: alive]
    bench.model.refresh()
    bench.clock.now += 600
    _ = bench.model.answer(try ask(pid: 41))
    #expect(bench.room.offer == .quit([bench.desk.music]))
}

@Test @MainActor func goingToAnAppTakesItOutOfTheOffer() {
    let bench = Bench()
    bench.model.refresh()
    bench.clock.now += 599
    bench.model.applicationCameToFront(bench.desk.music.pid)
    bench.clock.now += 1
    bench.work()
    #expect(bench.room.offer == .quit([bench.desk.builder]))
}

@MainActor
@Test func aConversationThatGoesOnElsewhereLeavesNoWorkOfAKilledAgent() {
    // Named bug this catches: the agent is killed inside a long call, and the
    // conversation is opened again before the next tick. The new process says
    // nothing about the call, so the Mac was held for it for hours.
    let bench = Bench()
    let first = ProcIdentity(pid: 41, startedAtSeconds: 5, startedAtMicroseconds: 6)
    let next = ProcIdentity(pid: 42, startedAtSeconds: 9, startedAtMicroseconds: 6)
    func event(_ name: String, from process: ProcIdentity, call: String? = nil) -> HookEvent {
        var event = HookEvent(hookEventName: name, sessionID: "s", toolUseID: call)
        event.process = process
        return event
    }
    bench.processes.running = [41: first]
    bench.model.ingest(from: .claudeCode, event("UserPromptSubmit", from: first))
    bench.model.ingest(from: .claudeCode, event("PreToolUse", from: first, call: "build"))
    #expect(bench.model.isServing)

    // Both run: the first one keeps its work.
    bench.processes.running = [41: first, 42: next]
    bench.model.ingest(from: .claudeCode, event("SessionStart", from: next))
    #expect(bench.model.isServing)

    bench.processes.running = [42: next]
    bench.model.ingest(from: .claudeCode, event("SessionStart", from: next))
    #expect(!bench.model.isServing)
    #expect(bench.model.sessions.first?.process == next)
}
