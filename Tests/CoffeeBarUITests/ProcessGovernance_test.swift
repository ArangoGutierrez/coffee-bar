// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import Darwin
import CoffeeBarCore
import CoffeeBarIngest
import CoffeeBarPower
@testable import CoffeeBarUI

// The composition root for process demotion, and the trigger that drives it.
//
// **Every check here is SYNCHRONOUS, and that is a requirement rather than a
// style.** Four of them assert an ABSENCE — that nothing was demoted — and an
// absence asserted inside a bounded wait passes for the wrong reason under
// starvation: the awaited call has simply not happened yet. `reconcile` returns
// only after it has finished deciding and acting, so the recorded call list is
// complete at the moment it returns and no clock takes part in any assertion.
//
// **No check here touches a process it does not own.** The kernel is a fake and
// the journal is a real `FileDemotionJournalStore` on a throwaway path, which is
// the shape `ProcGovernor_test.swift` already uses.

// MARK: - Test doubles

/// The kernel, faked at ONE boundary.
///
/// It is both the inspector and the setter on purpose. Those two are the same
/// thing on a real machine — `setpriority` is what makes the next
/// `proc_pidinfo` report the external background bit — and two separate doubles
/// could not express "already demoted", which is the state
/// `aSecondReconcileDoesNotJournalTheSameProcessAgain` is about.
private final class FakeKernel: ProcessInspecting, DarwinBackgroundSetting, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [pid_t: ProcSnapshot]
    private var identities: [pid_t: ProcIdentity]
    private var _calls: [(on: Bool, pid: pid_t)] = []
    private var _snapshotQueries = 0
    private var coalitions: [pid_t: String] = [:]
    private var forks: [pid_t: ProcSnapshot] = [:]
    private let result: Int32
    /// Which start of the Mac this is.
    private let boot: Int

    init(table: [pid_t: ProcSnapshot], identities: [pid_t: ProcIdentity], result: Int32 = 0, boot: Int = 1) {
        self.boot = boot
        self.table = table
        self.identities = identities
        self.result = result
    }

    var calls: [(on: Bool, pid: pid_t)] { lock.withLock { _calls } }
    var demoted: [pid_t] { calls.filter(\.on).map(\.pid) }
    var restored: [pid_t] { calls.filter { !$0.on }.map(\.pid) }

    /// How many times the kernel was asked about a process.
    ///
    /// `ancestors(of:)` walks the parent chain through this method, so this is
    /// the number that says whether a tick walked the chain at all.
    var snapshotQueries: Int { lock.withLock { _snapshotQueries } }

    func snapshot(of pid: pid_t) -> ProcSnapshot? {
        lock.withLock {
            _snapshotQueries += 1
            return table[pid]
        }
    }

    func identity(of pid: pid_t) -> ProcIdentity? { lock.withLock { identities[pid] } }

    /// Each app that a test starts with is alone in its own.
    func coalition(of pid: pid_t) -> String? {
        lock.withLock {
            var app = pid
            while coalitions[app] == nil, let parent = table[app]?.ppid, table[parent] != nil { app = parent }
            return table[pid] == nil ? nil : coalitions[app] ?? "\(boot)/\(app)"
        }
    }

    func processTable() -> ProcessTable {
        lock.withLock {
            ProcessTable(table.values.map {
                ProcessTable.Entry(pid: $0.pid, parent: $0.ppid, path: $0.name == "claude" ? "/bin/claude" : "/x/\($0.name)")
            })
        }
    }

    /// A process that starts now, as the kernel does it: with the state of its
    /// parent.
    func start(_ snapshot: ProcSnapshot) { lock.withLock { begin(snapshot) } }

    /// The parent of this process ends, and launchd takes its place.
    func orphan(_ pid: pid_t) {
        let coalition = coalition(of: pid)
        lock.withLock {
            guard let was = table[pid] else { return }
            coalitions[pid] = coalition
            table[was.ppid] = nil
            table[pid] = ProcSnapshot(pid: pid, uid: was.uid, ppid: 1, pgid: was.pgid, name: was.name, flags: was.flags)
        }
    }

    /// `child` starts just before a process gets its speed back: its parent, or
    /// `other`.
    func fork(_ child: ProcSnapshot, before other: pid_t? = nil) {
        lock.withLock { forks[other ?? child.ppid] = child }
    }

    private func begin(_ snapshot: ProcSnapshot) {
        let inherited = (table[snapshot.ppid]?.flags ?? 0) & ProcSnapshot.externalDarwinBackground
        table[snapshot.pid] = ProcSnapshot(pid: snapshot.pid, uid: snapshot.uid, ppid: snapshot.ppid,
                                           pgid: snapshot.pgid, name: snapshot.name, flags: snapshot.flags | inherited)
        identities[snapshot.pid] = ProcIdentity(
            pid: snapshot.pid, startedAtSeconds: UInt64(Date().timeIntervalSince1970) + 1, startedAtMicroseconds: 0)
    }

    func setBackground(_ on: Bool, for pid: pid_t) -> Int32 {
        lock.withLock {
            _calls.append((on, pid))
            if !on, let child = forks.removeValue(forKey: pid) { begin(child) }
            guard let was = table[pid] else { return }
            let flags = on
                ? was.flags | ProcSnapshot.externalDarwinBackground
                : was.flags & ~ProcSnapshot.externalDarwinBackground
            table[pid] = ProcSnapshot(pid: was.pid, uid: was.uid, ppid: was.ppid,
                                      pgid: was.pgid, name: was.name, flags: flags)
        }
        return result
    }
}

/// Fixed applications, and a fixed frontmost pid.
///
/// The display name is one that no check lists. The demotable set must match
/// the name of the kernel and never this one, or it looks like a dead setting.
/// See `theDemotableSetIsMatchedAgainstTheKernelNameNeverADisplayName`.
private struct FakeApplications: RunningApplicationsProviding {
    let pids: [pid_t]
    var frontmost: pid_t?
    var ids: [pid_t: String] = [:]
    var name = "Display Name"

    func runningApplications() -> [RunningApp] {
        pids.map { RunningApp(id: ids[$0] ?? "", name: name, pid: $0) }
    }
    func frontmostApplicationPID() -> pid_t? { frontmost }
}

/// The same thing, counting what a tick asks the workspace for.
///
/// `frontmostApplicationPID()` is the expensive one on a real machine: it is a
/// call into `NSWorkspace`, and it runs on the 30-second ticker. Counting it is
/// how `aTickThatRestoresNothingMeasuresNothing` states its rule as a number
/// rather than as an opinion about cost.
private final class CountingApplications: RunningApplicationsProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _frontmostQueries = 0
    private let pids: [pid_t]

    init(pids: [pid_t]) { self.pids = pids }

    var frontmostQueries: Int { lock.withLock { _frontmostQueries } }

    func runningApplications() -> [RunningApp] { pids.map { RunningApp(id: "", name: "", pid: $0) } }

    func frontmostApplicationPID() -> pid_t? {
        lock.withLock { _frontmostQueries += 1 }
        return nil
    }
}

// MARK: - The machine every check below runs on

/// coffee-bar's own pid, its process group, and the shell above it.
///
/// Values no real process on the machine holds, so a check cannot pass by
/// accident against the suite's own process.
private let selfPID: pid_t = 9_000_100
private let selfPGID: pid_t = 9_000_200
private let parentPID: pid_t = 9_000_050

/// The parent shell's process group, and it DIFFERS from `selfPGID`.
///
/// It differed on the real machine all along and this fixture said otherwise
/// until 2026-08-06. A shell puts each job it starts into its OWN process group,
/// so coffee-bar's group is not its shell's — and `verdict(for:)` refuses
/// `.ownProcessGroup` BEFORE it consults `ancestorPIDs`. With the two equal, the
/// ancestor rule never ran and
/// `anAncestorOfCoffeeBarIsRefusedEvenWhenTheUserNamedIt` passed on a rule it was
/// not written about: changing the composition root to `ancestors(of: 999999)`
/// left the entire suite green.
private let parentPGID: pid_t = 9_000_300

