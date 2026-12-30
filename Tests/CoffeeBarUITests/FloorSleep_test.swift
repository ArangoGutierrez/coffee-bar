// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import Foundation
import Testing
import CoffeeBarCore
import CoffeeBarPower
@testable import CoffeeBarUI

// What the model does at the battery floor, driven second by second.
//
// `FloorSleepGate_test` proves the rule on its own. This file proves the model
// asks it, shows what it says, and never reaches `requestSleep()` another way.

// MARK: - Doubles

private final class FloorClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 10_000
    func read() -> TimeInterval { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: TimeInterval) { lock.lock(); value += seconds; lock.unlock() }
}

/// Input as a person makes it: a moment on the clock, not an age that a test
/// has to keep up to date.
private final class FakeInput: InputAgeReporting, @unchecked Sendable {
    private let lock = NSLock()
    private let clock: FloorClock
    private var last: TimeInterval?
    init(clock: FloorClock, idleFor idle: TimeInterval) {
        self.clock = clock
        last = clock.read() - idle
    }
    func touch() { let now = clock.read(); lock.lock(); last = now; lock.unlock() }
    func becomeUnreadable() { lock.lock(); last = nil; lock.unlock() }
    func secondsSinceInput() -> TimeInterval? {
        let now = clock.read()
        lock.lock(); defer { lock.unlock() }
        return last.map { now - $0 }
    }
}

@MainActor
private final class RecordingWarning: FloorWarningPresenting {
    private(set) var current: FloorSleepWarning?
    private(set) var shown: [FloorSleepWarning] = []
    private var postpone: (@MainActor () -> Void)?
    func show(_ warning: FloorSleepWarning, postpone: @escaping @MainActor () -> Void) {
        current = warning
        shown.append(warning)
        self.postpone = postpone
    }
    func hide() { current = nil; postpone = nil }
    /// The user clicks the window's only button.
    func clickPostpone() { postpone?() }
}

@MainActor
private final class SleepRequestSpy: SystemSleepRequesting {
    var requests = 0
    var fails = false
    func requestSleep() throws {
        requests += 1
        if fails { throw NSError(domain: "test", code: 1) }
    }
}

private final class FakeReader: PowerReadingProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var next: PowerReading
    init(source: PowerSource, percent: Int?) { next = PowerReading(source: source, percent: percent) }
    func set(source: PowerSource, percent: Int?) {
        lock.lock(); next = PowerReading(source: source, percent: percent); lock.unlock()
    }
    func read() -> PowerReading { lock.lock(); defer { lock.unlock() }; return next }
}

private final class SpyHolder: AssertionHolding, @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    var isHeld: Bool { lock.lock(); defer { lock.unlock() }; return held }
    @discardableResult
    func acquire(displaySleep: Bool) -> Bool { lock.lock(); held = true; lock.unlock(); return true }
    func release() { lock.lock(); held = false; lock.unlock() }
}

private final class NoSettings: SettingsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var switches: [String: Bool] = [:]
    private var lists: [String: [String]] = [:]
    func bool(forKey key: String) -> Bool? { lock.withLock { switches[key] } }
    func setBool(_ value: Bool, forKey key: String) { lock.withLock { switches[key] = value } }
    func integer(forKey key: String) -> Int? { nil }
    func setInteger(_ value: Int, forKey key: String) {}
    func stringArray(forKey key: String) -> [String]? { lock.withLock { lists[key] } }
    func setStringArray(_ value: [String], forKey key: String) { lock.withLock { lists[key] = value } }
}

private final class StubRegistration: RegisteredHelperReporting, @unchecked Sendable {
    private let lock = NSLock()
    private var active: Bool
    init(active: Bool) { self.active = active }
    func set(_ value: Bool) { lock.withLock { active = value } }
    func registeredHelperIsActive() -> Bool { lock.withLock { active } }
}

/// Whether sleep is turned off on this Mac, as the registry says it. The lid says no all
/// the time, as it does with a display in use.
private final class FakeMac: MachineReading, @unchecked Sendable {
    private let lock = NSLock()
    private var isOff: Bool?
    func set(sleepDisabled value: Bool?) { lock.withLock { isOff = value } }
    func sleepDisabled() -> Bool? { lock.withLock { isOff } }
    func lidCausesSleep() -> Bool? { false }
    func pressure() -> MemoryPressure { .normal }
    func loadPerCore() -> Double? { nil }
    func heat() -> MachineHeat { .nominal }
}

/// A helper that answers only when the test says so.
private actor SuspendedRevert: HelperRemovalControlling {
    private var pending: [CheckedContinuation<HelperRevertOutcome, Never>] = []
    func revert() async -> HelperRevertOutcome {
        await withCheckedContinuation { pending.append($0) }
    }
    nonisolated func unregisterHelper() throws {}
    var calls: Int { pending.count }
    func completeFirst() { pending.removeFirst().resume(returning: .reverted(wasArmed: true)) }
    func answerFirst(_ outcome: HelperRevertOutcome) { pending.removeFirst().resume(returning: outcome) }
}

/// A helper that ends the hold at once.
private actor PromptRevert: HelperRemovalControlling {
    private(set) var calls = 0
    func revert() async -> HelperRevertOutcome {
        calls += 1
        return .reverted(wasArmed: true)
    }
    nonisolated func unregisterHelper() throws {}
}

private actor TimeoutGate {
    private var opened = false
    private var pending: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { pending.append($0) }
    }
    func open() {
        opened = true
        let continuations = pending
        pending.removeAll()
        for continuation in continuations { continuation.resume() }
    }
}

