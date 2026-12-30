// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
import CoffeeBarCore
@testable import CoffeeBarPower

/// What the root helper does when the app asks it for something.
///
/// The channel is `PrivilegedHelperPeerGate_test.swift`'s subject. This file is
/// about the ANSWER: whether the number that comes back is the hold the machine
/// is really keeping, whether a failure is distinguishable from a success, and
/// whether the registered job installs a second daemon it must not.
///
/// The fakes are local rather than shared, matching `LidClosedSession_test.swift`
/// — every double in that file is `private`, which in Swift is file-scoped, so
/// they are unreachable from here by construction rather than by preference.

/// A real `FileJournalStore` with one seam: writes can be made to fail.
///
/// Backed by the real store rather than by a dictionary, because `ArmService`
/// reads the journal BACK through `GuardedJournalReader` after it writes — and
/// that reader opens the file on disk. An in-memory double satisfies the write
/// and then the read-back finds nothing, which surfaces as `journalVanished`:
/// a rollback the service is right to perform and a fixture that was wrong to
/// provoke.
private final class ScratchJournal: JournalStoring, @unchecked Sendable {
    private let backing: FileJournalStore
    /// When set, every write fails with this. Nothing else in this double can
    /// fail, so a test that wants a failure says which one it wants.
    private let writeFailure: (any Error)?

    init(url: URL, writeFailure: (any Error)? = nil) {
        self.backing = FileJournalStore(url: url)
        self.writeFailure = writeFailure
    }

    func load() throws -> JournalRecord? { try backing.load() }

    func write(_ record: JournalRecord) throws {
        if let writeFailure { throw writeFailure }
        try backing.write(record)
    }

    func clear() throws { try backing.clear() }

    @discardableResult
    func quarantine() throws -> URL? { try backing.quarantine() }
}

private final class ScratchPower: SleepDisabledControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var disabled = false
    func isEnabled() throws -> Bool { lock.withLock { disabled } }
    func set(_ on: Bool) throws { lock.withLock { disabled = on } }
}

/// Disables sleep, and then refuses to put it back.
private final class OneWayPower: SleepDisabledControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var disabled = false
    func isEnabled() throws -> Bool { lock.lock(); defer { lock.unlock() }; return disabled }
    func set(_ on: Bool) throws {
        guard on else { throw PowerControlError.commandFailed(exitCode: 1, stderr: "modelled") }
        lock.lock(); disabled = true; lock.unlock()
    }
}

/// Stays lit, so §8.3's abort does fire.
private struct LitDisplay: DisplaySleepForcing {
    func forceSleep() throws {}
    func isDisplayAwake() -> Bool? { true }
}

/// A display that really does go dark, so §8.3's abort does not fire.
private struct SleepingDisplay: DisplaySleepForcing {
    func forceSleep() throws {}
    func isDisplayAwake() -> Bool? { false }
}

/// An open lid, so the end of a hold asks nobody to sleep.
private struct OpenLid: ShutLidSleeping {
    func sleepIfShut() throws -> Bool { false }
}

private final class CapturingNotifier: Notifying, @unchecked Sendable {
    private(set) var messages: [String] = []
    func notify(_ message: String) { messages.append(message) }
}

private enum ScratchFailure: Error { case diskFull }

