// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation
import Darwin

/// Puts a process into darwin background state, or takes it out again.
///
/// A seam, so the governor's ordering and its refusals can be checked without
/// moving a real process. The one real implementation is `SystemDarwinBackground`.
public protocol DarwinBackgroundSetting: Sendable {
    /// - Returns: 0 on success, otherwise the `errno` the call set.
    func setBackground(_ on: Bool, for pid: pid_t) -> Int32
}

/// The real one, over `setpriority(2)`.
public struct SystemDarwinBackground: DarwinBackgroundSetting {
    public init() {}

    /// The argument order is load-bearing and is not the one the handoff sketch
    /// used. `PRIO_DARWIN_BG` (`0x1000`, `sys/resource.h:120`) is a *prio*
    /// value, not a *which* selector: `setpriority(PRIO_DARWIN_BG, pid, 0)`
    /// returns -1/EINVAL and changes nothing at all. Per `getpriority(2)` the
    /// `which` is `PRIO_DARWIN_PROCESS` and the `prio` is `PRIO_DARWIN_BG` to
    /// demote and `0` to restore. `DemotionProbe.swift` records the same thing.
    public func setBackground(_ on: Bool, for pid: pid_t) -> Int32 {
        // `id_t` is unsigned; `id_t(pid)` would trap on a negative pid rather
        // than let the kernel reject it.
        let who = id_t(bitPattern: pid)
        errno = 0
        let rc = setpriority(PRIO_DARWIN_PROCESS, who, on ? PRIO_DARWIN_BG : 0)
        return rc == 0 ? 0 : errno
    }
}

public enum ProcGovernorError: Error, Equatable {
    /// The protected set stopped it. Carries the rule that did.
    case refused(DemotionRefusal)
    /// There is no such process. The pid may already belong to something else.
    case vanished(pid_t)
    /// The process is there, but the kernel would not say WHICH process it is.
    ///
    /// A journal entry without an identity cannot be safely restored: a later
    /// run would have only the pid to go on, and a pid is not an identity.
    /// Reachable when the process exits between the two reads.
    case unidentifiable(pid_t)
    case setBackgroundFailed(pid_t, Int32)
}

/// What one recovery did, split by the reason.
///
/// Counts alone would hide which pid fell into which bucket, and the buckets are
/// the point: three of the four are refusals to act.
public struct RecoveryReport: Equatable, Sendable {
    /// Put back, because this app demoted it and it is still the same process.
    public let restored: [pid_t]
    /// Gone. Darwin background state is an attribute of the task, so it died
    /// with the process and there is nothing to undo.
    public let gone: [pid_t]
    /// Alive, but a DIFFERENT process now holds that pid.
    public let reused: [pid_t]
    /// Already background before this app touched it, so the bit belongs to
    /// somebody else.
    public let leftAlone: [pid_t]
    /// The restore call itself failed.
    public let failed: [pid_t]

    public init(restored: [pid_t] = [], gone: [pid_t] = [], reused: [pid_t] = [],
                leftAlone: [pid_t] = [], failed: [pid_t] = []) {
        self.restored = restored
        self.gone = gone
        self.reused = reused
        self.leftAlone = leftAlone
        self.failed = failed
    }
}

/// Demotes processes coffee-bar does not own, and undoes it after a crash.
///
/// **The first thing in this repository that touches a pid it does not own.**
/// `DemotionProbe` demotes and restores `getpid()` and nothing else, which is
/// what makes it safe under a crash for free: the state lives on the task that
/// dies. That is not available here, because a demotion applied to a FOREIGN
/// process is state on THAT process and outlives whatever applied it —
/// `anExternallyDemotedProcessStaysDemotedWhenTheDemoterIsSIGKILLed` measures it.
///
/// **Recovery is a journal a later run reads back. There is no supervisor
/// process.** Carlos chose this on 2026-08-05 over a recommendation panel
/// HARD-DISSENT. The reason is that a supervisor is a second process to install,
/// keep running and keep in step — not privilege: a supervisor would not have
/// needed root, and an earlier claim that it would was wrong and was withdrawn.
///
/// **The exposure this leaves, stated plainly.** A long-lived process such as a
/// browser stays demoted until coffee-bar next starts. It is bounded by
/// construction, because darwin background state is a process attribute and so
/// dies with the process and never survives a reboot. "Bounded" can still mean
/// days. This is not solved; it is accepted, and `docs/ACCEPTED-RISKS.md` says
/// so.
///
/// **One door.** `slowDown(_:)` is the only method that puts a foreign process
/// into background state, and `entry(for:)`, which must come first, is the only
/// caller of `DemotionPolicy`.
/// `nothingOutsideTheGovernorPutsAForeignProcessIntoBackground` scans `Sources`
/// for a second call site. Issue #11 shipped the opposite shape — a value
/// bounded on the decision path and not on the display path — and traded one
/// defect for another.
public struct ProcGovernor: Sendable {
    private let policy: DemotionPolicy
    private let journal: any DemotionJournalStoring
    private let inspector: any ProcessInspecting
    private let setter: any DarwinBackgroundSetting
    private let now: @Sendable () -> Date

