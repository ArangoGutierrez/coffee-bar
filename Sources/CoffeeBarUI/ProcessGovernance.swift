// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Darwin
import CoffeeBarCore
import CoffeeBarPower

/// What the trigger decided this time round.
public enum QuietOthersDecision: Equatable, Sendable {

    /// All four conditions hold: slow down the apps that the user listed.
    case quiet

    /// At least one condition does not hold: undo everything this app demoted.
    case restore
}

/// Reports the FIRST failure of a run of failures, and stays quiet after it.
///
/// `ProcessGovernance.restoreEverythingDemoted()` runs on the 30-second ticker,
/// so a journal file it cannot read reports the same failure about 2900 times a
/// day for as long as the app runs. Measured at 5 lines for 5 ticks. The signal
/// is in the FIRST line; every line after it is noise, and the noise buries
/// whatever is reported next.
///
/// **Edge-triggered on the attempt, and NEVER on the message text.** The first
/// draft compared the whole message and it did not work: `String(describing:)`
/// of a `DecodingError` prints the underlying `NSError`'s `UserInfo`, which is a
/// DICTIONARY, so its keys come out in hash order and two reports of one
/// unchanged file differ. Measured — five ticks over one corrupt file produced
/// `UserInfo={NSJSONSerializationErrorIndex=1, NSDebugDescription=…}` and
/// `UserInfo={NSDebugDescription=…, NSJSONSerializationErrorIndex=1}`,
/// alternating. Any rule keyed on that text is a rule keyed on a hash seed.
///
/// LIMIT, stated rather than hidden: two DIFFERENT failures with no successful
/// attempt between them report once, not twice. That is the price of not keying
/// on the text. `succeeded()` runs after every attempt that does not throw, so a
/// failure that returns after a good run is reported again — without it this
/// would be a switch that turns reporting off for ever.
/// `aFailureThatReturnsAfterAGoodRunIsReportedAgain` holds that half.
///
/// A class inside a `Sendable` struct on purpose. Every copy of a
/// `ProcessGovernance` then shares ONE box, which is what makes "once" mean once
/// for the process rather than once per copy — and the struct is copied on every
/// call, because that is what passing a struct does.
final class FailureEdge: @unchecked Sendable {
    private let lock = NSLock()
    private var failing = false

    /// True when the previous attempt did NOT fail, so this failure is news.
    func isNews() -> Bool {
        lock.withLock {
            defer { failing = true }
            return failing == false
        }
    }

    /// Records an attempt that did not throw, so the next failure is reported.
    func succeeded() { lock.withLock { failing = false } }
}

/// The composition root for process demotion.
///
/// **This is the type that makes `ProcGovernor` reachable.** It is in
/// `CoffeeBarUI` and not in `CoffeeBarPower` for two reasons that agree. It
/// needs AppKit, which the power layer does not import. And every optional
/// protection `DemotionPolicy` takes is live state that only the running
/// application can measure, which is the same reason `CoffeeBarGovernorHarness`
/// builds its policy in `main.swift`.
///
/// **Every optional protection is supplied here, on every call.**
/// `DemotionPolicy.init` defaults `agentPIDs`, `frontmostPID`, `ancestorPIDs`
/// and `extraProtectedNames` to empty, so four of its nine deny rules are OFF
/// unless a caller fills them — and no caller but this one can. Leaving any of
/// them at its default is not a missing feature, it is a protection silently
/// removed. `theAppLayerSuppliesEveryOptionalProtectionToDemotionPolicy` refuses
/// a construction here that omits one, and four checks in
/// `ProcessGovernance_test.swift` measure each rule biting.
///
/// **Correctly bounded, so do not read more into it than is there.** The
/// demotable set is opt-in and empty by default, so nothing on the machine is
/// demotable until a user names something. The hazard this closes is "the user
/// named Slack and Slack is in front", not "anything can be demoted".
public struct ProcessGovernance: Sendable {