/// The untouched flags word, measured on macOS 26.5.2 (25F84) and recorded in
/// `ProcessInspector.swift`.
private let untouchedFlags: UInt32 = 0x140_4010

private func snapshot(_ pid: pid_t, _ name: String,
                      ppid: pid_t = 1, pgid: pid_t = 5555,
                      flags: UInt32 = untouchedFlags) -> ProcSnapshot {
    ProcSnapshot(pid: pid, uid: getuid(), ppid: ppid, pgid: pgid, name: name, flags: flags)
}

private func identity(_ pid: pid_t) -> ProcIdentity {
    ProcIdentity(pid: pid, startedAtSeconds: 1_785_911_481, startedAtMicroseconds: UInt64(pid))
}

private func journalPath() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("cb-governance-\(UUID().uuidString)")
        .appendingPathComponent("demotion-journal.json")
}

/// The whole composition root, with the kernel faked and the journal real.
private struct Fixture {
    let governance: ProcessGovernance
    let kernel: FakeKernel
    let journal: FileDemotionJournalStore
    let journalURL: URL

    /// - Parameters:
    ///   - running: what the workspace reports, by pid.
    ///   - frontmost: the application the user is looking at.
    ///   - table: what the kernel says about each pid.
    ///   - applications: supplied only when a check counts what the tick asks
    ///     the workspace for. `nil` builds the plain `FakeApplications`.
    ///   - report: where a failure the governance cannot rethrow goes.
    init(running: [pid_t], frontmost: pid_t? = nil, table: [ProcSnapshot],
         applications: (any RunningApplicationsProviding)? = nil,
         report: (@Sendable (String) -> Void)? = nil) {
        var byPID = Dictionary(uniqueKeysWithValues: table.map { ($0.pid, $0) })
        byPID[selfPID] = snapshot(selfPID, "coffee-bar", ppid: parentPID, pgid: selfPGID)
        byPID[parentPID] = snapshot(parentPID, "zsh", ppid: 0, pgid: parentPGID)

        kernel = FakeKernel(
            table: byPID,
            identities: Dictionary(uniqueKeysWithValues: byPID.keys.map { ($0, identity($0)) }))
        journalURL = journalPath()
        journal = FileDemotionJournalStore(url: journalURL)
        governance = ProcessGovernance(
            applications: applications ?? FakeApplications(pids: running, frontmost: frontmost),
            inspector: kernel,
            journal: journal,
            setter: kernel,
            selfPID: selfPID,
            selfUID: getuid(),
            selfPGID: selfPGID,
            report: report ?? { _ in })
    }

    func removeJournal() {
        try? FileManager.default.removeItem(at: journalURL.deletingLastPathComponent())
    }

    /// Bytes on the journal path that are not a journal.
    ///
    /// `FileDemotionJournalStore.load()` throws `.corrupt` rather than reporting
    /// "nothing was demoted", deliberately: a record that will not decode still
    /// proves a run demoted something.
    func writeCorruptJournal() throws {
        try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("this is not a journal".utf8).write(to: journalURL)
    }
}

/// Every line the governance reported, in order.
///
/// The shipping default writes to `NSLog`, which no check can read. This is the
/// seam that makes "reported once" a number instead of a claim.
private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var _messages: [String] = []

    var messages: [String] { lock.withLock { _messages } }

    func append(_ message: String) { lock.withLock { _messages.append(message) } }
}

/// The demotable process every check below points at.
private let slackPID: pid_t = 4242

/// A process identical to coffee-bar's parent shell in every field a deny rule
/// reads, and in NO parent chain.
///
/// The control that makes the ancestor check discriminate. Same name, same uid,
/// same process group, not coffee-bar, not tracked, not frontmost, named by the
/// user — so the ONE rule that can tell it from `parentPID` is the ancestor
/// rule. Without it, "the ancestor was not demoted" is satisfied by a wiring
/// that demotes nothing at all.
private let twinShellPID: pid_t = 4243

private func slackRunning(frontmost: pid_t? = nil) -> Fixture {
    Fixture(running: [slackPID], frontmost: frontmost, table: [snapshot(slackPID, "Slack")])
}

@Suite struct ProcessGovernanceTests {

    // MARK: - The trigger is an AND of four conditions

    @Test func allFourConditionsTogetherQuietTheProcessTheUserNamed() throws {
        // The positive control for the four checks below. Without it each of
        // them could pass because the wiring demotes NOTHING, ever, which is
        // exactly what a dead setting looks like.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }

        let decision = fixture.governance.reconcile(
            onBattery: true,
            workingAgentCount: 1,
            protectedAgentPIDs: [777],
            listed: [], demotableNames: ["Slack"],
            quietEverythingElse: true)

        #expect(decision == .quiet)
        #expect(fixture.kernel.demoted == [slackPID])
        // Journal FIRST, then the call. The entry is what a later run reads
        // back, so a demotion nothing on disk names is unrecoverable.
        #expect(try fixture.journal.load()?.entries.map(\.identity.pid) == [slackPID])
    }

    @Test func onACPowerNothingIsQuieted() throws {
        // Condition 1 of four, with the other three held true. Handoff §1.3
        // makes power triage an ON BATTERY behaviour: quieting the user's apps
        // while the machine is plugged in buys nothing and costs them a
        // sluggish Slack.
        //
        // The assertion is on the RETURNED decision and on the completed call
        // list, both available the instant `reconcile` returns. There is no
        // wait here and there must never be one: "nothing was demoted" checked
        // after a timeout passes under load whether the wiring is right or not.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }

        let decision = fixture.governance.reconcile(
            onBattery: false,
            workingAgentCount: 1,
            protectedAgentPIDs: [777],
            listed: [], demotableNames: ["Slack"],
            quietEverythingElse: true)

        #expect(decision == .restore)
        #expect(fixture.kernel.demoted.isEmpty)
    }

    @Test func withNoAgentWorkingNothingIsQuieted() throws {
        // Condition 2 of four. The feature exists to give an agent's work the
        // performance cores while it runs. With nothing running there is no
        // work to give them to, so demoting the user's own applications would
        // be a cost with no purpose behind it.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }

        let decision = fixture.governance.reconcile(
            onBattery: true,
            workingAgentCount: 0,
            protectedAgentPIDs: [],
            listed: [], demotableNames: ["Slack"],
            quietEverythingElse: true)

        #expect(decision == .restore)
        #expect(fixture.kernel.demoted.isEmpty)
    }

    @Test func withAnEmptyDemotableSetNothingIsQuieted() throws {
        // Condition 3 of four, and the FIRST of the two opt-ins. Handoff §2.3
        // makes the set opt-in only, because an app that silently demotes a
        // compile job or a video call is uninstalled the same day.
        //
        // `DemotionPolicy` refuses an unnamed process on its own, so this looks
        // redundant. It is not: it holds the TRIGGER, which must not reach the
        // demote loop at all with an empty set — and it is the one condition
        // whose absence would leave the app enumerating every running
        // application every 30 seconds to demote none of them.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }

        let decision = fixture.governance.reconcile(
            onBattery: true,
            workingAgentCount: 1,
            protectedAgentPIDs: [777],
            listed: [], demotableNames: [],
            quietEverythingElse: true)

        #expect(decision == .restore)
        #expect(fixture.kernel.demoted.isEmpty)
    }