    /// How often, and how many seconds apart, `recover` reads again what it gave
    /// back. Together 25 ms, seven times the longest start that was measured.
    private static let looks = 5
    private static let betweenLooks: TimeInterval = 0.005

    public init(policy: DemotionPolicy,
                journal: any DemotionJournalStoring,
                inspector: any ProcessInspecting,
                setter: any DarwinBackgroundSetting,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.policy = policy
        self.journal = journal
        self.inspector = inspector
        self.setter = setter
        self.now = now
    }

    /// Puts `pid` into darwin background state, after journalling the intent.
    ///
    /// The sequence is fixed and the order is the requirement:
    ///
    /// 1. **Read** the process's current state, so the restore target is
    ///    measured and not assumed.
    /// 2. **Refuse** unless the policy allows it. Before the journal, so a
    ///    process this app never demotes never gets an entry that would make a
    ///    later run clear somebody else's bit.
    /// 3. **Identify** it, and refuse if the kernel will not say which process
    ///    it is. An entry a later run cannot match is worse than no entry.
    /// 4. **Journal** the entry and force it to stable storage.
    /// 5. **Only then** call `setpriority`.
    ///
    /// Steps 4 and 5 are in that order because a journal written afterwards is
    /// defeated by a `SIGKILL` in the window between them: the process is
    /// demoted, nothing on disk names it, and no later run can undo it.
    /// `theJournalNamesThePidBeforeSetpriorityIsCalled` reads the journal off
    /// the filesystem at the moment the call is made, so agreeing that both
    /// happened is not enough to pass.
    public func demote(_ pid: pid_t) throws {
        try journal.append(entry(for: pid))
        try slowDown(pid)
    }

    /// Slows down whole apps: every process in `pids` that the policy allows.
    ///
    /// The journal comes first here too, and all entries go into one write. Each
    /// write waits for the disk, and a browser has dozens of processes.
    ///
    /// A process that is slow already is left as it is. When it was born slow,
    /// it gets an entry.
    ///
    /// - Parameter table: who started whom, when the caller has just read it.
    /// - Returns: the processes that macOS did not slow down, with the reason.
    @discardableResult
    public func demote(all pids: Set<pid_t>, in table: ProcessTable? = nil) throws -> [pid_t: Int32] {
        let record = try journal.load()?.entries ?? []
        let slow = pids.sorted().compactMap { pid in
            inspector.snapshot(of: pid)?.isExternallyBackgrounded == false ? try? entry(for: pid) : nil
        }
        let born = bornSlow(from: record, known: record, in: table ?? inspector.processTable())
        guard !slow.isEmpty || !born.isEmpty else { return [:] }
        let again = Set(slow.map(\.identity))
        try journal.replace(with: record.filter { !again.contains($0.identity) } + slow + born)

        var refused: [pid_t: Int32] = [:]
        for entry in slow {
            do { try slowDown(entry.identity.pid) } catch ProcGovernorError.setBackgroundFailed(let pid, let code) {
                refused[pid] = code
            }
        }
        return refused
    }

    /// What the journal will say about `pid`, or the reason why it may not be
    /// slowed down.
    private func entry(for pid: pid_t) throws -> DemotionEntry {
        guard let snapshot = inspector.snapshot(of: pid) else {
            throw ProcGovernorError.vanished(pid)
        }
        if case .refused(let reason) = policy.verdict(for: snapshot) {
            throw ProcGovernorError.refused(reason)
        }
        guard let identity = inspector.identity(of: pid) else {
            throw ProcGovernorError.unidentifiable(pid)
        }
        return DemotionEntry(identity: identity, name: snapshot.name, priorFlags: snapshot.flags, demotedAt: now(),
                             coalition: inspector.coalition(of: pid))
    }