    /// coffee-bar's own executables, which no user list may reach.
    ///
    /// The `selfPID` and `selfPGID` rules do not cover these. `coffeebar-hook`
    /// runs on EVERY agent tool call and is spawned by the agent tool, so it
    /// belongs to the AGENT's process group rather than to coffee-bar's — a
    /// user who named it would put a brake on every tool call an agent makes,
    /// through the one component whose contract is that it never delays the
    /// agent. The names are the `Package.swift` product names, which is what the
    /// kernel reports for each.
    public static let ownExecutableNames: Set<String> = [
        "coffee-bar",
        "coffeebar",
        "coffeebar-hook",
        "coffee-bar-probe",
    ]

    private let applications: any RunningApplicationsProviding
    private let inspector: any ProcessInspecting
    private let journal: any DemotionJournalStoring
    private let setter: any DarwinBackgroundSetting
    private let selfPID: pid_t
    private let selfUID: uid_t
    private let selfPGID: pid_t
    private let report: @Sendable (String) -> Void

    /// Shared by every copy of this struct, which is what makes "reported once"
    /// mean once for the process. Built here rather than injected: it is state
    /// this type owns, and no caller has anything to say about it.
    private let reported = FailureEdge()

    /// Every default is the REAL implementation, for the reason `ServingModel`'s
    /// listener default is: a null default lets a missing wire ship silently.
    /// The identity values are read once at construction, because none of them
    /// can change for the life of a process.
    ///
    /// - Parameter report: where a failure this type cannot rethrow goes. A seam
    ///   because the alternative is a check that reads Console.app. The message
    ///   is passed as an ARGUMENT and never as the format string: an error
    ///   description is text this process did not write, and a `%s` in it would
    ///   send `NSLog` reading from a pointer that is not there.
    public init(applications: any RunningApplicationsProviding = WorkspaceApplications(),
                inspector: any ProcessInspecting = SystemProcessInspector(),
                journal: any DemotionJournalStoring = FileDemotionJournalStore(),
                setter: any DarwinBackgroundSetting = SystemDarwinBackground(),
                selfPID: pid_t = getpid(),
                selfUID: uid_t = getuid(),
                selfPGID: pid_t = pid_t(getpgrp()),
                report: @escaping @Sendable (String) -> Void = { NSLog("%@", $0) }) {
        self.applications = applications
        self.inspector = inspector
        self.journal = journal
        self.setter = setter
        self.selfPID = selfPID
        self.selfUID = selfUID
        self.selfPGID = selfPGID
        self.report = report
    }

    /// Whether to quiet anything right now. Carlos settled these four, and they
    /// are an AND.
    ///
    /// 1. the machine is **on battery** — handoff §1.3 makes power triage an
    ///    on-battery behaviour;
    /// 2. at least one **agent is working** — with no work to give the
    ///    performance cores to, demoting the user's applications is a cost with
    ///    nothing behind it;
    /// 3. the user has **listed an app**, which is the first opt-in;
    /// 4. the **switch is on** — the second opt-in.
    ///
    /// **PURE, and every input is a value the caller measured.** That is what
    /// makes the four checks proving the AND synchronous: they call this, read
    /// the answer, and no clock takes part. An absence asserted after a wait —
    /// "nothing was demoted yet" — passes under load whether the wiring is right
    /// or not.
    ///
    /// `static`, because it reads none of this type's state, and a check that
    /// wants to ask it a question should not have to build a governor first.
    ///
    /// **Condition 2 is a COUNT of working sessions and never a set of pids,
    /// and that is measured rather than a preference.** Only the hook command
    /// names the agent's process. For an agent wired with the `curl` line a
    /// condition on pids would be false for ever: the switch on, the list
    /// configured, the battery discharging, and nothing happening.
    /// `aWorkingSessionWithNoPidStillMeetsTheAgentCondition` holds it.
    public static func decision(onBattery: Bool,
                                workingAgentCount: Int,
                                listed: Set<String>,
                                demotableNames: Set<String>,
                                quietEverythingElse: Bool) -> QuietOthersDecision {
        guard onBattery,
              workingAgentCount > 0,
              !listed.isEmpty || !demotableNames.isEmpty,
              quietEverythingElse
        else { return .restore }
        return .quiet
    }