    @Test func withTheSwitchOffNothingIsQuieted() throws {
        // Condition 4 of four, and the SECOND opt-in. Carlos chose two over
        // one on 2026-08-05: a user who has named a process needs a way to
        // stop the behaviour that does not cost them their list.
        //
        // Named bug this catches: a trigger that reads the demotable set and
        // ignores the switch. Every other check in this file would stay green,
        // and the panel control would be a switch that does nothing — which
        // reads to a user as a broken product rather than as a missing wire.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }

        let decision = fixture.governance.reconcile(
            onBattery: true,
            workingAgentCount: 1,
            protectedAgentPIDs: [777],
            listed: [], demotableNames: ["Slack"],
            quietEverythingElse: false)

        #expect(decision == .restore)
        #expect(fixture.kernel.demoted.isEmpty)
    }

    // MARK: - The name that is matched is the kernel's

    @Test func theDemotableSetIsMatchedAgainstTheKernelNameNeverADisplayName() throws {
        // THE trap, and it fails CLOSED, which is what makes it dangerous: the
        // user names "Visual Studio Code", the kernel calls that process
        // "Code", the exact match misses, and nothing is demoted. No error is
        // reported anywhere. The user sees a setting they configured that does
        // nothing at all, which is worse than a crash.
        //
        // Both directions are held, because the passing half alone would also
        // pass for a wiring that matched a SUBSTRING or a prefix — and a loose
        // match widens the blast radius, which is the opposite of what this
        // set is for.
        let kernelName = Fixture(running: [slackPID], table: [snapshot(slackPID, "Code")])
        defer { kernelName.removeJournal() }

        #expect(kernelName.governance.reconcile(
            onBattery: true, workingAgentCount: 1, protectedAgentPIDs: [777],
            listed: [], demotableNames: ["Code"], quietEverythingElse: true) == .quiet)
        #expect(kernelName.kernel.demoted == [slackPID],
                "the kernel's own name for the process did not match the set")

        let displayName = Fixture(running: [slackPID], table: [snapshot(slackPID, "Code")],
                                  applications: FakeApplications(pids: [slackPID], name: "Visual Studio Code"))
        defer { displayName.removeJournal() }

        #expect(displayName.governance.reconcile(
            onBattery: true, workingAgentCount: 1, protectedAgentPIDs: [777],
            listed: [], demotableNames: ["Visual Studio Code"], quietEverythingElse: true) == .quiet)
        #expect(displayName.kernel.demoted.isEmpty,
                "a display name matched a process whose kernel name is Code")
    }

    // MARK: - Every optional protection is supplied here, and each one bites

    @Test func theFrontmostApplicationIsRefusedEvenWhenTheUserNamedIt() throws {
        // `DemotionPolicy.init` takes `frontmostPID: pid_t? = nil`, and `nil`
        // switches the rule OFF. Wiring the governor and leaving that default
        // makes the application the user is looking at demotable the moment
        // they name it — the single most visible way this feature can go wrong.
        //
        // The composition root is the only place that can know the answer, so
        // this check reads the value through the provider rather than asserting
        // that some argument was written.
        let fixture = slackRunning(frontmost: slackPID)
        defer { fixture.removeJournal() }

        #expect(fixture.governance.reconcile(
            onBattery: true, workingAgentCount: 1, protectedAgentPIDs: [777],
            listed: [], demotableNames: ["Slack"], quietEverythingElse: true) == .quiet)

        #expect(fixture.kernel.demoted.isEmpty,
                "the application the user is looking at was demoted")
    }

    @Test func aTrackedAgentIsRefusedEvenWhenTheUserNamedIt() throws {
        // `agentPIDs` defaults to empty too. Demoting the agent whose work
        // keeps the machine awake is self-defeating, and a user who put a
        // terminal application in their list has done exactly that.
        let fixture = Fixture(running: [slackPID], table: [snapshot(slackPID, "Slack")])
        defer { fixture.removeJournal() }

        #expect(fixture.governance.reconcile(
            onBattery: true, workingAgentCount: 1, protectedAgentPIDs: [slackPID],
            listed: [], demotableNames: ["Slack"], quietEverythingElse: true) == .quiet)

        #expect(fixture.kernel.demoted.isEmpty, "a tracked agent's process was demoted")
    }

    @Test func anAncestorOfCoffeeBarIsRefusedEvenWhenTheUserNamedIt() throws {
        // `ancestorPIDs` defaults to empty. The parent chain is the user's
        // shell and the terminal above it, and demoting the terminal an agent
        // is running inside slows the agent this feature exists to serve.
        //
        // TWO processes, and the twin is what makes this discriminate.
        // `parentPID` and `twinShellPID` carry the same name, the same uid and
        // the same process group; neither is coffee-bar, neither is tracked,
        // neither is frontmost, and the user named both. They differ in exactly
        // one thing — `parentPID` is in coffee-bar's parent chain. So the
        // ancestor rule is the only rule that can separate them, and "the
        // ancestor was not demoted" can no longer be satisfied by a wiring that
        // demotes nothing at all.
        //
        // Written this way after a measurement, and the earlier version is the
        // reason. It gave `parentPID` a `pgid` equal to `selfPGID`, and
        // `verdict(for:)` refuses `.ownProcessGroup` BEFORE it consults
        // `ancestorPIDs` — so the ancestor rule never ran. Changing the
        // composition root to `ancestors(of: 999999)` left the whole 732-test
        // suite GREEN, and the check claimed in its own comment to prove the
        // root passes its OWN pid. It did not: it read the argument LABEL and
        // never the VALUE.
        let fixture = Fixture(
            running: [parentPID, twinShellPID],
            table: [snapshot(twinShellPID, "zsh", ppid: 1, pgid: parentPGID)])
        defer { fixture.removeJournal() }

        #expect(fixture.governance.reconcile(
            onBattery: true, workingAgentCount: 1, protectedAgentPIDs: [777],
            listed: [], demotableNames: ["zsh"], quietEverythingElse: true) == .quiet)

        #expect(fixture.kernel.demoted == [twinShellPID], """
            either coffee-bar's own parent shell was demoted, or the twin that is \
            NOT an ancestor was refused. The ancestor rule is the only rule that \
            separates the two.
            """)

        // The REASON, read off the policy the composition root itself builds.
        // `reconcile` cannot answer it: it catches ProcGovernorError.refused(_)
        // and drops the case, because reporting every refusal would write one
        // line per running application per pass.
        //
        // The policy comes from `fixture.governance` and is never composed here.
        // That is what pins the pid the root hands to `ancestors(of:)`: a check
        // that built its own policy would answer about a policy this product
        // never builds.
        let policy = fixture.governance.policy(demotableNames: ["zsh"],
                                               protectedAgentPIDs: [777])

        let parent = try #require(fixture.kernel.snapshot(of: parentPID))
        #expect(policy.verdict(for: parent) == .refused(.ancestor), """
            coffee-bar's parent shell was allowed, or it was refused for some \
            other reason. A rule that fires ahead of the ancestor rule hides it, \
            which is how this check passed for a whole milestone.
            """)

        let twin = try #require(fixture.kernel.snapshot(of: twinShellPID))
        #expect(policy.verdict(for: twin) == .allowed, """
            a process the user named, in no parent chain, was refused. The twin \
            is the control that gives the assertion above its meaning.
            """)
    }

    @Test func coffeeBarsOwnHookIsRefusedEvenWhenTheUserNamedIt() throws {
        // `extraProtectedNames` defaults to empty, and it is the fourth
        // protection the composition root is the only place able to fill.
        //
        // The `selfPID` and `selfPGID` rules do not cover this one. The hook
        // shim runs on EVERY tool call, spawned by the agent tool, so it is in
        // the AGENT's process group and not coffee-bar's — a user who put
        // "coffeebar-hook" in their list would put a brake on every tool call
        // the agent makes, through the one component whose whole contract is
        // that it never delays the agent.
        let fixture = Fixture(running: [slackPID], table: [snapshot(slackPID, "coffeebar-hook")])
        defer { fixture.removeJournal() }

        #expect(fixture.governance.reconcile(
            onBattery: true, workingAgentCount: 1, protectedAgentPIDs: [777],
            listed: [], demotableNames: ["coffeebar-hook"], quietEverythingElse: true) == .quiet)

        #expect(fixture.kernel.demoted.isEmpty, "coffee-bar's own hook shim was demoted")
    }

    // MARK: - Reconciling repeatedly, and restoring

    @Test func aSecondReconcileDoesNotJournalTheSameProcessAgain() throws {
        // `refresh()` runs every 30 seconds, so this path is walked ~2900 times
        // a day. Named bug this catches: a demote loop that journals an entry
        // per pass. The journal then grows without bound for the life of the
        // process, and every entry after the first records `priorFlags` with
        // the external bit ALREADY set — which `DemotionEntry.appliedByThisApp`
        // reads as "somebody else put it there", so recovery refuses them.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }

        for _ in 0..<3 {
            _ = fixture.governance.reconcile(
                onBattery: true, workingAgentCount: 1, protectedAgentPIDs: [777],
                listed: [], demotableNames: ["Slack"], quietEverythingElse: true)
        }

        #expect(fixture.kernel.demoted == [slackPID], "the same process was demoted repeatedly")
        #expect(try fixture.journal.load()?.entries.count == 1)
    }

    @Test func aConditionGoingFalseRestoresWhatWasQuieted() throws {
        // "Restore when ANY of the four stops". The machine going back on AC
        // power is the commonest way that happens, and it happens while the
        // app is running rather than at a restart.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }

        _ = fixture.governance.reconcile(
            onBattery: true, workingAgentCount: 1, protectedAgentPIDs: [777],
            listed: [], demotableNames: ["Slack"], quietEverythingElse: true)
        #expect(fixture.kernel.demoted == [slackPID], "nothing was quieted, so nothing can restore")

        let decision = fixture.governance.reconcile(
            onBattery: false, workingAgentCount: 1, protectedAgentPIDs: [777],
            listed: [], demotableNames: ["Slack"], quietEverythingElse: true)

        #expect(decision == .restore)
        #expect(fixture.kernel.restored == [slackPID], "the process stayed demoted on AC power")
        // The entry is gone, so a later run does not act on it twice.
        #expect(try fixture.journal.load() == nil)
    }

    @Test func restoringEverythingDemotedUndoesWhatAnEarlierRunLeftBehind() throws {
        // The launch and clean-exit path. An earlier run demoted this process
        // and was killed before it could restore, so the journal on disk is the
        // only record naming it — which is the whole reason the journal is
        // written before the call it describes.
        let fixture = Fixture(
            running: [], table: [snapshot(slackPID, "Slack",
                                          flags: untouchedFlags | ProcSnapshot.externalDarwinBackground)])
        defer { fixture.removeJournal() }

        try fixture.journal.append(DemotionEntry(identity: identity(slackPID), name: "Slack",
                                                 priorFlags: untouchedFlags,
                                                 demotedAt: Date(timeIntervalSince1970: 1_785_911_481)))

        fixture.governance.restoreEverythingDemoted()

        #expect(fixture.kernel.restored == [slackPID],
                "a demotion an earlier run recorded was left in place")
        #expect(try fixture.journal.load() == nil)
    }

    @Test func aWorkingSessionWithNoPidStillMeetsTheAgentCondition() throws {
        // THE condition that decides whether this feature works at all in a
        // shipped build, and it is measured here rather than assumed.
        //
        // The `curl` line names no process, and most users have wired that. So a
        // trigger whose "an agent is working" condition counted session PIDS
        // would be false for them, for ever. The switch would be on, the list
        // would be configured, the battery would be discharging, and nothing
        // would happen: the exact "appears configured and does nothing" failure
        // this task exists to avoid.
        //
        // The condition is therefore a COUNT of working sessions. The pids are
        // still passed, as `protectedAgentPIDs`, because that is a PROTECTION:
        // an empty deny set protects nothing while a wrong trigger breaks
        // everything.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }

        let decision = fixture.governance.reconcile(
            onBattery: true,
            workingAgentCount: 1,
            protectedAgentPIDs: [],
            listed: [], demotableNames: ["Slack"],
            quietEverythingElse: true)

        #expect(decision == .quiet)
        #expect(fixture.kernel.demoted == [slackPID],
                "a working session with no pid did not meet the agent condition")
    }

    @Test func aTickThatRestoresNothingMeasuresNothing() throws {
        // The state of EVERY user who never opted in, and it is the state the
        // ticker is in ~2900 times a day. The demotable set is empty by
        // default, so `decision` answers `.restore` on every tick and
        // `reconcile` takes the restore path.
        //
        // Named bug this catches: a restore path that builds a `DemotionPolicy`
        // before it knows whether there is anything to restore. Building one
        // asks `NSWorkspace` for the frontmost application and walks this
        // process's parent chain through the kernel — twice the live-state
        // measurement, every 30 seconds, for a feature nobody switched on.
        //
        // The numbers are LITERAL zeroes rather than a comparison with some
        // other run: the journal is empty, so the correct amount of work is
        // none. Measured before the guard clause landed: 3 ticks asked
        // NSWorkspace 3 times and the kernel 6 times — two snapshots per tick,
        // because the parent-chain walk reads this process and then its parent.
        let applications = CountingApplications(pids: [slackPID])
        let fixture = Fixture(running: [slackPID], table: [snapshot(slackPID, "Slack")],
                              applications: applications)
        defer { fixture.removeJournal() }

        for _ in 0..<3 {
            _ = fixture.governance.reconcile(
                onBattery: true, workingAgentCount: 1, protectedAgentPIDs: [777],
                listed: [], demotableNames: [], quietEverythingElse: true)
        }

        #expect(fixture.kernel.calls.isEmpty,
                "precondition: the trigger is false, so this tick demotes and restores nothing")
        #expect(applications.frontmostQueries == 0, """
            a tick that restores nothing asked NSWorkspace for the frontmost \
            application. The journal is empty, so there is nothing to undo and \
            nothing the answer could change.
            """)
        #expect(fixture.kernel.snapshotQueries == 0, """
            a tick that restores nothing walked this process's parent chain. \
            The chain is only needed to build a policy, and no policy is needed \
            to undo an empty journal.
            """)
    }

    @Test func aJournalThatWillNotDecodeIsReportedOnceAndNotOnEveryTick() throws {
        // `recover()` throws on a journal it cannot decode, and that is right:
        // a record that will not decode still proves an earlier run demoted
        // something, so reading it as "nothing was demoted" would strand those
        // processes silently. The report cannot be rethrown either — this runs
        // at launch and on the ticker, and an unreadable journal must not stop
        // the app.
        //
        // Named bug this catches: the report going out on EVERY tick. One
        // corrupt file then writes the same line about 2900 times a day, for
        // ever, and the repetition buries every other line in the log —
        // including the second, different failure a reader needs to see.
        let reports = Reports()
        let fixture = Fixture(running: [], table: [],
                              report: { message in reports.append(message) })
        defer { fixture.removeJournal() }
        try fixture.writeCorruptJournal()

        for _ in 0..<5 { fixture.governance.restoreEverythingDemoted() }

        #expect(reports.messages.count == 1, """
            an unreadable journal was reported \(reports.messages.count) times \
            for 5 ticks. It is one failure and it is reported once. \
            The lines were: \(reports.messages)
            """)
        #expect(reports.messages.first?.contains("could not restore") == true, """
            the report does not say what failed: \(reports.messages)
            """)

        // The entries stay on disk, so the failure is not swallowed along with
        // its report. `load()` refuses rather than overwriting.
        #expect(FileManager.default.fileExists(atPath: fixture.journalURL.path),
                "the unreadable journal was removed, so the evidence is gone")
    }

    @Test func aFailureThatReturnsAfterAGoodRunIsReportedAgain() throws {
        // The other half, and without it the fix above is a switch that turns
        // reporting OFF for the life of the process. A user who repairs the
        // journal and hits the same trouble a week later would get silence.
        //
        // The suppression is EDGE-TRIGGERED on the attempt and reads no message
        // text. That is a measurement rather than a preference: the first draft
        // compared the whole message and it did not hold, because
        // `String(describing:)` of a DecodingError prints the underlying
        // NSError's UserInfo DICTIONARY and its keys come out in hash order.
        // Five ticks over ONE unchanged corrupt file reported five times, the
        // two key orders alternating. `FailureEdge` states the limit that buys.
        let reports = Reports()
        let fixture = Fixture(running: [], table: [],
                              report: { message in reports.append(message) })
        defer { fixture.removeJournal() }

        try fixture.writeCorruptJournal()
        fixture.governance.restoreEverythingDemoted()
        fixture.governance.restoreEverythingDemoted()
        #expect(reports.messages.count == 1, "precondition: the repeat was suppressed")

        // The user repairs it, and a tick passes with nothing to do.
        try FileManager.default.removeItem(at: fixture.journalURL)
        fixture.governance.restoreEverythingDemoted()
        #expect(reports.messages.count == 1, "a run with nothing to do reported something")

        // And it breaks again.
        try fixture.writeCorruptJournal()
        fixture.governance.restoreEverythingDemoted()

        #expect(reports.messages.count == 2, """
            a failure that came back after a good run was not reported. \
            Suppressing a REPEAT is not the same as reporting once for ever.
            The lines were: \(reports.messages)
            """)
    }

    @Test func restoringPromotesNothingTheJournalDoesNotName() throws {
        // The other half, and the failure it prevents is worse than the one
        // above. `setpriority(PRIO_DARWIN_PROCESS, pid, 0)` on a process that
        // was ALREADY background PROMOTES it — handoff §5.6 warns about exactly
        // that. A restore that swept every running application would speed up
        // processes their own authors put on the E-cores.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }

        fixture.governance.restoreEverythingDemoted()

        #expect(fixture.kernel.calls.isEmpty,
                "a restore touched a process no journal entry named")
    }
}

// MARK: - The model that drives it

/// Holds nothing and counts nothing. These checks are about demotion.
private struct NoHold: AssertionHolding, @unchecked Sendable {
    @discardableResult func acquire(displaySleep: Bool) -> Bool { true }
    func release() {}
}

private struct FixedPower: PowerReadingProviding {
    let reading: PowerReading
    func read() -> PowerReading { reading }
}

/// Reports every tool wired, and reads NO file.
///
/// The shipping default is `HookHealthReader()` over the real
/// `~/.claude/settings.json`, so a model built without this would report a
/// different health on every developer's machine — and would read a file these
/// checks have no business opening.
private struct WiredHooks: HookHealthProviding {
    func setUps() -> [AgentTool: AgentSetUp] { [:] }
    func status() -> HookHealthStatus { .wired }
    func reportsInterrupts() -> Bool? { false }
    /// The selection is IGNORED here, and visibly so: nothing in this file turns
    /// on which tools the user runs, and a double that answered differently per
    /// selection would be inventing a behaviour no check in this file reads.
    func statuses(advising selected: Set<AgentTool>) -> [AgentTool: HookHealthStatus] {
        [.claudeCode: .wired]
    }
}

/// Binds nothing. The shipping default is the REAL listener, which would take
/// `~/Library/Application Support/coffee-bar/ingest.sock` off a live app.
private struct NoIngest: IngestListening {
    func start(onEvent: @escaping @Sendable (AgentTool, HookEvent) -> Void) throws {}
    func stop() {}
    var isReady: Bool { false }
}

/// A settings store held in memory, so no check edits the preferences of
/// whoever runs the suite.
private final class FakeSettings: SettingsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any]

    init(_ initial: [String: Any] = [:]) { values = initial }

    func bool(forKey key: String) -> Bool? { lock.withLock { values[key] as? Bool } }
    func setBool(_ value: Bool, forKey key: String) { lock.withLock { values[key] = value } }
    func integer(forKey key: String) -> Int? { lock.withLock { values[key] as? Int } }
    func setInteger(_ value: Int, forKey key: String) { lock.withLock { values[key] = value } }
    func stringArray(forKey key: String) -> [String]? {
        lock.withLock { values[key] as? [String] }
    }
    func setStringArray(_ value: [String], forKey key: String) {
        lock.withLock { values[key] = value }
    }
}

private struct NoLid: MachineReading {
    func pressure() -> MemoryPressure { .normal }
    func loadPerCore() -> Double? { nil }
    func heat() -> MachineHeat { .nominal }
    func lidCausesSleep() -> Bool? { nil }
    func sleepDisabled() -> Bool? { nil }
}

@MainActor
private func makeModel(fixture: Fixture, settings: FakeSettings,
                       source: PowerSource = .battery,
                       processes: any ProcessInspecting = SystemProcessInspector()) -> ServingModel {
    ServingModel(holder: NoHold(),
                 reader: FixedPower(reading: PowerReading(source: source, percent: 80)),
                 health: WiredHooks(),
                 settings: settings,
                 listener: NoIngest(),
                 governance: fixture.governance,
                 processes: processes,
                 machine: NoLid())
}

/// One tool call from an agent, which `SessionHub` turns into a WORKING
/// session. It names no process, as the `curl` line does not.
private func aToolCall(session: String = "s1") -> HookEvent {
    HookEvent(hookEventName: "PreToolUse", sessionID: session,
              cwd: "/Users/example/src/coffee-bar", toolName: "Bash")
}

@Suite struct ServingModelGovernanceTests {

    @MainActor
    @Test func theQuietOthersSwitchStartsOffAndIsWrittenWhenTheUserChangesIt() {
        // The second opt-in, held to the shape `holdDisplayAwake` set. The
        // write half is what makes the choice survive a relaunch; without it
        // the panel remembers it for exactly as long as the app runs and every
        // other check here stays green.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }
        let store = FakeSettings()
        let model = makeModel(fixture: fixture, settings: store)

        #expect(model.quietEverythingElse == false, "the switch did not ship off")
        #expect(store.bool(forKey: SettingsKey.quietEverythingElse) == nil,
                "precondition: nothing was stored before the user touched anything")

        model.quietEverythingElse = true
        #expect(store.bool(forKey: SettingsKey.quietEverythingElse) == true)

        model.quietEverythingElse = false
        // `false`, not absent. A store that deleted the key on an opt-out would
        // read as "never asked", which is the difference `SettingsStoring`
        // exists to keep.
        #expect(store.bool(forKey: SettingsKey.quietEverythingElse) == false)
    }

    // `@MainActor` because `ServingModel` is, so its labels are too. The three
    // labels beside this one are held the same way rather than made
    // `nonisolated`: `PanelView.versionLine(from:)` records that the 6.1.2 CI
    // toolchain and a 6.3 developer machine disagree about isolation
    // inference, and this repository pins no toolchain.
    @MainActor
    @Test func theQuietOthersLabelNamesWhatIsQuietedAndClaimsNoSpeedUp() {
        // The wording is CONSTRAINED, and the constraint is a measurement
        // rather than a preference. macOS has no mechanism to promote a
        // process: the handoff cites Oakley twice, that `taskpolicy` "functions
        // as a brake, but not as an accelerator", and this package demotes
        // through `setpriority(PRIO_DARWIN_PROCESS, pid, PRIO_DARWIN_BG)` and
        // has no opposite call. So a label reading "Boost agents" would tell
        // the user something the product cannot do, in the one place this
        // product promises to tell the truth.
        //
        // The banned list is not decoration. A rename to "Boost agents" fails
        // the literal above AND names which rule it broke, which is the
        // difference between a check that says "changed" and one that says
        // "changed, and here is why you may not".
        //
        // `%` covers the other half: no battery saving, no percentage and no
        // duration. A 2026-08-01 audit spent a day removing unverifiable claims
        // of exactly that shape.
        #expect(ServingModel.quietOthersLabel == "Quiet everything else")

        for banned in ["Boost", "boost", "Speed", "speed", "Faster", "faster",
                       "Accelerat", "accelerat", "%", "battery", "minutes", "hours"] {
            #expect(ServingModel.quietOthersLabel.contains(banned) == false, """
                the quiet-others label says "\(banned)". macOS cannot promote a \
                process and this build measures no battery saving, so the label \
                names what is QUIETED and claims nothing else.
                """)
        }
    }

    @MainActor
    @Test func aStoredQuietOthersSwitchIsReadBackAtTheNextLaunch() {
        // The read half. Named bug this catches: an `init` that ignores the
        // store, so every launch starts opted out. Every check that sets the
        // value itself before reading it stays green.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }
        let model = makeModel(fixture: fixture,
                              settings: FakeSettings([SettingsKey.quietEverythingElse: true]))

        #expect(model.quietEverythingElse == true)
    }

    @MainActor
    @Test func aWorkingSessionOnBatteryQuietsTheProcessTheUserNamed() {
        // THE end-to-end claim, and the one no check on `ProcessGovernance`
        // alone can make: that `refresh()` measures the four conditions off the
        // model's own state and hands them down. Named bug this catches: a
        // model that stores the switch, renders it, and calls nothing — which
        // is `LaunchDaemonInstaller` shipping unreachable, one milestone later.
        //
        // The session here names no process, as with the `curl` line that most
        // users have wired.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }
        let model = makeModel(
            fixture: fixture,
            settings: FakeSettings([SettingsKey.quietEverythingElse: true,
                                    SettingsKey.demotableProcessNames: ["Slack"]]))

        // Precondition: nothing is demoted before an agent starts working, so
        // the demotion below is caused by the event.
        model.refresh()
        #expect(fixture.kernel.demoted.isEmpty, "something was demoted with no session running")

        model.ingest(from: .claudeCode, aToolCall())

        #expect(fixture.kernel.demoted == [slackPID],
                "a working agent on battery quieted nothing the user named")
    }

    @MainActor
    @Test func aListedAppIsQuietAndGetsItsSpeedBackWhenTheUserGoesToIt() {
        // What the list in Preferences and the notice of macOS lead to, through
        // the model. Slack is known by its identifier here, not by its name.
        let fixture = Fixture(running: [slackPID], table: [snapshot(slackPID, "Slack"),
                                                           snapshot(4_244, "Helper", ppid: slackPID)],
                              applications: FakeApplications(pids: [slackPID], ids: [slackPID: "com.example.slack"]))
        defer { fixture.removeJournal() }
        let model = makeModel(
            fixture: fixture,
            settings: FakeSettings([SettingsKey.quietEverythingElse: true,
                                    SettingsKey.listedApplications: ["com.example.slack"]]))
        model.ingest(from: .claudeCode, aToolCall())
        #expect(fixture.kernel.demoted == [slackPID, 4_244])
        #expect(fixture.kernel.restored.isEmpty)
        model.applicationCameToFront(slackPID)
        #expect(Set(fixture.kernel.restored) == [slackPID, 4_244])
    }

    @MainActor
    @Test func anAgentWhoseHookNamesItIsNeverQuieted() {
        // The user listed the terminal that the agent itself runs as.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }
        let model = makeModel(
            fixture: fixture,
            settings: FakeSettings([SettingsKey.quietEverythingElse: true,
                                    SettingsKey.demotableProcessNames: ["Slack"]]))
        var call = aToolCall()
        call.process = identity(slackPID)
        model.ingest(from: .claudeCode, call)
        #expect(fixture.kernel.demoted.isEmpty)
    }

    @MainActor
    @Test func theProcessThatARequestNamesIsNeverQuieted() throws {
        // The user listed the app that does the build. The Mac is held for it.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }
        let model = makeModel(
            fixture: fixture,
            settings: FakeSettings([SettingsKey.quietEverythingElse: true,
                                    SettingsKey.demotableProcessNames: ["Slack"]]),
            processes: fixture.kernel)
        let request = try LeaseRequest(id: "a", holder: "Codex", reason: "tests", seconds: 600, pid: slackPID)
        #expect(model.answer(.hold(request))
                == .granted(id: "a", seconds: 600, pid: slackPID, lidCausesSleep: nil))
        #expect(fixture.kernel.demoted.isEmpty)
    }

    @MainActor
    @Test func anAgentThatAskedForTheMacQuietsTheOthersToo() throws {
        // An agent no hook reports, such as one behind the activity bridge, is
        // only known by what it asked for.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }
        let model = makeModel(
            fixture: fixture,
            settings: FakeSettings([SettingsKey.quietEverythingElse: true,
                                    SettingsKey.demotableProcessNames: ["Slack"]]))
        let request = try LeaseRequest(id: "a", holder: "Codex", reason: "tests", seconds: 600)
        #expect(model.answer(.hold(request)) == .granted(id: "a", seconds: 600, lidCausesSleep: nil))
        #expect(fixture.kernel.demoted == [slackPID])
        _ = model.answer(.release(id: "a"))
        #expect(fixture.kernel.restored == [slackPID])
    }

    @MainActor
    @Test func theModelQuietsNothingWhileTheSwitchIsOff() {
        // The switch is the only one of the four conditions the panel can move,
        // so this is the check a user's own hand exercises. Everything else is
        // held true.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }
        let model = makeModel(
            fixture: fixture,
            settings: FakeSettings([SettingsKey.demotableProcessNames: ["Slack"]]))

        model.ingest(from: .claudeCode, aToolCall())

        #expect(fixture.kernel.demoted.isEmpty, "the switch was off and a process was demoted")
    }

    @MainActor
    @Test func turningTheSwitchOffRestoresImmediatelyRatherThanAtTheNextTick() {
        // A user who turns this off is asking for their applications back NOW,
        // not within 30 seconds. `batteryFloorPercent` sets the same rule for
        // the same reason — `changingTheFloorReconcilesImmediatelyRatherThan
        // AtTheNextTick`.
        let fixture = slackRunning()
        defer { fixture.removeJournal() }
        let model = makeModel(
            fixture: fixture,
            settings: FakeSettings([SettingsKey.quietEverythingElse: true,
                                    SettingsKey.demotableProcessNames: ["Slack"]]))

        model.ingest(from: .claudeCode, aToolCall())
        #expect(fixture.kernel.demoted == [slackPID], "nothing was quieted, so nothing can restore")

        model.quietEverythingElse = false

        #expect(fixture.kernel.restored == [slackPID],
                "turning the switch off left the process demoted")
    }

    @MainActor
    @Test func theModelRestoresWhatAnEarlierRunLeftDemoted() {
        // The launch and clean-exit path, through the one method `main.swift`
        // calls. An earlier run was killed before it could restore, so the
        // journal is the only record naming the process it left behind.
        let fixture = Fixture(
            running: [], table: [snapshot(slackPID, "Slack",
                                          flags: untouchedFlags | ProcSnapshot.externalDarwinBackground)])
        defer { fixture.removeJournal() }
        try? fixture.journal.append(
            DemotionEntry(identity: identity(slackPID), name: "Slack",
                          priorFlags: untouchedFlags,
                          demotedAt: Date(timeIntervalSince1970: 1_785_911_481)))

        let model = makeModel(fixture: fixture, settings: FakeSettings())
        model.restoreDemotedProcesses()

        #expect(fixture.kernel.restored == [slackPID],
                "a demotion an earlier run recorded survived this launch")
    }

    @MainActor
    @Test func aModelWithNoGovernanceDemotesNothingAndDoesNotFail() {
        // The default. `governance` is the ONE seam on this type whose default
        // is null rather than real, and the direction is why: a null listener
        // ships an app with no ingest and nothing to notice, while a null
        // governance ships an app that demotes nothing — which is this
        // product's documented default and the safe answer. A real default
        // would also point every check in this package at the user's own
        // journal file and their own running applications.
        //
        // The missing wire cannot ship silently:
        // `theAppComposesTheProcessGovernanceAndRecoversAtLaunchAndOnQuit` reads
        // `main.swift` for it.
        let model = ServingModel(holder: NoHold(),
                                 reader: FixedPower(reading: PowerReading(source: .battery,
                                                                          percent: 80)),
                                 health: WiredHooks(),
                                 settings: FakeSettings([
                                    SettingsKey.quietEverythingElse: true,
                                    SettingsKey.demotableProcessNames: ["Slack"]]),
                                 listener: NoIngest())

        model.ingest(from: .claudeCode, aToolCall())
        model.restoreDemotedProcesses()

        #expect(model.quietEverythingElse == true,
                "the model without a governance stopped reading its own settings")
    }
}

// MARK: - The whole app, and only while it is due

private let browserPID: pid_t = 5000
private let musicPID: pid_t = 5100
private let editorPID: pid_t = 5200
private let browser = "com.example.browser", music = "com.example.music", editor = "com.example.editor"

/// Three apps with helpers. The editor runs an agent, and the agent runs a
/// browser of its own.
private func threeApps(frontmost: pid_t? = nil, journal: (any DemotionJournalStoring)? = nil)
    -> (governance: ProcessGovernance, kernel: FakeKernel, journal: any DemotionJournalStoring) {
    let table = [
        snapshot(browserPID, "Browser"), snapshot(5001, "Helper", ppid: browserPID), snapshot(5002, "Page", ppid: 5001),
        snapshot(musicPID, "Music"), snapshot(5101, "Helper", ppid: musicPID),
        snapshot(editorPID, "Editor"), snapshot(5201, "Helper", ppid: editorPID),
        snapshot(5202, "claude", ppid: editorPID), snapshot(5203, "Browser", ppid: 5202),
        snapshot(selfPID, "coffee-bar", ppid: 1, pgid: selfPGID),
    ]
    let kernel = FakeKernel(table: Dictionary(uniqueKeysWithValues: table.map { ($0.pid, $0) }),
                            identities: Dictionary(uniqueKeysWithValues: table.map { ($0.pid, identity($0.pid)) }))
    let journal = journal ?? FileDemotionJournalStore(url: journalPath())
    let applications = FakeApplications(
        pids: [browserPID, musicPID, editorPID, 5203], frontmost: frontmost,
        ids: [browserPID: browser, musicPID: music, editorPID: editor, 5203: browser])
    return (ProcessGovernance(applications: applications, inspector: kernel, journal: journal, setter: kernel,
                              selfPID: selfPID, selfUID: getuid(), selfPGID: selfPGID, report: { _ in }),
            kernel, journal)
}

private func pids(in journal: any DemotionJournalStoring) throws -> Set<pid_t> {
    Set(try journal.load()?.entries.map(\.identity.pid) ?? [])
}

private extension ProcessGovernance {
    func quietListed(_ listed: Set<String>, names: Set<String> = [], agents: Set<pid_t> = []) {
        reconcile(onBattery: true, workingAgentCount: 1, protectedAgentPIDs: agents, listed: listed,
                  demotableNames: names, quietEverythingElse: true)
    }
}

@Suite struct WholeAppTests {

    @Test func aListedAppIsSlowedDownWithEverythingItStarted() throws {
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([browser])
        #expect(Set(kernel.demoted) == [browserPID, 5001, 5002], "and not the browser that the agent drives")
        #expect(try pids(in: journal) == [browserPID, 5001, 5002])
    }

    @Test func theNamesOfAnOlderVersionReachTheHelpersToo() {
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([], names: ["Music"])
        #expect(Set(kernel.demoted) == [musicPID, 5101])
    }

    @Test func anAppThatRunsAnAgentIsLeftAloneAsAWhole() {
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([editor, music])
        #expect(Set(kernel.demoted) == [musicPID, 5101])
    }

    @Test func anAgentThatAHookNamedKeepsItsAppAtFullSpeed() {
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([browser, music], agents: [5101])
        #expect(Set(kernel.demoted) == [browserPID, 5001, 5002])
    }

    @Test func aProtectedAppIsLeftAloneAlsoWhenItIsListed() {
        let kernel = FakeKernel(table: [6000: snapshot(6000, "Terminal"), 6001: snapshot(6001, "zsh", ppid: 6000)],
                                identities: [6000: identity(6000), 6001: identity(6001)])
        let governance = ProcessGovernance(
            applications: FakeApplications(pids: [6000], ids: [6000: "com.apple.Terminal"]), inspector: kernel,
            journal: FileDemotionJournalStore(url: journalPath()), setter: kernel, selfPID: selfPID,
            selfUID: getuid(), selfPGID: selfPGID, report: { _ in })
        governance.quietListed(["com.apple.Terminal"], names: ["Terminal"])
        #expect(kernel.demoted.isEmpty)
    }

    @Test func theAppInFrontKeepsItsHelpersAtFullSpeed() {
        let (governance, kernel, journal) = threeApps(frontmost: browserPID)
        defer { try? journal.clear() }
        governance.quietListed([browser, music])
        #expect(Set(kernel.demoted) == [musicPID, 5101])
    }

    @Test func theAppInFrontKeepsItsSpeedAlsoWhenAListedAppStartedIt() {
        let table = [snapshot(browserPID, "Browser"), snapshot(5001, "Helper", ppid: browserPID),
                     snapshot(musicPID, "Music", ppid: 5001), snapshot(5101, "Helper", ppid: musicPID)]
        let kernel = FakeKernel(
            table: Dictionary(uniqueKeysWithValues: table.map { ($0.pid, $0) }),
            identities: Dictionary(uniqueKeysWithValues: table.map { ($0.pid, identity($0.pid)) }))
        let journal = FileDemotionJournalStore(url: journalPath())
        defer { try? journal.clear() }
        let governance = ProcessGovernance(
            applications: FakeApplications(pids: [browserPID, musicPID], frontmost: musicPID,
                                           ids: [browserPID: browser, musicPID: music]),
            inspector: kernel, journal: journal, setter: kernel, selfPID: selfPID, selfUID: getuid(),
            selfPGID: selfPGID, report: { _ in })
        governance.quietListed([browser])
        #expect(Set(kernel.demoted) == [browserPID, 5001])
    }

    @Test func anAppTakenOffTheListIsGivenBackAndTheOthersStaySlow() throws {
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([browser, music])
        governance.quietListed([browser])
        #expect(Set(kernel.restored) == [musicPID, 5101])
        #expect(try pids(in: journal) == [browserPID, 5001, 5002])
    }

    @Test func theAppThatComesToTheFrontIsGivenBackAtOnce() throws {
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([browser, music])
        // Started since the last look, and so slow and in no journal.
        kernel.start(snapshot(5003, "Page", ppid: 5001))
        governance.applicationCameToFront(browserPID)
        #expect(Set(kernel.restored) == [browserPID, 5001, 5002, 5003])
        #expect(try pids(in: journal) == [musicPID, 5101])
        governance.applicationCameToFront(editorPID)
        #expect(kernel.restored.count == 4, "an app that was never slow is not touched")
    }

    /// A launcher starts a game, and the user plays it.
    @Test(arguments: [true, false])
    func anAppThatASlowAppStartedIsGivenBackWhenItIsInFront(byNotice: Bool) throws {
        let (_, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        func governance(front: pid_t?) -> ProcessGovernance {
            ProcessGovernance(
                applications: FakeApplications(pids: [browserPID, 5003], frontmost: front, ids: [browserPID: browser]),
                inspector: kernel, journal: journal, setter: kernel, selfPID: selfPID, selfUID: getuid(),
                selfPGID: selfPGID, report: { _ in })
        }
        governance(front: nil).quietListed([browser])
        kernel.start(snapshot(5003, "Game", ppid: 5001))
        kernel.start(snapshot(5004, "Sound", ppid: 5003))
        if byNotice {
            governance(front: nil).applicationCameToFront(5003)
        } else {
            governance(front: 5003).quietListed([browser])
        }
        #expect(Set(kernel.restored) == [5003, 5004])
        #expect(try pids(in: journal) == [browserPID, 5001, 5002], "the launcher stays slow")
    }

    @Test func aProcessThatOutlivedItsAppIsGivenBackWhenTheWorkEnds() throws {
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([browser, music])
        kernel.start(snapshot(5003, "Daemon", ppid: 5001))
        kernel.orphan(5003)
        governance.restoreEverythingDemoted()
        #expect(Set(kernel.restored) == [browserPID, 5002, 5003, musicPID, 5101])
        #expect(try journal.load() == nil)
    }

    @Test func aSlowProcessThatBelongsToNoListedAppStaysSlow() throws {
        // Somebody else slowed it down, and it has no parent either.
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([browser])
        kernel.start(snapshot(7000, "Backup"))
        _ = kernel.setBackground(true, for: 7000)
        governance.quietListed([browser])
        governance.restoreEverythingDemoted()
        #expect(Set(kernel.restored) == [browserPID, 5001, 5002])
    }

    @Test func theOthersOfAnAppStaySlowWhenOneOfThemIsInFront() throws {
        // The game is in the coalition of its launcher. That it is back at full
        // speed says nothing about the daemon that the launcher let go of.
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([browser])
        kernel.start(snapshot(5003, "Game", ppid: browserPID))
        kernel.start(snapshot(5004, "Daemon", ppid: 5001))
        kernel.orphan(5004)
        kernel.fork(snapshot(5005, "Tab", ppid: browserPID), before: 5003)
        governance.applicationCameToFront(5003)
        #expect(kernel.restored == [5003], "and a helper that starts meanwhile is the launcher's, and not the game's")
        #expect(try pids(in: journal).isSuperset(of: [browserPID, 5002, 5004]))
    }

    @Test func aHelperThatStartsDuringTheRecoveryIsGivenBackToo() throws {
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([browser])
        kernel.start(snapshot(5003, "Page", ppid: 5001))
        kernel.fork(snapshot(5004, "Worker", ppid: 5003))
        governance.applicationCameToFront(browserPID)
        #expect(Set(kernel.restored) == [browserPID, 5001, 5002, 5003, 5004])
        #expect(try journal.load() == nil)
    }

    @Test func everyGenerationThatStartsDuringTheRecoveryIsGivenBack() throws {
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([browser])
        kernel.start(snapshot(5003, "Page", ppid: 5001))
        for pid in pid_t(5004)...5006 { kernel.fork(snapshot(pid, "Worker", ppid: pid - 1)) }
        governance.applicationCameToFront(browserPID)
        #expect(Set(kernel.restored) == [browserPID, 5001, 5002, 5003, 5004, 5005, 5006])
        #expect(try journal.load() == nil)
    }

    /// This runs on the main thread, and a program can start others without an end.
    @Test func aProgramThatStartsOthersWithoutAnEndIsGivenUp() throws {
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([music])
        for pid in pid_t(6_001)...6_050 {
            kernel.fork(snapshot(pid, "Worker", ppid: pid == 6_001 ? 5_101 : pid - 1))
        }
        governance.applicationCameToFront(musicPID)
        #expect(kernel.restored == [musicPID, 5_101, 6_001, 6_002, 6_003, 6_004])
        #expect(try pids(in: journal) == [6_005], "the next run goes on from there")
        governance.restoreEverythingDemoted()
        #expect(kernel.restored.suffix(5) == [6_005, 6_006, 6_007, 6_008, 6_009])
    }

    /// Numbers of processes and of coalitions start again with the Mac. Here somebody else
    /// slowed two processes down that have the numbers of the browser in the journal.
    @Test func whatTheMacCountedBeforeItsLastStartSaysNothing() throws {
        let (governance, _, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([browser])
        #expect(try pids(in: journal) == [browserPID, 5001, 5002])

        let others = [snapshot(browserPID, "Other"), snapshot(5001, "Tool")]
        let later = FakeKernel(
            table: Dictionary(uniqueKeysWithValues: others.map { ($0.pid, $0) }),
            identities: Dictionary(uniqueKeysWithValues: others.map {
                ($0.pid, ProcIdentity(pid: $0.pid, startedAtSeconds: 4_000_000_000, startedAtMicroseconds: 0))
            }), boot: 2)
        later.start(snapshot(8001, "Child", ppid: 5001))
        later.start(snapshot(8002, "Daemon", ppid: browserPID))
        later.orphan(8002)
        for pid in [pid_t(8001), 8002] { _ = later.setBackground(true, for: pid) }
        ProcessGovernance(applications: FakeApplications(pids: []), inspector: later, journal: journal,
                          setter: later, selfPID: selfPID, selfUID: getuid(), selfPGID: selfPGID,
                          report: { _ in }).restoreEverythingDemoted()
        #expect(later.restored == [])
        #expect(try journal.load() == nil)
    }

    @Test func aProcessThatWasBornSlowIsWrittenDown() throws {
        // Its parent may end before it does, and then nothing else leads to it.
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        governance.quietListed([browser])
        kernel.start(snapshot(5003, "Page", ppid: 5001))
        governance.quietListed([browser])
        #expect(!kernel.demoted.contains(5003), "it is slow already")
        let entry = try #require(try journal.load()?.entries.first { $0.identity.pid == 5003 })
        #expect(entry.appliedByThisApp)
        kernel.start(snapshot(5004, "Page", ppid: 5003))
        governance.quietListed([browser])
        #expect(try journal.load()?.entries.count == 5, "also one of the second generation")
        governance.restoreEverythingDemoted()
        #expect(Set(kernel.restored) == [browserPID, 5001, 5002, 5003, 5004])
        #expect(try journal.load() == nil)
    }

    @Test func aHelperThatSomebodyElseSlowedDownStaysSlow() throws {
        // It started long before coffee-bar touched the app.
        let (governance, kernel, journal) = threeApps()
        defer { try? journal.clear() }
        _ = kernel.setBackground(true, for: 5001)
        governance.quietListed([browser])
        governance.restoreEverythingDemoted()
        #expect(Set(kernel.restored) == [browserPID, 5002])
    }

    @Test func anAppWithManyHelpersCostsOneWrite() {
        // Every write waits for the disk, on the main thread.
        let journal = CountingJournal()
        let (governance, _, _) = threeApps(journal: journal)
        governance.quietListed([browser, music])
        #expect(journal.writes == 1)
        governance.quietListed([browser, music])
        #expect(journal.writes == 1, "nothing new, nothing written")
        governance.restoreEverythingDemoted()
        #expect(journal.writes == 2)
    }
}

private final class CountingJournal: DemotionJournalStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var record: DemotionJournalRecord?
    private var _writes = 0
    var writes: Int { lock.withLock { _writes } }

    private func set(_ entries: [DemotionEntry]) {
        lock.withLock {
            _writes += 1
            record = entries.isEmpty ? nil : DemotionJournalRecord(entries: entries)
        }
    }
    func load() throws -> DemotionJournalRecord? { lock.withLock { record } }
    func append(_ entry: DemotionEntry) throws { set((try load()?.entries ?? []) + [entry]) }
    func replace(with entries: [DemotionEntry]) throws { set(entries) }
    func clear() throws { set([]) }
}