/// A directory the journal guard will accept: 0700 and owned by this user.
private func scratchJournalURL() throws -> URL {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("cb-helper-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    return dir.appendingPathComponent("probe-journal.json")
}

private func makeService(writeFailure: (any Error)? = nil,
                         supervisor: any WatchdogSupervising,
                         power: any SleepDisabledControlling = ScratchPower(),
                         display: any DisplaySleepForcing = SleepingDisplay(),
                         lid: any ShutLidSleeping = OpenLid(), pause: TimeInterval = 0,
                         notifier: CapturingNotifier) throws -> LidClosedHelperService {
    let url = try scratchJournalURL()
    let journal = ScratchJournal(url: url, writeFailure: writeFailure)
    // The reader keeps its OWN `FileJournalStore` for this url — the same file
    // the journal above writes. Handing it the double would let a write that
    // never reached disk read back as a success.
    let reader = GuardedJournalReader(url: url,
                                      requiredOwner: getuid(),
                                      quarantineOnRefusal: false)
    return LidClosedHelperService(
        armService: ArmService(journal: journal,
                               reader: reader,
                               power: power,
                               supervisor: supervisor,
                               display: display,
                               displayVerifyDelay: 0),
        watchdog: WatchdogService(reader: reader,
                                  power: power,
                                  supervisor: supervisor,
                                  notifier: notifier,
                                  environment: SystemWatchdogEnvironment(),
                                  lid: lid),
        notifier: notifier, pause: pause)
}

/// Drives an `@objc` reply block to completion. The helper replies inline, so
/// no waiting is needed — and asserting that is itself worth something: a
/// helper that replied asynchronously would leave the button spinning.
private final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: (Int, String?)?

    func record(_ granted: Int, _ message: String?) {
        lock.lock(); defer { lock.unlock() }
        answer = (granted, message)
    }

    var value: (granted: Int, error: String?) {
        lock.lock(); defer { lock.unlock() }
        // A sentinel rather than a nil: "never replied" and "replied 0" are
        // different failures, and one of the checks below turns on the second.
        return answer.map { (granted: $0.0, error: $0.1) }
            ?? (granted: -1, error: "the helper never replied")
    }
}

private func armAndWait(_ service: LidClosedHelperService,
                        seconds: Int) -> (granted: Int, error: String?) {
    let box = ReplyBox()
    service.arm(ttlSeconds: seconds) { granted, message in
        box.record(granted, message)
    }
    return box.value
}

// The app asks this of a helper it does not know yet, so it must not change a thing.
@Test func theHelperAnswersAGreetingAndHoldsWhatItHeldBefore() throws {
    let power = ScratchPower()
    let service = try makeService(supervisor: RegisteredJobSupervisor(), power: power, notifier: CapturingNotifier())
    let (greeted, ended) = (ReplyBox(), ReplyBox())
    service.hello { greeted.record(1, nil) }
    #expect(greeted.value == (1, nil))
    #expect(try !power.isEnabled())

    #expect(armAndWait(service, seconds: 60) == (60, nil))
    service.hello { greeted.record(2, nil) }
    #expect(greeted.value == (2, nil))
    #expect(try power.isEnabled())
    service.revert { ended.record($0 ? 1 : 0, $1) }
    #expect(ended.value == (1, nil), "the greeting ended the hold, or hid it")
}

/// A shut lid that writes down when it was asked, and whether the app had its answer by then.
private final class ShutLid: ShutLidSleeping, @unchecked Sendable {
    let box = ReplyBox()
    private(set) var answered: [Bool] = []
    private(set) var askedAt: Date?

    func sleepIfShut() throws -> Bool {
        answered.append(box.value.granted != -1)
        askedAt = Date()
        return true
    }
}

@Test func theAppHasItsAnswerBeforeAClosedMacSleeps() throws {
    // Named bug this catches: the helper asked for sleep first, and the window that ended the
    // mode said after the wake that the helper did not answer.
    let lid = ShutLid()
    let service = try makeService(supervisor: RegisteredJobSupervisor(), lid: lid, notifier: CapturingNotifier())
    #expect(armAndWait(service, seconds: 60) == (60, nil))
    service.revert { lid.box.record($0 ? 1 : 0, $1) }
    #expect(lid.box.value == (1, nil))
    #expect(lid.answered == [true])
}

/// Named bug this catches: the helper kept a failed end to itself, and the window waited for an
/// answer that never came.
@Test func anEndThatFailsIsAnsweredToo() throws {
    let service = try makeService(supervisor: RegisteredJobSupervisor(), power: OneWayPower(),
                                  notifier: CapturingNotifier())
    #expect(armAndWait(service, seconds: 60) == (60, nil))
    let box = ReplyBox()
    service.revert { box.record($0 ? 1 : 0, $1) }
    #expect(box.value.granted == 0)
    #expect(box.value.error?.contains("modelled") == true, "\(box.value)")
}