    /// Decides, then makes the machine match. Safe to call on the ticker.
    ///
    /// SYNCHRONOUS from end to end. Everything it does is finished when it
    /// returns, so a caller — and a check — reads the result immediately and
    /// never has to wait to find out that nothing happened.
    ///
    /// - Parameters:
    ///   - workingAgentCount: how many sessions are doing work, which drives
    ///     condition 2.
    ///   - protectedAgentPIDs: every agent coffee-bar tracks, working or not.
    ///     WIDER than the working sessions on purpose: an agent blocked on the
    ///     user is still an agent, and demoting it is still self-defeating.
    ///
    ///     Only the hook command names its process. An agent wired with the
    ///     `curl` line is missing here, and is known by the path of its program.
    ///   - listed: the identifiers of the apps that the user listed.
    ///   - demotableNames: the older setting, by the names of the kernel.
    @discardableResult
    public func reconcile(onBattery: Bool,
                          workingAgentCount: Int,
                          protectedAgentPIDs: Set<pid_t>,
                          listed: Set<String>,
                          demotableNames: Set<String>,
                          quietEverythingElse: Bool) -> QuietOthersDecision {
        let decision = Self.decision(onBattery: onBattery,
                                     workingAgentCount: workingAgentCount,
                                     listed: listed,
                                     demotableNames: demotableNames,
                                     quietEverythingElse: quietEverythingElse)

        switch decision {
        case .quiet:
            quiet(listed: listed, demotableNames: demotableNames, protectedAgentPIDs: protectedAgentPIDs)
        case .restore:
            restoreEverythingDemoted()
        }
        return decision
    }

    /// Undoes every demotion this app recorded, and nothing else.
    ///
    /// Call it at launch and on a clean exit. Both are the same operation: the
    /// journal names what to undo, and an entry outlives whatever wrote it.
    ///
    /// It restores what the JOURNAL names and never what is running.
    /// `setpriority(PRIO_DARWIN_PROCESS, pid, 0)` on a process that was already
    /// background PROMOTES it — handoff §5.6 — so a sweep over the running
    /// applications would speed up processes their own authors put on the
    /// E-cores. `restoringPromotesNothingTheJournalDoesNotName` holds it.
    public func restoreEverythingDemoted() {
        attempt("restore demoted processes") {
            // Nothing is recorded, so there is nothing to undo. Deciding that
            // costs one read of a file that usually does not exist, and it is
            // the ORDINARY answer: no app is listed by default, so `reconcile`
            // lands on `.restore` on every tick of every user who never opted
            // in. `aTickThatRestoresNothingMeasuresNothing` holds that no more
            // than that read is spent.
            guard try hasSlowProcesses() else { return }
            try makeGovernor(slow: [], family: []).recover()
        }
    }

    /// Gives an app back its speed when the user goes to it. The next tick is up
    /// to 30 seconds away, and an app that the user looks at must not be slow.
    public func applicationCameToFront(_ pid: pid_t) {
        attempt("restore the app in front") {
            guard try hasSlowProcesses() else { return }
            let table = inspector.processTable()
            let app = table.descendants(of: pid).union([pid])
            try makeGovernor(slow: [], family: []).recover(in: table) { app.contains($0.identity.pid) }
        }
    }

    /// `try` and never `try?`. A journal that will not decode must not read as
    /// "nothing was demoted", or every process that it names stays slow.
    private func hasSlowProcesses() throws -> Bool { try journal.load()?.entries.isEmpty == false }

    /// Reported and not rethrown: this runs at launch and on the ticker, and an
    /// unreadable journal must not stop the app. The entries stay on disk, so
    /// the next run tries again. Reported ONCE for each run of failures, or a
    /// journal that is broken writes the same line every 30 seconds.
    private func attempt(_ what: String, _ body: () throws -> Void) {
        do {
            try body()
            reported.succeeded()
        } catch {
            let message = "coffee-bar: could not \(what): \(error)"
            if reported.isNews() { report(message) }
        }
    }