@MainActor
private func waitFor(turns: Int = 200, _ predicate: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<turns {
        if await predicate() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

/// What `pmset` says about `SleepDisabled`. `nil` cannot be read.
private final class FakeSleepFlag: SleepHoldReporting, @unchecked Sendable {
    private struct Unreadable: Error {}
    private let lock = NSLock()
    private var disabled: Bool?
    private var asked = 0
    init(disabled: Bool?) { self.disabled = disabled }
    func set(_ value: Bool?) { lock.lock(); disabled = value; lock.unlock() }
    var reads: Int { lock.lock(); defer { lock.unlock() }; return asked }
    func sleepIsDisabled() async throws -> Bool {
        let value = lock.withLock { asked += 1; return disabled }
        guard let value else { throw Unreadable() }
        return value
    }
}

/// A Mac at 10% on battery, under the shipped 15% floor.
@MainActor
private final class FloorRig {
    let clock: FloorClock
    let input: FakeInput
    let sleep = SleepRequestSpy()
    let window = RecordingWarning()
    let settings: NoSettings
    let holder = SpyHolder()
    let flag: FakeSleepFlag
    let reader: FakeReader
    let registration: StubRegistration
    let mac: FakeMac
    let model: ServingModel
    private var elapsed = 0

    init(source: PowerSource = .battery, percent: Int? = 10, idleFor idle: TimeInterval = 400,
         helperIsActive: Bool = false,
         removal: any HelperRemovalControlling = SuspendedRevert(),
         sleepIsDisabled: Bool? = false,
         readsSteadily: Bool = false,
         // Real time, and a busy runner was slower than the 30 s of the app. The tests
         // about the timeout set their own.
         safetyTimeout: TimeInterval = 86_400,
         // What a second launch finds: the same clock, the same Mac and the same store.
         after earlier: FloorRig? = nil, boot: String? = "boot-1") {
        let clock = earlier?.clock ?? FloorClock()
        self.clock = clock
        mac = earlier?.mac ?? FakeMac()
        settings = earlier?.settings ?? NoSettings()
        input = FakeInput(clock: clock, idleFor: idle)
        reader = FakeReader(source: source, percent: percent)
        flag = FakeSleepFlag(disabled: sleepIsDisabled)
        registration = StubRegistration(active: helperIsActive)
        model = ServingModel(
            holder: holder,
            reader: readsSteadily ? SteadyPowerReader(reader, now: { clock.read() }) : reader,
            floorSleep: FloorSleep(sleep: sleep, input: input, warning: window),
            health: HookHealthReader(settingsURL: URL(fileURLWithPath: "/nonexistent")),
            registration: registration, removal: removal,
            sleepHold: flag, settings: settings,
            now: { Date(timeIntervalSince1970: 1_800_000_000 + clock.read()) },
            monotonicNow: { clock.read() }, awakeNow: { clock.read() },
            safetyTimeout: safetyTimeout, machine: mac, bootSession: { boot })
        model.helperFinish = {}
    }

    /// Time passes the way the app sees it: the 30 s refresh always, and the
    /// one-second tick only while the window is up.
    func run(_ seconds: Int) {
        for _ in 0..<seconds {
            clock.advance(1)
            elapsed += 1
            if window.current != nil { model.floorTick() }
            if elapsed % 30 == 0 { model.refresh() }
        }
    }
}

// MARK: - A person at the keyboard

@MainActor
@Test func theFloorReleasesHoldsAtOnceAndDoesNotSleepAPersonWhoIsTyping() {
    // Named bug this catches: audit R2. At the floor the Mac slept at once and
    // again on every wake, so only a charger let the user back in.
    let rig = FloorRig(source: .ac, percent: 10, idleFor: 0)
    rig.model.intent = .serve
    #expect(rig.holder.isHeld, "nothing was held, so nothing below proves a release")

    rig.reader.set(source: .battery, percent: 10)
    rig.model.refresh()
    #expect(!rig.holder.isHeld)
    #expect(!rig.model.isServing)

    for _ in 0..<30 { rig.input.touch(); rig.run(60) }
    #expect(rig.sleep.requests == 0)
    #expect(rig.window.shown.isEmpty)
}

@MainActor
@Test func theFloorReleasesHoldsAtOnceWhileTheHelperIsStillAnswering() async throws {
    // Named bug this catches: the release waited for the helper, up to its whole
    // timeout, on every Mac that has one. The test above has none.
    let removal = SuspendedRevert()
    let timeout = TimeoutGate()
    defer { Task { await timeout.open() } }
    let rig = FloorRig(source: .ac, percent: 10, idleFor: 0, helperIsActive: true, removal: removal)
    rig.model.safetyTimeoutWait = { await timeout.wait() }
    rig.model.intent = .serve
    #expect(rig.holder.isHeld, "nothing was held, so nothing below proves a release")

    rig.reader.set(source: .battery, percent: 10)
    rig.model.refresh()
    #expect(!rig.holder.isHeld)
    #expect(!rig.model.isServing)
    #expect(await waitFor { await removal.calls == 1 }, "the helper was never asked")
    #expect(!rig.holder.isHeld)
}

@MainActor
@Test func anIdleMacIsWarnedAndThenSlept() {
    let rig = FloorRig()
    rig.model.refresh()
    #expect(rig.window.current == FloorSleepWarning(percent: 10, secondsRemaining: 60))
    rig.run(59)
    #expect(rig.window.current?.secondsRemaining == 1)
    #expect(rig.sleep.requests == 0)
    rig.run(1)
    #expect(rig.sleep.requests == 1)
    #expect(rig.window.current == nil)
}

@MainActor
@Test func inputDuringTheCountdownCancelsTheSleepAndThenClosesTheWindow() {
    let rig = FloorRig()
    rig.model.refresh()
    rig.run(40)
    rig.input.touch()
    rig.run(1)
    #expect(rig.window.current == FloorSleepWarning(percent: 10, secondsRemaining: 10, isCancelled: true))
    rig.run(9)
    #expect(rig.window.current == FloorSleepWarning(percent: 10, secondsRemaining: 1, isCancelled: true))
    rig.run(1)
    #expect(rig.window.current == nil)
    rig.run(200)
    #expect(rig.sleep.requests == 0)
}

@MainActor
@Test func thePointerCanReachTheButton() {
    // Named bug this catches: the first pointer move closed the window, so nobody
    // could click the button in it.
    let rig = FloorRig()
    rig.model.refresh()
    rig.run(5)
    for _ in 0..<3 { rig.input.touch(); rig.run(1) }
    #expect(rig.window.current != nil, "the window went before the click")
    rig.window.clickPostpone()
    #expect(rig.window.current == nil)
    // Nobody touches the Mac again. Without the button the next countdown is due
    // after 300 s, and the sleep 60 s later.
    let before = rig.window.shown.count
    rig.run(890)
    #expect(rig.window.shown.count == before, "it came back before the 15 minutes were over")
    #expect(rig.sleep.requests == 0)
    // Asked every 30 s while there is no window.
    rig.run(40)
    #expect(rig.window.shown.count > before)
}

@MainActor
@Test func anUnreadableInputAgeNeverSleepsTheMac() {
    let rig = FloorRig()
    rig.input.becomeUnreadable()
    rig.model.refresh()
    rig.run(3_600)
    #expect(rig.sleep.requests == 0)
    #expect(rig.window.shown.isEmpty)
}

@MainActor
@Test func aWakeDoesNotSleepTheMacAgain() {
    // Hours since the last input, because the Mac was asleep for them.
    let rig = FloorRig(idleFor: 9_999)
    rig.model.systemDidWake()
    #expect(rig.window.current == nil)
    rig.run(299)
    #expect(rig.sleep.requests == 0)
    #expect(rig.window.shown.isEmpty)
    // Still nobody after five minutes: warned, then slept.
    rig.run(120)
    #expect(rig.sleep.requests == 1)
}

// MARK: - The countdown

@MainActor
@Test func aChargerDuringTheCountdownStopsIt() {
    let rig = FloorRig()
    rig.model.refresh()
    rig.run(30)
    rig.reader.set(source: .ac, percent: 10)
    rig.run(1)
    #expect(rig.window.current == nil, "the window outlived the reason for it")
    rig.run(600)
    #expect(rig.sleep.requests == 0)
}

@MainActor
@Test func aChargerIsNotMissedWhileTheBatteryCannotBeRead() {
    // Named bug this catches: the reader answers with the last good reading for
    // a minute. The countdown ran on over it and slept a Mac on its charger.
    let rig = FloorRig(readsSteadily: true)
    rig.model.refresh()
    rig.run(30)
    #expect(rig.window.current != nil)
    rig.reader.set(source: .unknown, percent: nil)
    rig.run(45)
    #expect(rig.sleep.requests == 0, "a remembered reading slept the Mac")
    rig.reader.set(source: .ac, percent: 10)
    rig.run(1)
    #expect(rig.window.current == nil)
    rig.run(600)
    #expect(rig.sleep.requests == 0)
}

@MainActor
@Test func oneFailedReadingDoesNotRestartTheCountdown() {
    let rig = FloorRig(readsSteadily: true)
    rig.model.refresh()
    rig.run(30)
    rig.reader.set(source: .unknown, percent: nil)
    rig.run(3)
    rig.reader.set(source: .battery, percent: 10)
    rig.run(28)
    #expect(rig.sleep.requests == 1)
}

@MainActor
@Test func postponingClosesTheWindowAndTakesNoHold() {
    let rig = FloorRig()
    rig.model.intent = .serve
    rig.model.refresh()
    rig.run(10)
    rig.window.clickPostpone()
    #expect(rig.window.current == nil)
    // The button's own click is input too. Measured without it, so that the
    // postponement alone has to hold.
    rig.run(880)
    #expect(rig.sleep.requests == 0)
    #expect(!rig.holder.isHeld, "the button bought awake time below the floor")
    #expect(!rig.model.isServing)
    rig.run(120)
    #expect(rig.sleep.requests == 1)
}

@MainActor
@Test func offNeverSleepsTheMac() {
    // Named bug this catches: "Off" put the Mac to sleep under somebody's
    // `caffeinate make`, at a floor they had set to stop coffee-bar's own holds.
    let rig = FloorRig()
    rig.model.intent = .stop
    rig.run(3_600)
    #expect(rig.window.shown.isEmpty)
    #expect(rig.sleep.requests == 0)

    rig.model.intent = .auto
    rig.run(61)
    #expect(rig.sleep.requests == 1)
}

@MainActor
@Test(arguments: [false, true])
func turningOffDuringTheCountdownClosesTheWindow(theBatteryIsLost: Bool) {
    let rig = FloorRig(readsSteadily: true)
    rig.run(30)
    #expect(rig.window.current != nil)
    if theBatteryIsLost { rig.reader.set(source: .unknown, percent: nil) }
    rig.model.intent = .stop
    #expect(rig.window.current == nil)
    rig.run(120)
    #expect(rig.sleep.requests == 0)
}

@MainActor
@Test func anOnClickThatTheFloorEndsFromOffStillSleepsTheMac() {
    // The user asked for On, and the floor put the control back on Off. Nobody
    // chose Off for a Mac that coffee-bar kept awake down to its floor.
    let rig = FloorRig(percent: 80)
    rig.model.intent = .stop
    rig.model.intent = .serve
    rig.model.refresh()
    #expect(rig.model.isServing)
    rig.reader.set(source: .battery, percent: 15)
    rig.run(91)
    #expect(rig.model.intent == .stop)
    #expect(rig.sleep.requests == 1)
}

@MainActor
@Test func anOnClickThatTheFloorRefusesInOffDoesNotSleepTheMac() {
    // Named bug this catches: at 12% a click on On that held nothing left the
    // Mac in Off, and put it to sleep a minute later all the same.
    let rig = FloorRig(percent: 12)
    rig.model.intent = .stop
    rig.model.intent = .serve
    #expect(rig.model.intent == .stop)
    #expect(rig.model.suppressionAdvisory != nil, "the click was not refused, so this proves nothing")
    rig.run(3_600)
    #expect(rig.window.shown.isEmpty)
    #expect(rig.sleep.requests == 0)
}

@MainActor
@Test func theSwitchStopsTheSleepAndNotTheRelease() {
    let rig = FloorRig(percent: 80)
    #expect(rig.model.sleepsAtFloor, "the floor protects a laptop that was left alone, unless somebody says no")
    rig.model.intent = .serve
    rig.reader.set(source: .battery, percent: 10)
    rig.run(60)
    #expect(rig.window.current != nil)

    rig.model.sleepsAtFloor = false
    #expect(rig.window.current == nil)
    #expect(rig.settings.bool(forKey: SettingsKey.sleepsAtFloor) == false)
    rig.run(3_600)
    #expect(rig.sleep.requests == 0)
    #expect(!rig.holder.isHeld)
}

@MainActor
@Test func theSwitchIsRememberedAndItsKeyNeverChanges() {
    #expect(SettingsKey.sleepsAtFloor == "sleepsAtFloor")
    let settings = NoSettings()
    settings.setBool(false, forKey: "sleepsAtFloor")
    let model = ServingModel(
        holder: SpyHolder(), reader: FakeReader(source: .ac, percent: 80), floorSleep: nil,
        health: HookHealthReader(settingsURL: URL(fileURLWithPath: "/nonexistent")),
        registration: StubRegistration(active: false), removal: SuspendedRevert(), settings: settings)
    #expect(!model.sleepsAtFloor)
}

@MainActor
@Test func theWarningSaysTheChargeAndTheSeconds() {
    #expect(FloorSleepWarning(percent: 18, secondsRemaining: 60).text
            == "Battery 18%. Sleeping in 60 s")
    // The window opens by itself and has no title bar, so its text has to say
    // whose it is and why it is there.
    #expect(FloorSleepWarning.explanation.contains("coffee-bar"))
    #expect(FloorSleepWarning.explanation.contains("battery floor"))
    #expect(FloorSleepWarning.explanation.contains("Press a key"))
    // Somebody whose `caffeinate` runs has asked for the opposite.
    #expect(FloorSleepWarning.explanation.contains("also when another app keeps it awake"))
}

@Test func aCancelledWarningSaysSoAndWhenItCloses() {
    let warning = FloorSleepWarning(percent: 18, secondsRemaining: 9, isCancelled: true)
    #expect(warning.text == "Battery 18%. Sleep cancelled")
    #expect(warning.detail == "coffee-bar asks again after 5 minutes without input. This closes in 9 s.")
    #expect(FloorSleepWarning(percent: 18, secondsRemaining: 9).detail == FloorSleepWarning.explanation)
}

// MARK: - The real input reading

@Test func onlyTheSessionOnTheScreenCanSayThatNobodyIsHere() {
    // Fast user switching. The other person's keys never reach this session, so
    // its age grows while they type, and coffee-bar would sleep the Mac under
    // them behind a window they cannot see.
    let onConsole = ["kCGSSessionOnConsoleKey": true]
    let switchedOut = ["kCGSSessionOnConsoleKey": false]
    #expect(SystemInputAge.age(400, session: onConsole) == 400)
    #expect(SystemInputAge.age(400, session: switchedOut) == nil)
    // Unknown is not empty: `FloorSleepGate` waits on `nil`.
    #expect(SystemInputAge.age(400, session: [:]) == nil)
    #expect(SystemInputAge.age(400, session: nil) == nil)
}

/// Whether the login session that runs the tests is the one on the screen.
private let isOnTheScreen = (CGSessionCopyCurrentDictionary() as? [String: Any])?[
    "kCGSSessionOnConsoleKey"] as? Bool == true

@Test(.enabled(if: isOnTheScreen, "no login session of this user is on the screen"))
func theRealReadingIsATime() throws {
    // Named bug this catches: a reading that never answers. `FloorSleepGate` waits
    // on `nil`, so the floor would never warn and never put the Mac to sleep.
    let age = try #require(SystemInputAge().secondsSinceInput())
    #expect(age.isFinite && age >= 0)
}

// MARK: - macOS and the helper say no

@MainActor
@Test func aRefusedSleepRequestIsReportedAndWarnsAgain() {
    let rig = FloorRig()
    rig.sleep.fails = true
    rig.model.refresh()
    rig.run(60)
    #expect(rig.sleep.requests == 1)
    #expect(rig.model.sleepRequestError != nil)
    rig.sleep.fails = false
    rig.run(59)
    #expect(rig.sleep.requests == 1, "the retry was not announced for a whole minute")
    rig.run(31)
    #expect(rig.sleep.requests == 2)
    #expect(rig.model.sleepRequestError == nil)
}

@MainActor
@Test func anAcceptedRequestIsNotRepeatedForFiveMinutes() {
    // macOS said yes and the Mac is still running. Named bug this catches: the
    // window comes back every minute for ever.
    let rig = FloorRig()
    rig.model.refresh()
    rig.run(60)
    #expect(rig.sleep.requests == 1)
    rig.run(299)
    #expect(rig.sleep.requests == 1)
    #expect(rig.window.current == nil)
    rig.run(121)
    #expect(rig.sleep.requests == 2)
}

@MainActor
@Test func theCaptionSaysThatTheUsersFloorEndsALidClosedHoldToo() async {
    // Named bug this catches: "on battery it ends at coffee-bar's built-in floor
    // whatever you set here". Somebody who set 50% shut the lid at 60% and lost
    // the hold at 50%, far above the number the window gave them.
    let removal = SuspendedRevert()
    let rig = FloorRig(source: .battery, percent: 45, idleFor: 0, helperIsActive: true, removal: removal)
    rig.model.batteryFloorPercent = 50
    #expect(45 > WatchdogPolicy.default.batteryFloorPercent, "the daemon would end it here by itself")
    #expect(await waitFor { await removal.calls == 1 }, "the helper was not asked, so the old caption was right")

    let note = ServingModel.powerScopeNote
    #expect(note.contains("also ends a lid-closed hold"))
    #expect(!note.contains("whatever you set"))
    #expect(!note.contains("only those"))
}

@MainActor
@Test func aMacWithoutAHelperReportsNoFailure() {
    // Every Homebrew install. Named bug this catches: the panel said "Could not
    // check or release the lid hold" for as long as the charge was low, on
    // builds that can have no helper to ask.
    let rig = FloorRig(helperIsActive: false)
    rig.model.refresh()
    #expect(rig.model.sleepRequestError == nil)
    rig.run(60)
    #expect(rig.sleep.requests == 1)
}

// MARK: - What the user hears about a lid-closed hold

@MainActor
@Test(arguments: [
    (PowerSource.battery, 45 as Int?, 50, "the charge is 45%, and coffee-bar ends it at or below 50%. "
        + "Connect the charger first."),
    // The helper has a floor of its own, which no setting moves.
    (.battery, 12, 10, "the charge is 12%, and coffee-bar ends it at or below 15%. Connect the charger first."),
    (.battery, nil, 15, "coffee-bar cannot read the battery now, and it does not keep a Mac awake then."),
    (.unknown, nil, 15, "coffee-bar cannot read the battery now, and it does not keep a Mac awake then.")])
func aLidHoldThatWouldEndAtOnceIsRefused(source: PowerSource, percent: Int?, floor: Int, why: String) {
    // Named bug this catches: at 45% under a floor of 50% the window promised
    // four hours with the lid shut. The floor ended them within five minutes.
    let rig = FloorRig(source: source, percent: percent, idleFor: 0)
    rig.model.batteryFloorPercent = floor
    #expect(rig.model.lidHoldRefusal() == "Lid-closed mode did not start: " + why)
}

@MainActor
@Test(arguments: [(PowerSource.battery, 51 as Int?), (.ac, 5), (.ac, nil)])
func aLidHoldThatCanLastIsNotRefused(source: PowerSource, percent: Int?) {
    let rig = FloorRig(source: .battery, percent: 5, idleFor: 0)
    rig.model.batteryFloorPercent = 50
    // Changed after the last refresh, so the answer needs a reading of its own.
    rig.reader.set(source: source, percent: percent)
    #expect(rig.model.lidHoldRefusal() == nil)
}

@MainActor
@Test(arguments: [(PowerSource.ac, 80), (.battery, 80), (.battery, 5)])
func aRememberedReadingDoesNotDecideAboutALidHold(source: PowerSource, percent: Int) {
    // Named bug this catches: "Connect the charger first", to somebody who just had,
    // or a hold on battery because a charger was there a minute ago.
    let rig = FloorRig(source: source, percent: percent, idleFor: 0, readsSteadily: true)
    rig.model.refresh()
    rig.reader.set(source: .unknown, percent: nil)
    #expect(rig.model.lidHoldRefusal() == """
        Lid-closed mode did not start: coffee-bar cannot read the battery now, \
        and it does not keep a Mac awake then.
        """)
}

@MainActor
@Test func aLidHoldThatTheFloorEndsIsAnnouncedUntilTheNextOne() async throws {
    // Named bug this catches: the window went on saying "armed for 4 hours" over
    // a Mac that was free to sleep, and the panel said nothing at all.
    let removal = SuspendedRevert()
    let rig = FloorRig(source: .battery, percent: 45, idleFor: 0, helperIsActive: true, removal: removal)
    #expect(rig.model.lidHoldEnded == nil)
    rig.model.batteryFloorPercent = 50
    try #require(await waitFor { await removal.calls == 1 })
    await removal.answerFirst(.reverted(wasArmed: true))
    #expect(await waitFor { rig.model.lidHoldEnded != nil })
    #expect(rig.model.lidHoldEnded == "coffee-bar ended lid-closed mode at 45%.")

    // A charger ends the floor and not the news, and a lost reply is no hold.
    rig.reader.set(source: .ac, percent: 45)
    rig.model.refresh()
    _ = await rig.model.afterReadingTheMac(.unanswered("Nobody answered"))
    #expect(rig.model.lidHoldEnded != nil)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 60))
    #expect(rig.model.lidHoldEnded == nil)
}

@MainActor
@Test func aLidHoldThatTheHelperEndsFirstIsAnnouncedToo() async throws {
    // Named bug this catches: the helper has a floor of its own and looks every
    // five seconds, so it nearly always ends the hold before the app asks. The
    // app heard "nothing was armed" and said nothing.
    let removal = SuspendedRevert()
    let rig = FloorRig(source: .battery, percent: 80, idleFor: 0, helperIsActive: true, removal: removal)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 3_600))
    rig.reader.set(source: .battery, percent: 14)
    rig.model.refresh()
    try #require(await waitFor { await removal.calls == 1 })
    await removal.answerFirst(.reverted(wasArmed: false))
    #expect(await waitFor { rig.model.lidHoldEnded != nil })
    // The helper says that nothing was armed, and not why.
    #expect(rig.model.lidHoldEnded == lidHoldIsOver)
}

private let lidHoldIsOver = """
    Lid-closed mode has ended. It ends when its time is up, when the battery runs low or cannot be read, \
    when the Mac gets too hot, and when somebody turns sleep on again.
    """

@MainActor
@Test func aLidHoldWhoseTimeIsUpIsAnnouncedOnceTheMacSaysSo() async {
    // Named bug this catches: "its time was up", without a look at the Mac. The lid
    // was shut, the battery had ended the hold hours before, or it had not ended.
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: true)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 60))
    rig.clock.advance(59)
    rig.model.refresh()
    #expect(rig.flag.reads == 0)
    // The helper looks every five seconds, so the hold may outlive its time a little.
    rig.clock.advance(1)
    rig.model.refresh()
    #expect(await waitFor { rig.flag.reads == 1 })
    #expect(rig.model.lidHoldEnded == nil)

    // A hook event refreshes too, and `pmset` runs as a child.
    for _ in 0..<5 { rig.model.refresh() }
    #expect(!(await waitFor(turns: 5) { rig.flag.reads > 1 }))
    rig.flag.set(false)
    rig.clock.advance(30)
    rig.model.refresh()
    #expect(await waitFor { rig.model.lidHoldEnded != nil })
    #expect(rig.model.lidHoldEnded == lidHoldIsOver)
}

private let sleepStayedOff = """
    The time of lid-closed mode was up, but sleep stayed turned off on this Mac. \
    To turn sleep on again: sudo pmset -a disablesleep 0
    """
private let sleepIsUnread = """
    The time of lid-closed mode was up, but coffee-bar could not read whether sleep is still turned off.
    """

@MainActor
@Test(arguments: [(true, sleepStayedOff), (nil, sleepIsUnread)] as [(Bool?, String)])
func aLidHoldThatOutlivesItsTimeIsReportedUntilItIsOver(sleepIsDisabled: Bool?, line: String) async {
    // The helper cannot restore sleep, or was switched off under Login Items. Named
    // bug this catches: the line told the user for a day to repair what they had
    // repaired, and one failed `pmset` after a wake ended the watch without a word.
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: sleepIsDisabled)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 60))
    rig.clock.advance(121)
    rig.model.refresh()
    #expect(await waitFor { rig.model.lidHoldEnded == line })

    rig.flag.set(false)
    rig.clock.advance(30)
    rig.model.refresh()
    #expect(await waitFor { rig.model.lidHoldEnded == lidHoldIsOver })
    let reads = rig.flag.reads
    rig.clock.advance(30)
    rig.model.refresh()
    #expect(!(await waitFor(turns: 5) { rig.flag.reads > reads }))
}

@MainActor
@Test func aLidHoldThatNeverEndsIsReportedForADay() async {
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: true)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 60))
    rig.clock.advance(121)
    rig.model.refresh()
    #expect(await waitFor { rig.model.lidHoldEnded == sleepStayedOff })
    // The second report is about the same thing, so the day goes on.
    rig.clock.advance(43_200)
    rig.model.refresh()
    #expect(await waitFor { rig.flag.reads == 2 })
    rig.clock.advance(43_201)
    rig.model.refresh()
    #expect(rig.model.lidHoldEnded == nil)
    rig.clock.advance(30)
    rig.model.refresh()
    #expect(!(await waitFor(turns: 5) { rig.flag.reads > 2 || rig.model.lidHoldEnded != nil }))
}

@MainActor
@Test(arguments: [HelperRevertOutcome.reverted(wasArmed: true), .unanswered("Nobody answered")])
func aLidHoldThatTheUserEndsAfterItsTimeIsNoLongerReported(answer: HelperRevertOutcome) async throws {
    let removal = SuspendedRevert()
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, removal: removal, sleepIsDisabled: true)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 60))
    rig.clock.advance(121)
    rig.model.refresh()
    try #require(await waitFor { rig.model.lidHoldEnded == sleepStayedOff })
    let ended = Task { await rig.model.endLidHold() }
    try #require(await waitFor { await removal.calls == 1 })
    rig.flag.set(false)
    await removal.answerFirst(answer)
    _ = await ended.value
    #expect(rig.model.lidHoldEnded == nil)
}

@MainActor
@Test func theFloorDoesNotSayThatSleepIsBackWhenItIsNot() async throws {
    // The helper has nothing armed, and something else keeps sleep turned off.
    let removal = SuspendedRevert()
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, removal: removal, sleepIsDisabled: true)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 60))
    rig.clock.advance(121)
    rig.model.refresh()
    try #require(await waitFor { rig.model.lidHoldEnded == sleepStayedOff })
    rig.reader.set(source: .battery, percent: 10)
    rig.model.refresh()
    try #require(await waitFor { await removal.calls == 1 })
    await removal.answerFirst(.reverted(wasArmed: false))
    #expect(!(await waitFor(turns: 20) { rig.model.lidHoldEnded != sleepStayedOff }))
}

@MainActor
@Test func aLidHoldThatEndsEarlyIsAnnouncedOnceTheMacSaysSo() async {
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: true)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 3_600))
    // `pmset` runs as a child, so nobody asks it while the registry says that sleep is off.
    for isOff in [true, nil] as [Bool?] {
        rig.mac.set(sleepDisabled: isOff)
        rig.model.refresh()
    }
    #expect(rig.flag.reads == 0)
    // The two readings disagree, so nothing is known to have ended.
    rig.mac.set(sleepDisabled: false)
    rig.model.refresh()
    #expect(await waitFor { rig.flag.reads == 1 })
    #expect(rig.model.lidHoldEnded == nil)

    rig.flag.set(false)
    rig.clock.advance(30)
    rig.model.refresh()
    #expect(await waitFor { rig.model.lidHoldEnded != nil })
    #expect(rig.model.lidHoldEnded == lidHoldIsOver)
}

@MainActor
@Test func aLidHoldThatTheUserEndsIsNoNews() async throws {
    let removal = SuspendedRevert()
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, removal: removal)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 3_600))
    let line = Task { await rig.model.endLidHold() }
    try #require(await waitFor { await removal.calls == 1 })
    // The helper has turned sleep on again, and its answer is still on its way.
    rig.mac.set(sleepDisabled: false)
    rig.model.refresh()
    await removal.answerFirst(.reverted(wasArmed: true))
    _ = await line.value
    rig.clock.advance(3_600)
    rig.model.refresh()
    #expect(!(await waitFor(turns: 5) { rig.model.lidHoldEnded != nil }))
}

@MainActor
@Test func aLidHoldThatCouldNotBeEndedIsStillExpected() async throws {
    let removal = SuspendedRevert()
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, removal: removal, sleepIsDisabled: true)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 60))
    let line = Task { await rig.model.endLidHold() }
    try #require(await waitFor { await removal.calls == 1 })
    await removal.answerFirst(.refused("busy"))
    _ = await line.value
    rig.flag.set(false)
    rig.clock.advance(60)
    rig.model.refresh()
    #expect(await waitFor { rig.model.lidHoldEnded == lidHoldIsOver })
}

@MainActor
@Test(arguments: [HelperRevertOutcome.reverted(wasArmed: true), .unanswered("Nobody answered")])
func removingTheHelperIsNoNewsOfItsHold(answer: HelperRevertOutcome) async throws {
    let removal = SuspendedRevert()
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, removal: removal)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 60))
    let removed = Task { await rig.model.removeRegisteredHelper() }
    try #require(await waitFor { await removal.calls == 1 })
    await removal.answerFirst(answer)
    #expect(await removed.value == .removed)
    rig.clock.advance(60)
    rig.model.refresh()
    #expect(!(await waitFor(turns: 5) { rig.model.lidHoldEnded != nil }))
}

@MainActor
@Test func theNewsOfAnEndedLidHoldIsGoneADayLater() async throws {
    let removal = SuspendedRevert()
    let rig = FloorRig(idleFor: 0, helperIsActive: true, removal: removal)
    rig.model.refresh()
    try #require(await waitFor { await removal.calls == 1 })
    await removal.answerFirst(.reverted(wasArmed: true))
    #expect(await waitFor { rig.model.lidHoldEnded != nil })
    rig.reader.set(source: .ac, percent: 80)
    rig.clock.advance(86_000)
    rig.model.refresh()
    #expect(rig.model.lidHoldEnded != nil)
    rig.clock.advance(500)
    rig.model.refresh()
    #expect(rig.model.lidHoldEnded == nil)
}

@MainActor
@Test func aFloorThatFoundNoLidHoldAnnouncesNone() async throws {
    let removal = SuspendedRevert()
    let rig = FloorRig(idleFor: 0, helperIsActive: true, removal: removal)
    var completions = 0
    rig.model.onSafetyCompletion = { completions += 1 }
    rig.model.refresh()
    try #require(await waitFor { await removal.calls == 1 })
    await removal.answerFirst(.reverted(wasArmed: false))
    #expect(await waitFor { completions == 1 })
    #expect(rig.model.lidHoldEnded == nil)
}

@MainActor
@Test func anUnreadableBatteryIsNamedAsTheReason() async throws {
    let removal = SuspendedRevert()
    let rig = FloorRig(source: .unknown, percent: nil, idleFor: 0, helperIsActive: true, removal: removal)
    rig.model.refresh()
    try #require(await waitFor { await removal.calls == 1 })
    await removal.answerFirst(.reverted(wasArmed: true))
    #expect(await waitFor { rig.model.lidHoldEnded != nil })
    #expect(rig.model.lidHoldEnded == "coffee-bar ended lid-closed mode, because it cannot read the battery.")
}

private let turnSleepOn = "To turn sleep on again: sudo pmset -a disablesleep 0"

/// What the helper answered, whether sleep is turned off then, and the line.
private let endings: [(HelperRevertOutcome, Bool?, String)] = [
    (.reverted(wasArmed: true), false, "Lid-closed mode has ended. The Mac sleeps when you close the lid."),
    (.reverted(wasArmed: true), true, """
        Lid-closed mode has ended, but sleep is still turned off on this Mac. Something else did that. \(turnSleepOn)
        """),
    (.reverted(wasArmed: true), nil,
     "Lid-closed mode has ended, but coffee-bar could not read whether sleep is still turned off."),
    (.reverted(wasArmed: false), false, "Lid-closed mode was not on."),
    (.reverted(wasArmed: false), true, """
        Lid-closed mode was not on, but sleep is still turned off on this Mac. Something else did that. \(turnSleepOn)
        """),
    (.reverted(wasArmed: false), nil,
     "Lid-closed mode was not on, but coffee-bar could not read whether sleep is still turned off."),
    (.refused("busy"), true, "Lid-closed mode did not end: busy. Try again. \(turnSleepOn)"),
    (.unanswered("Nobody answered"), false,
     "The Mac sleeps when you close the lid. But the helper did not confirm it: Nobody answered."),
    (.unanswered("Nobody answered."), nil, """
        Lid-closed mode did not end: Nobody answered. coffee-bar could not read whether sleep is still turned off.
        """)
]

@MainActor
@Test(arguments: endings)
func theUserCanEndALidHoldAndReadsWhatCameOfIt(
    answer: HelperRevertOutcome, sleepIsDisabled: Bool?, says: String) async throws {
    let removal = SuspendedRevert()
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, removal: removal,
                       sleepIsDisabled: sleepIsDisabled)
    let line = Task { await rig.model.endLidHold() }
    try #require(await waitFor { await removal.calls == 1 })
    await removal.answerFirst(answer)
    #expect(await line.value == says)
}

@MainActor
@Test func aLidHoldLeftWithoutItsHelperIsReportedAtTheFloor() async {
    // Named bug this catches: switched off under Login Items, the helper took
    // its hold with it into silence. Sleep stayed off, and at the floor the app
    // had nobody to ask and said so to nobody.
    let rig = FloorRig(idleFor: 0, helperIsActive: false, sleepIsDisabled: true)
    rig.model.refresh()
    #expect(await waitFor { rig.model.sleepRequestError != nil })
    #expect(rig.model.sleepRequestError == """
        Sleep is turned off on this Mac, so it stays awake whatever coffee-bar does. \
        To turn sleep on again: sudo pmset -a disablesleep 0
        """)
    // `pmset` runs as a child, so not on every pass.
    for _ in 0..<5 { rig.clock.advance(30); rig.model.refresh() }
    #expect(rig.flag.reads == 1)

    rig.flag.set(false)
    rig.clock.advance(300)
    rig.model.refresh()
    #expect(await waitFor { rig.model.sleepRequestError == nil })
}

@MainActor
@Test func aHelperThatIsBackTakesTheLineAboutItsHoldAway() async throws {
    // Named bug this catches: the helper was switched on again and ended its
    // hold, and the panel went on saying that sleep is turned off.
    let removal = SuspendedRevert()
    let rig = FloorRig(idleFor: 0, helperIsActive: false, removal: removal, sleepIsDisabled: true)
    rig.model.refresh()
    #expect(await waitFor { rig.model.sleepRequestError != nil })
    rig.registration.set(true)
    rig.clock.advance(300)
    rig.model.refresh()
    try #require(await waitFor { await removal.calls == 1 })
    rig.flag.set(false)
    await removal.answerFirst(.reverted(wasArmed: true))
    #expect(await waitFor { rig.model.lidHoldEnded != nil })
    #expect(rig.model.sleepRequestError == nil)
}

@MainActor
@Test func aHungHelperDoesNotBlockSleep() async {
    let rig = FloorRig(helperIsActive: true, safetyTimeout: 0.01)
    rig.model.refresh()
    #expect(await waitFor { rig.model.sleepRequestError != nil })
    #expect(rig.model.sleepRequestError == "The lid hold did not respond.")
    rig.run(61)
    #expect(rig.sleep.requests == 1)
}

@MainActor
@Test func hungHelpersStayBounded() async throws {
    // Each retry leaves a task waiting on a helper that never answers.
    let removal = SuspendedRevert()
    let rig = FloorRig(idleFor: 0, helperIsActive: true, removal: removal, safetyTimeout: 0.01)
    var completions = 0
    rig.model.onSafetyCompletion = { completions += 1 }
    for round in 1...4 {
        rig.input.touch()
        rig.clock.advance(61)
        rig.model.refresh()
        #expect(await waitFor { completions >= round })
    }
    #expect(await removal.calls == 2, "a helper that never answers was asked without limit")
    #expect(rig.sleep.requests == 0)
}

@MainActor
@Test func aHelperThatAnswersLateIsAskedAgain() async throws {
    // Two answers that come after their timeout. Named bug this catches: the
    // slot of a late answer is never given back, so after two of them the app
    // stops asking until it is started again.
    let removal = SuspendedRevert()
    let rig = FloorRig(idleFor: 0, helperIsActive: true, removal: removal, safetyTimeout: 0.01)
    var completions = 0
    rig.model.onSafetyCompletion = { completions += 1 }
    for round in 1...2 {
        rig.input.touch()
        rig.clock.advance(61)
        rig.model.refresh()
        try #require(await waitFor { completions == round })
    }
    #expect(await removal.calls == 2)
    await removal.completeFirst()
    await removal.completeFirst()
    try #require(await waitFor { completions == 4 }, "the late answers never arrived")

    rig.input.touch()
    rig.clock.advance(61)
    rig.model.refresh()
    #expect(await waitFor { await removal.calls == 1 }, "the helper was not asked again")
}

@MainActor
@Test func aHelperThatAgreedIsAskedAgainAfterFiveMinutes() async throws {
    // The user can arm the mode again while the charge is still under the floor.
    let removal = SuspendedRevert()
    let rig = FloorRig(idleFor: 0, helperIsActive: true, removal: removal)
    var completions = 0
    rig.model.onSafetyCompletion = { completions += 1 }
    rig.model.refresh()
    try #require(await waitFor { await removal.calls == 1 })
    await removal.completeFirst()
    try #require(await waitFor { completions == 1 })

    rig.input.touch()
    rig.clock.advance(299)
    rig.model.refresh()
    // A request that was made is there within a few turns.
    #expect(!(await waitFor(turns: 20) { await removal.calls == 1 }), "asked again before its time")
    rig.input.touch()
    rig.clock.advance(1)
    rig.model.refresh()
    #expect(await waitFor { await removal.calls == 1 }, "a mode armed after the release was never ended")
}

// MARK: - The power reading changes under a revert

@MainActor
@Test func recoveryDuringRevertPreventsSleep() async throws {
    let removal = SuspendedRevert()
    let timeout = TimeoutGate()
    defer { Task { await timeout.open() } }
    let rig = FloorRig(helperIsActive: true, removal: removal)
    rig.model.safetyTimeoutWait = { await timeout.wait() }
    var completions = 0
    rig.model.onSafetyCompletion = { completions += 1 }
    rig.model.refresh()
    try #require(await waitFor { await removal.calls == 1 })
    #expect(rig.window.current == nil, "the countdown began before the lid hold was released")
    rig.reader.set(source: .ac, percent: 80)
    rig.model.refresh()
    await removal.completeFirst()
    #expect(await waitFor { completions == 1 })
    rig.run(600)
    #expect(rig.sleep.requests == 0)
    #expect(rig.window.shown.isEmpty)
}

@MainActor
@Test func aFinishedRevertStartsTheCountdownWithoutWaitingForTheNextRefresh() async throws {
    let removal = SuspendedRevert()
    let timeout = TimeoutGate()
    defer { Task { await timeout.open() } }
    let rig = FloorRig(helperIsActive: true, removal: removal)
    rig.model.safetyTimeoutWait = { await timeout.wait() }
    rig.model.refresh()
    try #require(await waitFor { await removal.calls == 1 })
    await removal.completeFirst()
    #expect(await waitFor { rig.window.current != nil })
}

@MainActor
@Test(arguments: [HelperRevertOutcome.refused("refused"), .unanswered("refused")])
func unknownPowerNeverSleeps(answer: HelperRevertOutcome) async throws {
    let removal = SuspendedRevert()
    let timeout = TimeoutGate()
    defer { Task { await timeout.open() } }
    let rig = FloorRig(source: .unknown, percent: nil, helperIsActive: true, removal: removal)
    rig.model.safetyTimeoutWait = { await timeout.wait() }
    rig.model.refresh()
    try #require(await waitFor { await removal.calls == 1 })
    await removal.answerFirst(answer)
    #expect(await waitFor { rig.model.sleepRequestError == "refused" })
    rig.run(50)
    #expect(rig.sleep.requests == 0)
    #expect(rig.window.shown.isEmpty)
}

@MainActor
@Test func unknownAndFloorTransitionsStartDistinctReleases() async throws {
    let removal = SuspendedRevert()
    let timeout = TimeoutGate()
    defer { Task { await timeout.open() } }
    let rig = FloorRig(source: .unknown, percent: nil, helperIsActive: true, removal: removal)
    rig.model.safetyTimeoutWait = { await timeout.wait() }
    var completions = 0
    rig.model.onSafetyCompletion = { completions += 1 }
    rig.model.refresh()
    try #require(await waitFor { await removal.calls == 1 })
    rig.reader.set(source: .battery, percent: 10)
    rig.model.refresh()
    try #require(await waitFor { await removal.calls == 2 })
    // The answer to the FIRST question must not open the countdown.
    await removal.completeFirst()
    #expect(await waitFor { completions == 1 })
    #expect(rig.window.current == nil)
    await removal.completeFirst()
    #expect(await waitFor { rig.window.current != nil })
    rig.reader.set(source: .unknown, percent: nil)
    rig.model.refresh()
    #expect(rig.window.current == nil)
    #expect(rig.sleep.requests == 0)
}

@MainActor
@Test func unpluggingAgainStartsAWholeNewWarning() {
    let rig = FloorRig()
    rig.model.refresh()
    rig.run(30)
    #expect(rig.window.current?.secondsRemaining == 30)
    rig.reader.set(source: .ac, percent: 10)
    rig.run(3)
    #expect(rig.window.current == nil)
    rig.reader.set(source: .battery, percent: 10)
    rig.model.refresh()
    #expect(rig.window.current?.secondsRemaining == 60)
}

@MainActor
@Test func aChargerConnectedWhileTheHelperAnswersShowsNoWindow() async {
    // The answer arrives between two refreshes, so the reading the model holds
    // is the old one. Named bug this catches: a countdown on a Mac on power.
    let removal = SuspendedRevert()
    let rig = FloorRig(helperIsActive: true, removal: removal)
    rig.model.refresh()
    #expect(await waitFor { await removal.calls == 1 })
    rig.reader.set(source: .ac, percent: 10)
    var completed = false
    rig.model.onSafetyCompletion = { completed = true }
    await removal.completeFirst()
    #expect(await waitFor { completed })
    // One more turn of the main actor, so whatever follows the answer has run.
    try? await Task.sleep(for: .milliseconds(20))
    #expect(rig.window.shown.isEmpty)
}

@MainActor
@Test func theCountdownRunsByItself() async {
    // Every other test here drives the ticks by hand. This one proves that the
    // model does so in the app.
    let rig = FloorRig()
    rig.model.refresh()
    rig.clock.advance(5)
    #expect(await waitFor { rig.window.current?.secondsRemaining == 55 })
    rig.model.postponeFloorSleep()
}

// MARK: - The window

/// A real window nobody sees. Without this, running the tests would show the
/// person at this Mac a countdown to a sleep that is not coming.
@MainActor
private func invisiblePanel(announce: @escaping (String) -> Void = { _ in }) -> FloorWarningPanel {
    _ = NSApplication.shared
    let panel = FloorWarningPanel(announce: announce)
    panel.window.alphaValue = 0
    return panel
}

@Test @MainActor func theWarningWindowDoesNotTakeTheKeyboard() {
    // The window appears while somebody may be typing on another Mac's keyboard,
    // or an agent may be driving this one. It must not take what they type.
    let window = invisiblePanel().window
    #expect(window.styleMask.contains(.nonactivatingPanel))
    #expect(!window.canBecomeKey)
    #expect(!window.canBecomeMain)
    #expect(window.level == .floating)
    // A person in a full-screen editor or on another Space has to see it.
    #expect(window.collectionBehavior.contains(.canJoinAllSpaces))
    #expect(window.collectionBehavior.contains(.fullScreenAuxiliary))
    // A menu-bar application is almost never the active one.
    #expect(!window.hidesOnDeactivate)
    // Never key, so its first click has to reach the button.
    #expect(window.contentView?.acceptsFirstMouse(for: nil) == true)
}

@Test @MainActor func showingTwiceReusesOneWindowAndHideClosesIt() {
    let panel = invisiblePanel()
    let window = panel.window
    panel.show(FloorSleepWarning(percent: 14, secondsRemaining: 60)) {}
    #expect(window.isVisible)
    var postponed = 0
    panel.show(FloorSleepWarning(percent: 14, secondsRemaining: 59)) { postponed += 1 }
    #expect(panel.window === window)
    #expect(window.isVisible)
    // What the real window draws. Every other test sees a double.
    #expect(window.hosting.rootView.warning.secondsRemaining == 59, "the countdown stands still")
    window.hosting.rootView.postpone()
    #expect(postponed == 1, "the window's only button does nothing")
    panel.hide()
    #expect(!window.isVisible)
}

@Test @MainActor func voiceOverHearsTheWarningOncePerCountdown() {
    // One announcement a second would talk over everything else for a minute.
    var heard: [String] = []
    let panel = invisiblePanel { heard.append($0) }
    for second in stride(from: 60, to: 55, by: -1) {
        panel.show(FloorSleepWarning(percent: 14, secondsRemaining: second)) {}
    }
    #expect(heard == ["coffee-bar: Battery 14%. Sleeping in 60 s"])
    panel.hide()
    panel.show(FloorSleepWarning(percent: 12, secondsRemaining: 60)) {}
    #expect(heard == ["coffee-bar: Battery 14%. Sleeping in 60 s",
                      "coffee-bar: Battery 12%. Sleeping in 60 s"])
    panel.hide()
}

@Test @MainActor func voiceOverHearsOnceThatTheSleepIsCancelled() {
    var heard: [String] = []
    let panel = invisiblePanel { heard.append($0) }
    panel.show(FloorSleepWarning(percent: 14, secondsRemaining: 60)) {}
    for second in stride(from: 10, to: 5, by: -1) {
        panel.show(FloorSleepWarning(percent: 14, secondsRemaining: second, isCancelled: true)) {}
    }
    #expect(heard == ["coffee-bar: Battery 14%. Sleeping in 60 s",
                      "coffee-bar: Battery 14%. Sleep cancelled"])
    panel.hide()
}

@Test @MainActor func theButtonStaysWhereItIsWhenTheSleepIsCancelled() {
    // The pointer is on its way to it.
    let window = invisiblePanel().window
    func height(_ warning: FloorSleepWarning) -> CGFloat {
        window.hosting.rootView = FloorWarningView(warning: warning, postpone: {})
        return window.hosting.fittingSize.height
    }
    let counting = height(FloorSleepWarning(percent: 14, secondsRemaining: 60))
    #expect(counting > 80, "nothing was laid out, so nothing below proves a height")
    for second in [10, 1] {
        #expect(height(FloorSleepWarning(percent: 14, secondsRemaining: second, isCancelled: true)) == counting)
    }
}

@Test @MainActor func theWarningWindowSitsInsideTheScreenItIsShownOn() throws {
    let screen = NSRect(x: -1200, y: 300, width: 1200, height: 900)
    let frame = FloorWarningPanel.frame(for: NSSize(width: 300, height: 80), in: screen)
    #expect(screen.contains(frame))
    // Top right, where macOS puts what it wants you to notice.
    #expect(screen.maxX - frame.maxX < 40)
    #expect(screen.maxY - frame.maxY < 40)
}

// MARK: - The other reader of the same input

@MainActor
@Test(arguments: [true, false])
func inputAfterAPermissionPromptIsWhatLetsTheCallHoldOn(someoneIsThere: Bool) {
    // Named bug this catches: a model that never hands the input age to the hold
    // rule. Every approved build would then lose its hold after 15 minutes, with
    // every check on the rule itself green.
    let rig = FloorRig(source: .ac, percent: 80, idleFor: 60)
    rig.model.ingest(from: .claudeCode, HookEvent(hookEventName: "PreToolUse", sessionID: "s1",
                                                  toolName: "Bash", toolUseID: "build"))
    rig.model.ingest(from: .claudeCode, HookEvent(hookEventName: "Notification", sessionID: "s1",
                                                  notification: .permissionPrompt))
    #expect(rig.model.isServing)

    rig.run(10)
    if someoneIsThere { rig.input.touch() }
    rig.run(1800)
    #expect(rig.model.isServing == someoneIsThere)
}

// MARK: - The time left of a lid-closed hold

/// The clock time that the rig shows in this many seconds.
@MainActor
private func clockTime(_ rig: FloorRig, in seconds: TimeInterval) -> String {
    ClockTime.text(Date(timeIntervalSince1970: 1_800_000_000 + rig.clock.read() + seconds))
}

@MainActor
@Test func aLidHoldShowsHowMuchTimeIsLeft() async {
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: true)
    rig.mac.set(sleepDisabled: true)
    #expect(rig.model.lidHoldLeft == nil)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 14_400))
    #expect(rig.model.lidHoldLeft == LidHoldLeft(
        share: 1, text: "4 hours left, until \(clockTime(rig, in: 14_400))", short: "4 h"))

    rig.clock.advance(4_330)
    rig.model.refresh()
    // 2 h 47 min 50 s. Rounded up, because "0 minutes left" is no time to act in.
    #expect(rig.model.lidHoldLeft?.text == "2 hours 48 minutes left, until \(clockTime(rig, in: 10_070))")
    #expect(abs((rig.model.lidHoldLeft?.share ?? 0) - 10_070 / 14_400) < 0.001)

    rig.clock.advance(10_030)
    rig.model.refresh()
    #expect(rig.model.lidHoldLeft?.text == "1 minute left, until \(clockTime(rig, in: 40))")
}

@MainActor
@Test func noTimeIsShownOnceTheLidHoldIsOver() async throws {
    // Time up, and the Mac says so.
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true)
    rig.mac.set(sleepDisabled: true)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 60))
    rig.clock.advance(60)
    rig.model.refresh()
    #expect(rig.model.lidHoldLeft == nil)

    // Somebody turned sleep on again, long before the time was up.
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 3_600))
    try #require(rig.model.lidHoldLeft != nil)
    rig.mac.set(sleepDisabled: false)
    rig.clock.advance(30)
    rig.model.refresh()
    #expect(await waitFor { rig.model.lidHoldEnded != nil })
    #expect(rig.model.lidHoldLeft == nil)

    // The user ended it.
    let removal = SuspendedRevert()
    let other = FloorRig(source: .ac, percent: 80, helperIsActive: true, removal: removal)
    _ = await other.model.afterReadingTheMac(.armed(seconds: 3_600))
    let ended = Task { await other.model.endLidHold() }
    try #require(await waitFor { await removal.calls == 1 })
    await removal.answerFirst(.reverted(wasArmed: true))
    _ = await ended.value
    #expect(other.model.lidHoldLeft == nil)
}

@MainActor
@Test func theTimeLeftIsKnownAfterTheAppStartsAgain() async {
    // Named bug this catches: the helper goes on without the app, and an app that was
    // opened again showed no hold at all.
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: true)
    rig.mac.set(sleepDisabled: true)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 3_600))
    rig.clock.advance(600)
    let later = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: true, after: rig)
    later.model.refresh()
    #expect(later.model.lidHoldLeft?.text == "50 minutes left, until \(clockTime(rig, in: 3_000))")
    #expect(abs((later.model.lidHoldLeft?.share ?? 0) - 3_000 / 3_600) < 0.001)
}

@MainActor
@Test(arguments: [
    // Another boot has another clock, and the mode does not outlive the old one.
    ("boot-2", true, 600.0), (nil, true, 600),
    // Sleep is on, so there is no hold any more.
    ("boot-1", false, 600), ("boot-1", nil, 600),
    ("boot-1", true, 3_700),
] as [(String?, Bool?, TimeInterval)])
func aHoldFromBeforeIsShownOnlyWhileItCanBeTrue(_ boot: String?, _ sleepIsOff: Bool?, _ passed: TimeInterval) async {
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: true)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 3_600))
    rig.clock.advance(passed)
    rig.mac.set(sleepDisabled: sleepIsOff)
    let later = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: sleepIsOff, after: rig, boot: boot)
    later.model.refresh()
    #expect(later.model.lidHoldLeft == nil)
    // Nor is it news. Sleep can be off for another reason by now.
    #expect(!(await waitFor(turns: 5) { later.model.lidHoldEnded != nil }))
}

@MainActor
@Test func aHoldThatTheUserEndedIsNotShownByTheNextLaunch() async throws {
    let removal = SuspendedRevert()
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, removal: removal)
    rig.mac.set(sleepDisabled: true)
    _ = await rig.model.afterReadingTheMac(.armed(seconds: 3_600))
    let ended = Task { await rig.model.endLidHold() }
    try #require(await waitFor { await removal.calls == 1 })
    await removal.answerFirst(.reverted(wasArmed: true))
    _ = await ended.value
    let later = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: true, after: rig)
    later.model.refresh()
    #expect(later.model.lidHoldLeft == nil)
}

@Test func theStoredLidHoldKeepsItsKey() {
    #expect(SettingsKey.lidHold == "lidHold")
}

// MARK: - Asking the helper from two surfaces

@MainActor
private final class Count { var value = 0 }

private let oldHoldIsOver = " The old hold is over, and the Mac sleeps when you close the lid."

/// A Mac on the charger with a lid hold of an hour.
@MainActor
private func armedRig(removal: any HelperRemovalControlling = PromptRevert(),
                      sleepIsDisabled: Bool? = false) async -> FloorRig {
    let rig = FloorRig(source: .ac, percent: 80, helperIsActive: true, removal: removal,
                       sleepIsDisabled: sleepIsDisabled)
    rig.mac.set(sleepDisabled: true)
    await rig.model.askHelper { await rig.model.startLidHold { .armed(seconds: 3_600) } }
    return rig
}

@MainActor
@Test func theLastAnswerOfTheHelperIsTheSameOnBothSurfaces() async {
    // Named bug this catches: End in the panel, and an open window went on saying that
    // the mode is armed.
    let rig = await armedRig()
    #expect(rig.model.helperLine == HelperArmOutcome.armed(seconds: 3_600).statusLine)
    await rig.model.askHelper { await rig.model.endLidHold() }
    #expect(rig.model.helperLine == "Lid-closed mode has ended. The Mac sleeps when you close the lid.")
}

@MainActor
@Test func newsOfTheLidHoldReplacesTheLastAnswer() async {
    // After the answer. "Armed for 1 hour" is not true any more.
    let rig = await armedRig()
    rig.mac.set(sleepDisabled: false)
    rig.clock.advance(30)
    rig.model.refresh()
    #expect(await waitFor { rig.model.lidHoldEnded != nil })
    #expect(rig.model.helperLine == nil)

    // Its time was up, and sleep stayed off.
    let late = await armedRig(sleepIsDisabled: true)
    late.clock.advance(3_600 + 90)
    late.model.refresh()
    #expect(await waitFor { late.model.lidHoldEnded != nil })
    #expect(late.model.helperLine == nil)
}

@MainActor
@Test func anAnswerThatComesAfterTheNewsIsStillShown() async {
    // Named bug this catches: the floor ends the hold while the window takes the helper
    // off, and the reason why the helper stayed was lost.
    let rig = await armedRig()
    await rig.model.askHelper {
        rig.mac.set(sleepDisabled: false)
        rig.clock.advance(30)
        rig.model.refresh()
        #expect(await waitFor { rig.model.lidHoldEnded != nil })
        return "macOS did not remove the helper"
    }
    #expect(rig.model.helperLine == "macOS did not remove the helper")
    #expect(rig.model.lidHoldEnded != nil)
}

@MainActor
@Test func aLineAboutSleepIsGoneOnceTheMacSaysOtherwise() async throws {
    // Named bug this catches: "the Mac sleeps when you close the lid" stayed for a day,
    // also after somebody had turned sleep off with the command.
    let ended = await armedRig()
    await ended.model.askHelper { await ended.model.endLidHold() }
    let failed = await armedRig()
    await failed.model.askHelper { await failed.model.restartLidHold { .refused("The display stayed on") } }
    for rig in [ended, failed] {
        for sleepIsOff in [false, nil] as [Bool?] {
            rig.mac.set(sleepDisabled: sleepIsOff)
            rig.model.refresh()
            #expect(rig.model.helperLine != nil || rig.model.lidHoldEnded != nil)
        }
        rig.mac.set(sleepDisabled: true)
        rig.model.refresh()
        #expect(rig.model.helperLine == nil)
        #expect(rig.model.lidHoldEnded == nil)
    }

    // The other way round: "it stays awake with its lid closed".
    let awake = await armedRig()
    await awake.model.askHelper {
        await awake.model.restartLidHold { awake.flag.set(true); return .unanswered("Nobody answered") }
    }
    awake.model.refresh()
    #expect(awake.model.lidHoldEnded != nil)
    awake.mac.set(sleepDisabled: false)
    awake.model.refresh()
    #expect(awake.model.lidHoldEnded == nil)
}

@MainActor
@Test func theHelperIsAskedOneThingAtATime() async throws {
    // Named bugs this catches: the window takes the helper off while the panel starts the
    // mode again, and a second click asks a second time. And the bar went away at the
    // click on End, before the helper had said anything.
    let removal = SuspendedRevert()
    let rig = await armedRig(removal: removal)
    #expect(!rig.model.helperIsBusy)
    let ending = Task { await rig.model.askHelper { await rig.model.endLidHold() } }
    try #require(await waitFor { await removal.calls == 1 })
    #expect(rig.model.helperIsBusy)
    await rig.model.askHelper { Issue.record("it asked twice"); return "second" }
    #expect(rig.model.helperIsBusy, "the second click ended the wait of the first")
    rig.clock.advance(600)
    rig.model.refresh()
    #expect(rig.model.lidHoldLeft != nil, "the hold is on until the helper says that it is over")
    await removal.answerFirst(.reverted(wasArmed: true))
    await ending.value
    #expect(!rig.model.helperIsBusy)
    #expect(rig.model.lidHoldLeft == nil)
    #expect(rig.model.helperLine?.hasPrefix("Lid-closed mode has ended.") == true)
}

@MainActor
@Test func theStoredHoldStaysUntilTheHelperAnswered() async throws {
    // Named bug this catches: the app is closed while it asks, and the next launch knows
    // nothing of a hold that is still on.
    let removal = SuspendedRevert()
    let rig = await armedRig(removal: removal, sleepIsDisabled: true)
    let ending = Task { await rig.model.askHelper { await rig.model.endLidHold() } }
    try #require(await waitFor { await removal.calls == 1 })
    let later = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: true, after: rig)
    later.model.refresh()
    #expect(later.model.lidHoldLeft != nil)
    rig.flag.set(false)
    await removal.answerFirst(.reverted(wasArmed: true))
    await ending.value
    let last = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: true, after: rig)
    last.model.refresh()
    #expect(last.model.lidHoldLeft == nil)
}

@MainActor
@Test func aStoredHoldThatWasFoundToBeOverDoesNotComeBack() async {
    // Named bug this catches: the hold ended while the app was closed, somebody armed one
    // with the command later, and the next launch gave that one the time of the old one.
    let rig = await armedRig(sleepIsDisabled: true)
    rig.mac.set(sleepDisabled: false)
    let later = FloorRig(source: .ac, percent: 80, helperIsActive: true, after: rig)
    later.model.refresh()
    rig.mac.set(sleepDisabled: true)
    let last = FloorRig(source: .ac, percent: 80, helperIsActive: true, sleepIsDisabled: true, after: rig)
    last.model.refresh()
    #expect(last.model.lidHoldLeft == nil)
}

@MainActor
@Test func aLidHoldThatCouldNotLastIsNotStarted() async {
    let rig = FloorRig(source: .battery, percent: 10, helperIsActive: true, removal: PromptRevert())
    let line = await rig.model.startLidHold { Issue.record("it armed"); return .refused("") }
    #expect(line == """
        Lid-closed mode did not start: the charge is 10%, and coffee-bar ends it at or below 15%. \
        Connect the charger first.
        """)
}

@MainActor
@Test func theNewEndIsStoredBeforeTheHelperArms() async {
    // Named bug this catches: the app is closed while the helper arms. The next launch
    // showed the end of the old hold, said later that its time was up, and named the
    // command that ends the new one.
    let rig = await armedRig()
    rig.clock.advance(3_000)
    let expected = rig.clock.read() + TimeInterval(rig.model.holdInForce)
    let looked = Count()
    for restarts in [true, false] {
        func arm() async -> HelperArmOutcome {
            looked.value += 1
            #expect(rig.settings.lidHold(inBoot: "boot-1")?.end == expected)
            #expect(rig.settings.lidHold(inBoot: "boot-1")?.seconds == rig.model.holdInForce)
            return .refused("The display stayed on")
        }
        await rig.model.askHelper {
            restarts ? await rig.model.restartLidHold(arm) : await rig.model.startLidHold(arm)
        }
        #expect(rig.settings.lidHold(inBoot: "boot-1") == nil, "nothing was armed")
    }
    #expect(looked.value == 2)
}

// MARK: - Start again

@MainActor
@Test(arguments: [(14_400, "Start again (4 h)"), (27_000, "Start again (7 h 30 min)"), (1_800, "Start again (30 min)")])
func startAgainNamesItsTimeInShort(seconds: Int, label: String) {
    // The panel is 260 points wide, and End stands beside it.
    let rig = FloorRig()
    rig.model.lidClosedHoldSeconds = seconds
    #expect(rig.model.restartLidHoldLabel == label)
}

@MainActor
@Test func startAgainEndsTheHoldAndArmsItForTheTimeThatIsSet() async throws {
    let removal = SuspendedRevert()
    let rig = await armedRig(removal: removal, sleepIsDisabled: true)
    rig.clock.advance(3_000)
    rig.model.refresh()

    let armed = Count()
    let asking = Task {
        await rig.model.askHelper {
            await rig.model.restartLidHold { armed.value += 1; rig.flag.set(true); return .armed(seconds: 14_400) }
        }
    }
    try #require(await waitFor { await removal.calls == 1 })
    // The old time stays on the screen meanwhile.
    #expect(rig.model.lidHoldLeft?.text.hasPrefix("10 minutes left") == true)
    #expect(armed.value == 0, "it armed before the old hold was over, which the helper refuses")
    rig.flag.set(false)
    await removal.answerFirst(.reverted(wasArmed: true))
    await asking.value
    #expect(rig.model.helperLine == HelperArmOutcome.armed(seconds: 14_400).statusLine)
    #expect(armed.value == 1)
    #expect(rig.model.lidHoldLeft?.text.hasPrefix("4 hours left") == true)
    #expect(rig.model.lidHoldEnded == nil)
}

@MainActor
@Test func startAgainDoesNotEndAHoldThatCouldNotStartAgain() async {
    let removal = PromptRevert()
    let rig = await armedRig(removal: removal, sleepIsDisabled: true)
    // The helper ends a hold at 15% on battery. The app's own floor is lower here.
    rig.model.batteryFloorPercent = 10
    rig.reader.set(source: .battery, percent: 15)
    await rig.model.askHelper { await rig.model.restartLidHold { Issue.record("it armed"); return .refused("") } }
    #expect(rig.model.helperLine == """
        Lid-closed mode did not start again: the charge is 15%, and coffee-bar ends it at or below 15%. \
        Connect the charger first.
        """)
    #expect(await removal.calls == 0)
    #expect(rig.model.lidHoldLeft != nil)
}

@MainActor
@Test func startAgainDoesNotArmWhileSleepIsStillOff() async throws {
    // The helper notes the setting it finds and puts that back. Armed over a Mac whose
    // sleep is off already, it would leave sleep off for good.
    for stillOff in [true, nil] as [Bool?] {
        let removal = SuspendedRevert()
        let rig = await armedRig(removal: removal, sleepIsDisabled: stillOff)
        let asking = Task {
            await rig.model.askHelper {
                await rig.model.restartLidHold { Issue.record("it armed"); return .refused("") }
            }
        }
        try #require(await waitFor { await removal.calls == 1 })
        await removal.answerFirst(.unanswered("Nobody answered"))
        await asking.value
        #expect(rig.model.helperLine?.hasPrefix("Lid-closed mode did not end: Nobody answered.") == true)
        // It is still on as far as anybody knows, so its time is still shown.
        #expect(rig.model.lidHoldLeft != nil)
    }
}

@MainActor
@Test func aHoldThatDoesNotStartAgainIsReportedLikeOneThatEnded() async throws {
    // Named bug this catches: the old hold is over, the new one did not start, and the
    // only line about it was gone with the panel. The Mac then sleeps in the bag.
    let rig = await armedRig()
    await rig.model.askHelper { await rig.model.restartLidHold { .refused("The display stayed on") } }
    #expect(rig.model.lidHoldEnded == "Lid-closed mode did not start again: The display stayed on." + oldHoldIsOver)
    #expect(rig.model.helperLine == nil, "the same is said twice")
    #expect(rig.model.lidHoldLeft == nil)

    // The helper says itself what did not happen, and once is enough.
    let twice = await armedRig()
    await twice.model.askHelper {
        await twice.model.restartLidHold { .refused("Lid-closed mode did not start: the display is still on.") }
    }
    #expect(twice.model.lidHoldEnded
            == "Lid-closed mode did not start again: the display is still on." + oldHoldIsOver)

    // Sleep was turned off, but nobody said so. Then the old hold is not the news.
    let other = await armedRig()
    await other.model.askHelper {
        await other.model.restartLidHold { other.flag.set(true); return .unanswered("Nobody answered") }
    }
    let line = try #require(other.model.lidHoldEnded)
    #expect(line.hasPrefix("Lid-closed mode did not start again: Nobody answered. But sleep is turned off"))
    #expect(!line.contains(oldHoldIsOver))
}

@MainActor
@Test(arguments: [true, nil] as [Bool?])
func startAgainSaysThatItDidNotWhenSleepIsNotBack(sleepIsDisabled: Bool?) async throws {
    // The old hold is over, and something else keeps sleep off, or nobody can read it.
    let rig = await armedRig(sleepIsDisabled: sleepIsDisabled)
    await rig.model.askHelper { await rig.model.restartLidHold { Issue.record("it armed"); return .refused("") } }
    let line = try #require(rig.model.lidHoldEnded)
    #expect(line.hasPrefix("Lid-closed mode did not start again. Lid-closed mode has ended, but "))
}

@MainActor
@Test func startAgainReadsTheBatteryAgainBeforeItArms() async throws {
    // The end of the old hold takes its time, and the charger can be gone by then.
    let removal = SuspendedRevert()
    let rig = await armedRig(removal: removal)
    let asking = Task {
        await rig.model.askHelper { await rig.model.restartLidHold { Issue.record("it armed"); return .refused("") } }
    }
    try #require(await waitFor { await removal.calls == 1 })
    rig.reader.set(source: .battery, percent: 10)
    await removal.answerFirst(.reverted(wasArmed: true))
    await asking.value
    #expect(rig.model.lidHoldEnded == """
        Lid-closed mode did not start again: the charge is 10%, and coffee-bar ends it at or below 15%. \
        Connect the charger first.
        """ + oldHoldIsOver)
}

@MainActor
@Test func startAgainNeedsABatteryThatCanBeRead() async {
    let rig = await armedRig()
    rig.reader.set(source: .unknown, percent: nil)
    let line = await rig.model.restartLidHold { Issue.record("it armed"); return .refused("") }
    #expect(line == "Lid-closed mode did not start again: coffee-bar cannot read the battery now, "
        + "and it does not keep a Mac awake then.")
}