    private func slowDown(_ pid: pid_t) throws {
        let code = setter.setBackground(true, for: pid)
        guard code == 0 else {
            // The entry stays. A journal naming a process this app failed to
            // demote costs one refused restore on the next run (the entry's
            // `priorFlags` show the bit was never set), where removing it would
            // cost a stranded process if the call in fact took effect.
            throw ProcGovernorError.setBackgroundFailed(pid, code)
        }
    }

    /// Entries for the processes that have the slow state from one in `parents`:
    /// macOS copies it to every child, so they are slow and in no journal.
    ///
    /// A child is below its parent in `table`, or in the same coalition when
    /// something in between has ended. It is left alone when it is older than
    /// what this app did, since then somebody else slowed it down. And a process
    /// that only has the number of a parent now says nothing about its children.
    private func bornSlow(from parents: [DemotionEntry], known: [DemotionEntry],
                          in table: ProcessTable) -> [DemotionEntry] {
        let parents = parents.filter(\.appliedByThisApp), known = Set(known.map(\.identity))
        guard !parents.isEmpty else { return [] }
        let running = Set(parents.map(\.identity).filter { inspector.identity(of: $0.pid) == $0 })
        return table.pids.sorted().compactMap { pid in
            guard let snapshot = inspector.snapshot(of: pid), snapshot.isExternallyBackgrounded,
                  let identity = inspector.identity(of: pid), !known.contains(identity) else { return nil }
            let started = Date(timeIntervalSince1970: Double(identity.startedAtSeconds)
                               + Double(identity.startedAtMicroseconds) / 1_000_000)
            let above = table.ancestors(of: pid), coalition = inspector.coalition(of: pid)
            return parents.first {
                started >= $0.demotedAt
                    && ((running.contains($0.identity) && above.contains($0.identity.pid))
                        || (coalition != nil && $0.coalition == coalition))
            }.map {
                DemotionEntry(identity: identity, name: snapshot.name,
                              priorFlags: snapshot.flags & ~ProcSnapshot.externalDarwinBackground,
                              demotedAt: $0.demotedAt, coalition: coalition)
            }
        }
    }