    /// Slows down the listed apps, each with everything it started, and gives
    /// back what is no longer among them: an app that the user went to, or took
    /// off the list, or that runs an agent now.
    private func quiet(listed: Set<String>, demotableNames: Set<String>, protectedAgentPIDs: Set<pid_t>) {
        attempt("quiet the listed apps") {
            let table = inspector.processTable()
            let family = table.family(ofAgents: protectedAgentPIDs)
            let slow = processes(ofListed: listed, demotableNames: demotableNames, in: table, sparing: family)
            let governor = makeGovernor(slow: slow, family: family)
            try governor.recover(in: table) { !slow.contains($0.identity.pid) }
            for (pid, code) in try governor.demote(all: slow, in: table) {
                NSLog("coffee-bar: could not quiet pid \(pid): error \(code)")
            }
        }
    }

    /// The processes of the listed apps. An app in the family of an agent, the
    /// app in front and an app that is never touched keep all of theirs, also
    /// where a listed app started them.
    private func processes(ofListed listed: Set<String>, demotableNames: Set<String>, in table: ProcessTable,
                           sparing family: Set<pid_t>) -> Set<pid_t> {
        func tree(_ pid: pid_t) -> Set<pid_t> { table.descendants(of: pid).union([pid]) }
        let front = applications.frontmostApplicationPID()
        var slow: Set<pid_t> = [], spared = family
        for app in applications.runningApplications() where app.pid > 0 {
            if app.pid == front || family.contains(app.pid) || ListedApps.isProtected(app.id) {
                spared.formUnion(tree(app.pid))
            } else if ListedApps.covers(app, listed: listed) || isNamed(app, in: demotableNames) {
                slow.formUnion(tree(app.pid))
            }
        }
        return slow.subtracting(spared)
    }

    private func isNamed(_ app: RunningApp, in demotableNames: Set<String>) -> Bool {
        !demotableNames.isEmpty && inspector.snapshot(of: app.pid).map { demotableNames.contains($0.name) } == true
    }

    /// The one place a `DemotionPolicy` is built outside the library.
    ///
    /// One place, so the four optional protections are filled once and cannot
    /// drift between the demote path and the restore path.
    ///
    /// **`internal` rather than `private`, so a check can ask THIS root what it
    /// decides about one process and read the REASON.** `reconcile` cannot
    /// answer that: it catches `ProcGovernorError.refused(_)` and drops the
    /// case, deliberately, because reporting every refusal would write one line
    /// per running application per pass. A check that composed its own policy
    /// instead would answer about a policy this product never builds — so a
    /// wrong argument to `ancestors(of:)` here would not appear in it, which is
    /// exactly the hole `anAncestorOfCoffeeBarIsRefusedEvenWhenTheUserNamedIt`
    /// had until 2026-08-06.
    func policy(demotableNames: Set<String> = [],
                demotablePIDs: Set<pid_t> = [],
                protectedAgentPIDs: Set<pid_t>) -> DemotionPolicy {
        DemotionPolicy(demotableNames: demotableNames,
                       demotablePIDs: demotablePIDs,
                       agentPIDs: protectedAgentPIDs,
                       frontmostPID: applications.frontmostApplicationPID(),
                       selfPID: selfPID,
                       selfUID: selfUID,
                       selfPGID: selfPGID,
                       ancestorPIDs: inspector.ancestors(of: selfPID),
                       extraProtectedNames: Self.ownExecutableNames)
    }

    private func makeGovernor(slow: Set<pid_t>, family: Set<pid_t>) -> ProcGovernor {
        ProcGovernor(
            policy: policy(demotablePIDs: slow, protectedAgentPIDs: family),
            journal: journal,
            inspector: inspector,
            setter: setter)
    }
}