/// "Start again" ends the old hold and arms the new one in two calls, and a lid can be shut then:
/// the window is on an external display, and the Mac runs on its battery.
@Test(arguments: [true, false])
func aHoldThatStartsAgainKeepsAClosedMacAwake(startsAgain: Bool) throws {
    let power = ScratchPower()
    let requests = CallCount()
    let lid = ShutLidSleeper(registry: { $0 == "SleepDisabled" ? try? power.isEnabled() : true },
                             source: { .battery }, request: { requests.add() }, pause: 0)
    let service = try makeService(supervisor: RegisteredJobSupervisor(), power: power, lid: lid,
                                  notifier: CapturingNotifier())
    #expect(armAndWait(service, seconds: 60) == (60, nil))
    service.revert { ended, _ in
        #expect(ended)
        if startsAgain { #expect(armAndWait(service, seconds: 120) == (120, nil)) }
    }
    #expect(requests.value == (startsAgain ? 0 : 1))
}

@Test func theAppHasAMomentToStartAgain() throws {
    let lid = ShutLid()
    let service = try makeService(supervisor: RegisteredJobSupervisor(), lid: lid,
                                  pause: LidClosedHelperService.restartGrace, notifier: CapturingNotifier())
    let answered = Box<Date?>(nil)
    #expect(armAndWait(service, seconds: 60) == (60, nil))
    service.revert { _, _ in answered.value = Date() }
    let wait = try #require(lid.askedAt).timeIntervalSince(try #require(answered.value))
    // Two calls over XPC, each with a read of the setting that forks `pmset`.
    #expect(wait >= 2, "\(wait) s")
}

private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

private final class CallCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

@Test func theHelperAnswersWithTheHoldItRecordedAndNotTheOneAskedFor() throws {
    // Named bug, and it is the same one `.arm` fixed for the terminal: the
    // caller asks for 999999 seconds, `JournalRecord` clamps it, and a helper
    // that echoed the REQUEST would have the window promise a hold of eleven
    // days over a daemon that ends it after one. The user walks away trusting
    // the number they were shown.
    //
    // The expectation is derived from the clamp itself, not from a literal 86400
    // copied out of the source, so a change to the ceiling moves both together.
    let service = try makeService(supervisor: RegisteredJobSupervisor(),
                                  notifier: CapturingNotifier())

    let answer = armAndWait(service, seconds: 999_999)

    #expect(answer.error == nil)
    #expect(answer.granted == JournalRecord.maxTTLSeconds)
    #expect(answer.granted < 999_999)
}

@Test func aFailedArmIsNotMistakableForAGrantedHold() throws {
    // Named bug: the reply carries the requested seconds on the failure path
    // too, so a caller reading only the number believes it holds a hold that
    // was never armed — and never reverts it, because as far as it knows the
    // daemon is supervising one. Zero plus a sentence cannot be misread that
    // way.
    let service = try makeService(writeFailure: ScratchFailure.diskFull,
                                  supervisor: RegisteredJobSupervisor(),
                                  notifier: CapturingNotifier())

    let answer = armAndWait(service, seconds: 3600)

    #expect(answer.granted == 0)
    #expect(answer.error != nil)
}

@Test func theWindowIsToldWhenSleepIsStillDisabled() throws {
    // The window shows this sentence as it arrives. `sleepNotRestored("…")` is
    // a name in the source; the user has to learn that the Mac will not sleep.
    let service = try makeService(supervisor: RegisteredJobSupervisor(),
                                  power: OneWayPower(), display: LitDisplay(),
                                  notifier: CapturingNotifier())
    let answer = armAndWait(service, seconds: 3600)
    #expect(answer.granted == 0)
    let sentence = try #require(answer.error)
    #expect(sentence.contains("Sleep is still disabled"))
    #expect(!sentence.contains("sleepNotRestored"))
    // What stopped the arm, and not the refusal that came after it.
    #expect(sentence.contains("the display stayed lit"))
}

@Test func aSecondClickOnArmReadsThatTheModeIsOn() throws {
    // Named bug this catches: the window replaced "armed for 4 hours" with the
    // bare word `alreadyArmed`, over a hold that was still there.
    let service = try makeService(supervisor: RegisteredJobSupervisor(), notifier: CapturingNotifier())
    #expect(armAndWait(service, seconds: 3600).error == nil)
    let second = armAndWait(service, seconds: 60)
    #expect(second.granted == 0)
    #expect(second.error == "Lid-closed mode did not start: it is on already. End it first to change its time.")
}

@Test func noReasonOfTheHelperIsANameFromTheSource() {
    let reasons: [any Error] = [
        ArmError.alreadyArmed, ArmError.unknownBootIdentity, ArmError.displayStayedAwake,
        ArmError.journalPathRefused(.corrupt("x y")), ArmError.journalVanished,
        ArmError.sleepNotRestored("why", retrying: true),
        JournalTransactionError.busy, JournalTransactionError.unsafeLock, JournalTransactionError.system(EIO),
        JournalRefusal.pathNotAbsolute("x"), JournalRefusal.corrupt("x y"),
        JournalRefusal.unreadablePath(path: "/x", errno: EACCES),
        JournalRefusal.wrongOwnerOrMode(path: "/x", uid: 501, mode: 0o777),
        JournalRefusal.insecurePath(path: "/x/y", components: [
            InsecurePathComponent(path: "/x", notOwnedByRoot: true, groupOrOtherWritable: true)]),
    ]
    for reason in reasons {
        let line = "\(reason)"
        #expect(line.contains(" "), "\(line)")
        // A sentence around it adds the full stop.
        #expect(!line.hasSuffix("."), "\(line)")
        for name in ["alreadyArmed", "unknownBootIdentity", "displayStayedAwake", "journalPathRefused",
                     "journalVanished", "sleepNotRestored", "unsafeLock", "system(", "pathNotAbsolute",
                     "corrupt(", "unreadablePath", "wrongOwnerOrMode", "insecurePath", "InsecurePath"] {
            #expect(!line.contains(name), "\(line)")
        }
    }
}

@Test func theRegisteredJobArmsWhereTheLaunchdInstallerCouldNot() throws {
    // THE DISCRIMINATING CHECK for `RegisteredJobSupervisor`, and the reason it
    // is a type rather than an empty closure.
    //
    // `LaunchDaemonInstaller` refuses any program path with a component that is
    // not root-owned or is group/other-writable. The helper's own executable
    // lives inside the app bundle, and `/Applications` is writable by `admin`,
    // so wiring the real installer in here makes EVERY arm from the registered
    // helper fail with `programPathInsecure` — on a signed install only, which
    // is the configuration a dev build cannot reach.
    //
    // The control is the point: the same service, the same journal, the same
    // request, differing ONLY in the supervisor. One refuses, one arms. Without
    // the refusing half this would pass over an installer that silently did
    // nothing.
    let insecurePath = NSTemporaryDirectory() + "coffee-bar-probe"
    FileManager.default.createFile(atPath: insecurePath, contents: Data("x".utf8))
    defer { try? FileManager.default.removeItem(atPath: insecurePath) }

    let refusing = try makeService(
        supervisor: LaunchDaemonInstaller(
            runner: SystemCommandRunner(),
            plistURL: URL(fileURLWithPath: NSTemporaryDirectory() + "unused.plist"),
            programPath: insecurePath),
        notifier: CapturingNotifier())
    let refused = armAndWait(refusing, seconds: 3600)
    #expect(refused.granted == 0)
    #expect(refused.error != nil)

    let registered = try makeService(supervisor: RegisteredJobSupervisor(),
                                     notifier: CapturingNotifier())
    let armed = armAndWait(registered, seconds: 3600)
    #expect(armed.error == nil)
    #expect(armed.granted == 3600)
}

@Test func unregisteringIsNeverSomethingARevertDoes() throws {
    // Named bug, and it is the one a user would actually meet: `revert` is
    // wired to tear the registration down, so the next click of the button
    // sends the user back to System Settings to enable the item again.
    // Registration is a decision the user made once; ending a hold is not
    // un-making it.
    //
    // Stated over the supervisor because that is the seam `WatchdogService`
    // calls `uninstall()` through. A conformer that did anything at all here
    // would have to do it to launchd.
    let supervisor = RegisteredJobSupervisor()
    try supervisor.uninstall()
    try supervisor.uninstall()
    try supervisor.install()

    // And it cannot reach launchd even in principle: it holds no runner and no
    // path, so there is no `launchctl` for a later edit to point somewhere.
    #expect(MemoryLayout<RegisteredJobSupervisor>.size == 0)
}