    /// Undoes every demotion an earlier run recorded. Call it at start.
    ///
    /// **Four conditions, and a restore needs all four.** Each one is a separate
    /// way of promoting a process nobody asked to promote:
    ///
    /// 1. **The journal names it**, or it was born slow from one that the
    ///    journal names. Nothing else is touched. `-B` on a process that
    ///    somebody else put into background PROMOTES it, which handoff §5.6
    ///    warns about.
    /// 2. **It is still alive.** A process that exited needs nothing: the state
    ///    was an attribute of the task and died with it.
    /// 3. **It is still the SAME process.** A pid is not an identity, because
    ///    macOS reuses pids. The journal carries the start time as well, so a
    ///    pid handed out again is left alone rather than restored blindly.
    /// 4. **This app set the bit.** A process that already carried
    ///    `EXT_DARWINBG` was put there by some other tool.
    ///
    /// **What survives the recovery, and what does not.** Every entry this run
    /// acted on or REFUSED is dropped, so a later run does not act on it twice:
    /// `restored` is done, and `gone`, `reused` and `leftAlone` describe
    /// processes this run has now decided never to touch. Keeping those only
    /// ages the pids further.
    ///
    /// An entry whose restore FAILED is kept. A failure is not a refusal — the
    /// process is alive, it is still the same process, this app set the bit, and
    /// the call did not take. Dropping it would leave that process on the
    /// E-cores AND delete the only record naming it, which is the state the
    /// journal-first ordering exists to prevent, reached from the other end. One
    /// transient `EPERM` is enough. `aRestoreThatFailedKeepsItsEntryAndTheOther
    /// BucketsAreCleared` pins it and
    /// `aLaterRunRetriesTheEntryWhoseRestoreFailed` pins the retry.
    ///
    /// **Retention is bounded by the three guards above the restore.** An entry
    /// is kept only while its process is alive, is still the same process, and
    /// carries a bit this app set. Once the process exits, the next recovery
    /// classifies it `gone` before any restore is attempted and drops it. So a
    /// kept entry cannot outlive its process and the journal cannot grow a
    /// permanent tail of pids nobody can act on —
    /// `aKeptEntryDisappearsOnceItsProcessDoes`.
    ///
    /// **Children too.** macOS copies the slow state to every child, so a process
    /// that started since is slow and in no journal. Those are written down
    /// first, and then each one is due or not like any other. An app that a slow
    /// app started can be due when the one that started it is not.
    ///
    /// One of them can start another while this runs. So the children of what is
    /// back at full speed are looked for until none is found: from then on none
    /// can be born slow. What a program that starts them without an end has left
    /// at the last look stays in the journal for the next run.
    ///
    /// **A restore can be lost.** When a process starts a program, macOS makes a
    /// new task, copies the state to it, and only then puts it in the place of
    /// the old one. A restore in between goes to the old task: the call says that
    /// it worked, and the process is slow again a moment later. On macOS 26 that
    /// took 1 ms at most for a small program and 3.5 ms for one of 157 MB. So
    /// each process is watched for `looks` times `betweenLooks`, and no last try
    /// goes unseen: one that is slow at the last look counts as `failed`.
    ///
    /// - Parameters:
    ///   - table: who started whom, when the caller has just read it.
    ///   - isDue: which entries to act on. The others stay as they are.
    @discardableResult
    public func recover(in table: ProcessTable? = nil,
                        where isDue: (DemotionEntry) -> Bool = { _ in true }) throws -> RecoveryReport {
        guard let record = try journal.load()?.entries, !record.isEmpty else { return RecoveryReport() }
        let born = bornSlow(from: record, known: record, in: table ?? inspector.processTable())
        let entries = record + born
        guard !born.isEmpty || record.contains(where: isDue) else { return RecoveryReport() }

        var restored: [pid_t] = []
        var gone: [pid_t] = []
        var reused: [pid_t] = []
        var leftAlone: [pid_t] = []
        var failed: [pid_t] = []
        // The entries themselves rather than their pids: a pid can appear twice
        // in one journal with two different start times, and filtering by pid
        // afterwards would keep the wrong one.
        var keep = entries.filter { !isDue($0) }, fast: [DemotionEntry] = []

        for entry in entries.filter(isDue) {
            let pid = entry.identity.pid

            guard inspector.snapshot(of: pid) != nil else {
                gone.append(pid)
                continue
            }
            // An unreadable identity lands here too, and belongs here: the
            // kernel refuses the privileged record for another user's process,
            // so a pid that now answers that way is not the process this app
            // demoted.
            guard inspector.identity(of: pid) == entry.identity else {
                reused.append(pid)
                continue
            }
            guard entry.appliedByThisApp else {
                leftAlone.append(pid)
                continue
            }

            giveBack(entry)
        }

        func giveBack(_ entry: DemotionEntry) {
            if setter.setBackground(false, for: entry.identity.pid) == 0 {
                restored.append(entry.identity.pid)
                fast.append(entry)
            } else {
                failed.append(entry.identity.pid)
                keep.append(entry)
            }
        }

        func isSlowAgain(_ entry: DemotionEntry) -> Bool {
            inspector.identity(of: entry.identity.pid) == entry.identity
                && inspector.snapshot(of: entry.identity.pid)?.isExternallyBackgrounded == true
        }

        /// Takes back what `giveBack` said about these.
        func forget(_ entries: [DemotionEntry]) {
            let lost = Set(entries.map(\.identity))
            fast.removeAll { lost.contains($0.identity) }
            restored.removeAll { pid in lost.contains { $0.pid == pid } }
        }

        var mayHaveChildren = true
        for look in 1...Self.looks where !fast.isEmpty {
            Thread.sleep(forTimeInterval: Self.betweenLooks)
            let lost = fast.filter(isSlowAgain)
            var late: [DemotionEntry] = []
            if mayHaveChildren {
                // Part of a coalition can stay slow on purpose. Then being in it does
                // not say from whom a process has its state, and only its parents do.
                let stillSlow = Set(keep.compactMap(\.coalition))
                let parents = fast.map { $0.coalition.map(stillSlow.contains) == true ? $0.withoutCoalition : $0 }
                late = bornSlow(from: parents, known: entries + fast + keep, in: inspector.processTable())
            }
            forget(lost)
            if look == Self.looks {
                failed += (lost + late).map(\.identity.pid)
                keep += lost + late
            } else {
                (lost + late).forEach(giveBack)
                mayHaveChildren = !(lost + late).isEmpty
            }
        }

        try journal.replace(with: keep)
        return RecoveryReport(restored: restored, gone: gone, reused: reused,
                              leftAlone: leftAlone, failed: failed)
    }
}
