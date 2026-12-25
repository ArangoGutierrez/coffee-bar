// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarPower

private struct FakeRunner: CommandRunning {
    let result: CommandResult
    func run(_ executable: String, _ arguments: [String],
             timeout: TimeInterval) throws -> CommandResult {
        result
    }
}

private struct RecordingRunner: CommandRunning, @unchecked Sendable {
    final class Box: @unchecked Sendable { var calls: [[String]] = [] }
    let box = Box()
    let result: CommandResult
    func run(_ executable: String, _ arguments: [String],
             timeout: TimeInterval) throws -> CommandResult {
        box.calls.append([executable] + arguments)
        return result
    }
}

@Test func readsSleepDisabledTrueFromPmsetOutput() throws {
    let runner = FakeRunner(result: CommandResult(
        exitCode: 0, stdout: "System-wide power settings:\n SleepDisabled\t1\n",
        stderr: ""))
    let c = PmsetSleepDisabledController(runner: runner)
    #expect(try c.isEnabled() == true)
}

@Test func readsSleepDisabledFalseWhenKeyAbsent() throws {
    // Verified on macOS 26.5.2: when unset, pmset -g omits the key entirely.
    let runner = FakeRunner(result: CommandResult(
        exitCode: 0, stdout: "System-wide power settings:\n DestroyFVKeyOnStandby\t0\n",
        stderr: ""))
    let c = PmsetSleepDisabledController(runner: runner)
    #expect(try c.isEnabled() == false)
}

@Test func readsSleepDisabledFalseWhenExplicitlyZero() throws {
    let runner = FakeRunner(result: CommandResult(
        exitCode: 0, stdout: " SleepDisabled\t0\n", stderr: ""))
    let c = PmsetSleepDisabledController(runner: runner)
    #expect(try c.isEnabled() == false)
}

@Test func isEnabledIssuesTheExactReadInvocation() throws {
    // `FakeRunner` DISCARDS its arguments and every other isEnabled() test uses
    // it, so the read's argv was pinned by nothing at all: `isEnabled()` could
    // have issued ANY invocation — including a WRITE one — and the suite would
    // have stayed green. For a flag that survives reboot, pinning this is the
    // one guarantee the seam exists to provide.
    let runner = RecordingRunner(result: CommandResult(
        exitCode: 0, stdout: " SleepDisabled\t1\n", stderr: ""))
    let c = PmsetSleepDisabledController(runner: runner)
    #expect(try c.isEnabled() == true)
    #expect(runner.box.calls == [["/usr/bin/pmset", "-g"]])
}

@Test func malformedSleepDisabledValueThrowsRatherThanReadingAsOff() {
    // Reading an uninterpretable value as "off" is the dangerous direction: the
    // caller concludes there is nothing to revert and leaves a genuinely-held
    // flag set across reboot. `==` and `!=` on the parsed field agree on every
    // value pmset actually prints, so only a malformed one tells them apart.
    let runner = FakeRunner(result: CommandResult(
        exitCode: 0,
        stdout: "System-wide power settings:\n SleepDisabled\tyes\n", stderr: ""))
    #expect(throws: PowerControlError.unreadableState("SleepDisabled=yes")) {
        try PmsetSleepDisabledController(runner: runner).isEnabled()
    }
}

@Test func anAbsentKeyStaysFalseAlongsideValuesWeDoNotParse() throws {
    // The throw is scoped to the SleepDisabled key. An absent key stays false —
    // verified real behaviour, pmset -g omits it when unset — and a neighbouring
    // key carrying a value this parser does not understand is none of its
    // business. Without this, widening the throw to every line would pass.
    let runner = FakeRunner(result: CommandResult(
        exitCode: 0,
        stdout: """
        System-wide power settings:
         SleepDisabledButNotReally\tyes
         DestroyFVKeyOnStandby\t0

        """,
        stderr: ""))
    #expect(try PmsetSleepDisabledController(runner: runner).isEnabled() == false)
}

@Test func nonZeroExitOnReadThrows() {
    let runner = FakeRunner(result: CommandResult(
        exitCode: 1, stdout: "", stderr: "pmset: boom"))
    let c = PmsetSleepDisabledController(runner: runner)
    #expect(throws: PowerControlError.self) { try c.isEnabled() }
}

/// `pmset` as macOS ships it: a write that macOS refuses prints to standard
/// output and EXITS 0. Read out of the binary's code on macOS 26.7.3, where
/// `main` returns 0 on that path; nothing here runs the real one.
final class PmsetDouble: CommandRunning, @unchecked Sendable {
    var disabled: Bool
    var refusesWrites = false
    var unreadable = false
    /// After this many calls every one fails, as when no process can start.
    var worksFor = Int.max
    /// How many reads after a write still show the old value.
    var staleReads = 0
    private var before = false
    private(set) var calls: [[String]] = []

    init(disabled: Bool = false) { self.disabled = disabled }

    func run(_ executable: String, _ arguments: [String],
             timeout: TimeInterval) throws -> CommandResult {
        calls.append([executable] + arguments)
        guard calls.count <= worksFor else {
            return CommandResult(exitCode: 1, stdout: "", stderr: "no more processes")
        }
        if arguments == ["-g"] {
            if unreadable { return CommandResult(exitCode: 1, stdout: "", stderr: "no answer") }
            var shown = disabled
            if staleReads > 0 { staleReads -= 1; shown = before }
            return CommandResult(exitCode: 0, stdout: " SleepDisabled\t\(shown ? 1 : 0)\n", stderr: "")
        }
        guard arguments.starts(with: ["-a", "disablesleep"]) else {
            return CommandResult(exitCode: 0, stdout: "", stderr: "")
        }
        if refusesWrites {
            return CommandResult(exitCode: 0, stdout: "'pmset' failed to set the value.\n", stderr: "")
        }
        before = disabled
        disabled = arguments.last == "1"
        return CommandResult(exitCode: 0, stdout: "", stderr: "")
    }
}

@Test(arguments: [true, false])
func setIssuesTheExactInvocationAndReadsTheResultBack(on: Bool) throws {
    let pmset = PmsetDouble(disabled: !on)
    try PmsetSleepDisabledController(runner: pmset).set(on)
    #expect(pmset.calls == [["/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"],
                            ["/usr/bin/pmset", "-g"]])
}

@Test func aWriteThatMacOSRefusesIsAnErrorAlthoughPmsetExitsZero() {
    // Named bug this catches: `set` believed the exit code. The helper then
    // cleared its journal, stopped its watchdog and announced that sleep was
    // restored while it was still disabled.
    let pmset = PmsetDouble(disabled: true)
    pmset.refusesWrites = true
    #expect(throws: PowerControlError.notApplied("'pmset' failed to set the value.")) {
        try PmsetSleepDisabledController(runner: pmset, readBackPause: 0).set(false)
    }
}

@Test func aSettingThatMovesAMomentLaterIsNotARefusal() throws {
    let pmset = PmsetDouble(disabled: true)
    pmset.staleReads = 3
    try PmsetSleepDisabledController(runner: pmset, readBackPause: 0).set(false)
    #expect(!pmset.disabled)
}

@Test func aWriteWhoseResultCannotBeReadIsAnError() {
    let pmset = PmsetDouble(disabled: true)
    pmset.unreadable = true
    #expect(throws: PowerControlError.commandFailed(exitCode: 1, stderr: "no answer")) {
        try PmsetSleepDisabledController(runner: pmset, readBackPause: 0).set(false)
    }
}

@Test func setSurfacesFailureWithExitCodeAndStderr() {
    let runner = FakeRunner(result: CommandResult(
        exitCode: 1, stdout: "", stderr: "must be run as root"))
    let c = PmsetSleepDisabledController(runner: runner)
    #expect(throws: PowerControlError.commandFailed(
        exitCode: 1, stderr: "must be run as root")) { try c.set(true) }
}

@Test func realRunnerSurfacesExitCodeFromAFailingBinary() throws {
    // Failure is injected with a real failing executable on disk, NOT by
    // corrupting the environment. Environment tricks such as
    // TMPDIR=/nonexistent only fail inside the agent sandbox and are
    // theatre in CI and user shells.
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("cb-shim-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let shim = dir.appendingPathComponent("pmset")
    try Data("#!/bin/sh\necho 'must be run as root' >&2\nexit 3\n".utf8)
        .write(to: shim)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: shim.path)

    let runner = SystemCommandRunner()
    let result = try runner.run(shim.path, ["-a", "disablesleep", "1"])
    #expect(result.exitCode == 3)                       // exact rc, not != 0
    #expect(result.stderr.contains("must be run as root"))
}

@Test func realRunnerDrainsBothPipesConcurrently() throws {
    // Draining stdout to EOF and only then reading stderr deadlocks both
    // processes as soon as a child fills the 64 KB stderr pipe buffer: the
    // child blocks writing stderr, so it never closes stdout, so the parent
    // never returns from the stdout read. Measured on macOS 26.5.2 against
    // the sequential-read version: 32 KB of stderr passed in 0.38 s, 1 MB
    // hung indefinitely (killed at 90 s).
    //
    // The shim bounds itself with a background SIGTERM so a regression fails
    // in ~20 s with a wrong exit code rather than hanging the suite forever.
    // The watchdog subshell's own stderr goes to /dev/null so it does not
    // hold the pipe open on the success path.
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("cb-drain-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let shim = dir.appendingPathComponent("noisy")
    let script = #"""
    #!/bin/sh
    ( sleep 20; kill -TERM $$ ) >/dev/null 2>&1 &
    awk 'BEGIN{for(i=0;i<20000;i++) print "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}' >&2
    exit 3

    """#
    try Data(script.utf8).write(to: shim)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: shim.path)

    let result = try SystemCommandRunner().run(shim.path, [])
    // The exit code is the discriminating assertion: a deadlocked run only
    // unblocks once the watchdog SIGTERMs the shim, so it reports 15, not 3.
    // Measured against the sequential-read version: exitCode 15 after 20.5 s.
    #expect(result.exitCode == 3)
    // stderr does arrive in full either way -- awk drains into the pipe once
    // the parent unblocks -- so this pins the payload, not the deadlock.
    #expect(result.stderr.count > 1_000_000)
}

@Test func realRunnerRunsItsReadersWithoutAFreeSharedPoolWorker() throws {
    // `run()` blocks its caller until BOTH pipe readers finish. While the
    // readers lived on `DispatchQueue.global()`, that made the call depend on
    // two free workers from a pool that is bounded and shared by the whole
    // process — so a caller holding pool threads deadlocked against itself and
    // `run()` reported `timedOut` for a child that had already exited.
    //
    // This is what turned CI red while the suite stayed green here. Swift
    // Testing runs test bodies on a pool sized from the core count; a GitHub
    // macos-15 runner has 3 cores and this machine has 14, so the runner
    // saturated where the laptop never came close. Measured on the shipped
    // runner with the pool held: `run()` against `echo hello` threw
    // timedOut(after: 10.0) at 10.002 s, against 0.526 s with the pool free.
    //
    // Not cosmetic beyond the suite: M5's privileged watchdog calls `run()` in
    // a loop for days and the menu-bar app calls it from its own task pool.
    //
    // The saturation point is DISCOVERED rather than assumed, because it
    // tracks the core count: occupiers are added until one fails to reach a
    // thread, which is the exact condition under test on any host.
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("cb-pool-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let shim = dir.appendingPathComponent("quiet")
    try Data("#!/bin/sh\necho hello\nexit 0\n".utf8).write(to: shim)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: shim.path)

    // 256 is chosen to sit far above the pool's hard ceiling on any host —
    // measured at 70 on this 14-core machine, and lower on a 3-core runner —
    // so the queue is guaranteed to have work left over once the pool stops
    // handing out workers.
    let occupiers = 256
    let release = DispatchSemaphore(value: 0)
    // Released on every path, including a thrown `run()`, so a failure here
    // cannot leave the pool held for the rest of the suite. Blocks that never
    // reached a thread take their signal whenever they do start, so the count
    // balances either way.
    defer { for _ in 0..<occupiers { release.signal() } }
    for _ in 0..<occupiers {
        DispatchQueue.global().async { release.wait() }
    }

    // Saturation is CONFIRMED, not assumed. An earlier version of this test
    // stopped at the first occupier that was slow to start; that read a
    // transient stall as saturation, so the pool still had room to grow and
    // the test passed against the unfixed runner inside the full suite. It
    // discriminated only under `--filter`, which is no guard at all.
    //
    // A probe block that cannot reach a thread within a second, three times
    // running, means the pool is handing out nothing. The window is generous
    // against a slow ramp: the kernel adds workers on the order of 200 ms
    // apart as the held ones block.
    var consecutiveStalls = 0
    while consecutiveStalls < 3 {
        let probeRan = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { probeRan.signal() }
        if probeRan.wait(timeout: .now() + 1) == .timedOut {
            consecutiveStalls += 1
        } else {
            consecutiveStalls = 0
        }
    }

    // The discriminating assertion. What it discriminates is a reader that
    // NEVER gets a thread, and that failure is UNBOUNDED: a starved reader
    // times out at 2 s, at 30 s, at any budget at all. The number therefore
    // carries none of the discriminating power — it only decides how much
    // ordinary scheduling delay on a loaded host gets misread as starvation.
    //
    // 2 s misread it. The M2 audit measured this test red on 2 of 33
    // full-suite runs, and the mechanism reproduces on demand: with 56 CPU
    // hogs held against this 14-core machine, `run()` threw
    // timedOut(after: 2.0) for a child that writes 6 bytes and exits.
    //
    // How long the healthy call ACTUALLY takes under that load varies far more
    // than one sample suggests. Two independent measurements, same machine,
    // same 56 hogs, one sample each: 8.43 s and 22.97 s. Do not derive a
    // headroom ratio from either — an earlier version of this comment did, and
    // the figure did not reproduce.
    //
    // 120 s, not 30 s, for one reason: CI is a THREE-core GitHub runner and
    // this box has fourteen. A healthy call already reached 22.97 s here, which
    // is 77% of a 30 s budget, so 30 s leaves CI no margin and the flake simply
    // moves to the machine that matters. The budget is a CEILING, not a
    // duration — on an idle host the child writes 6 bytes and exits in
    // milliseconds — so a larger one costs nothing on the happy path.
    //
    // 120 s still discriminates with 2x margin: a starved reader was measured
    // still blocked at 240 s, because 256 occupiers sit ahead of it FIFO and
    // the pool never reaches it. That is the only shape the failure under test
    // can take, and no budget masks it.
    let result = try SystemCommandRunner().run(shim.path, [], timeout: 120)
    #expect(result.exitCode == 0)
    #expect(result.stdout == "hello\n")
}

@Test func realRunnerTimesOutWhenChildClosesOutputBeforeExit() {
    let started = Date()
    #expect(throws: CommandError.timedOut(after: 0.2)) {
        try SystemCommandRunner().run("/bin/sh", ["-c", "exec 1>&- 2>&-; exec /bin/sleep 3"], timeout: 0.2)
    }
    #expect(Date().timeIntervalSince(started) < 2)
}

@Test func realRunnerTimesOutDuringContinuousOutput() {
    let started = Date()
    #expect(throws: CommandError.timedOut(after: 0.2)) {
        try SystemCommandRunner().run("/usr/bin/yes", [], timeout: 0.2)
    }
    #expect(Date().timeIntervalSince(started) < 2)
}

@Test func realRunnerTimesOutRatherThanWaitingOnALeakedGrandchild() throws {
    // Waiting for EOF on the pipes waits on whoever HOLDS them, which is not
    // necessarily the child: a child that exits immediately can leave a
    // backgrounded grandchild with the inherited write ends still open.
    // Measured against the unbounded runner: run() blocked for 12.35 s on a
    // child that had already exited, and folded the grandchild's late bytes
    // into stdout as if the child had written them. Tasks 8-12 and M5 all
    // shell out through this seam.
    //
    // Bounded by the elapsed-time assertion below rather than by
    // swift-testing's `.timeLimit`, which reports the test red but still lets
    // the process hang.
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("cb-leak-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let shim = dir.appendingPathComponent("leaky")
    let script = #"""
    #!/bin/sh
    ( sleep 20; echo late ) &
    echo early
    exit 0

    """#
    try Data(script.utf8).write(to: shim)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: shim.path)

    let started = Date()
    #expect(throws: CommandError.timedOut(after: 1)) {
        try SystemCommandRunner().run(shim.path, [], timeout: 1)
    }
    let elapsed = Date().timeIntervalSince(started)
    // The discriminating assertion. Unbounded, this call returns only once the
    // 20 s grandchild exits; 5 s leaves room for a loaded machine while staying
    // nowhere near 20.
    #expect(elapsed < 5)
}

/// Open descriptors of THIS process. Counted by listing `/dev/fd` rather than
/// by shelling out to `lsof`, which would spawn a process and open pipes of
/// its own — perturbing the very number being measured.
private func openFileDescriptorCount() throws -> Int {
    try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
}

@Test func realRunnerDoesNotStrandPipeDescriptorsAcrossRepeatedCalls() throws {
    // `Pipe` does not close its descriptors when it is deallocated, and
    // `Process` takes ownership of only the two WRITE ends — it invalidates
    // those during spawn. Nothing owned the read ends but `run()` itself,
    // which dropped them: measured +2 descriptors per SUCCESSFUL call, linear
    // and unbounded. Census sampled every 8 calls over 40 was
    // [6, 22, 38, 54, 70, 86] both before and after the timeout work, so the
    // leak long predates it.
    //
    // Why this is not cosmetic. M5's privileged watchdog calls this in a loop
    // for days. The first thing to fail once the descriptor table is exhausted
    // is `run()`'s own `dup()` of the read end, and that failure used to fall
    // back to reading the SHARED descriptor — the exact unsafe path the dup
    // was introduced to prevent. The leak is what made EMFILE reachable, so
    // the safety mechanism degraded precisely when it was needed.
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("cb-fd-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let shim = dir.appendingPathComponent("quiet")
    try Data("#!/bin/sh\necho hello\nexit 0\n".utf8).write(to: shim)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: shim.path)

    let runner = SystemCommandRunner()
    // One warm-up call outside the measurement so lazily-created globals
    // (dispatch worker queues, the loader's caches) are already charged.
    _ = try runner.run(shim.path, [])

    let before = try openFileDescriptorCount()
    for _ in 0..<200 {
        let result = try runner.run(shim.path, [])
        // The runs must actually SUCCEED, or a `run()` that failed fast would
        // satisfy the descriptor assertion without doing the work.
        #expect(result.exitCode == 0)
        #expect(result.stdout == "hello\n")
    }
    let after = try openFileDescriptorCount()

    // The discriminating assertion. Unfixed this delta is +400 — the leak is
    // +2 per successful call — and fixed it is the parallel ramp alone.
    //
    // Two invariants fix both numbers:
    //
    //   1. The bound clears the ramp, with margin. The descriptor count is
    //      process-global, so this test charges itself every descriptor the
    //      tests running beside it hold open between the two samples. The
    //      sibling below measured that ramp over 8 full-suite runs: deltas of
    //      16, 19, 21, 17, 21, 22, 18 and -1. A bound of 20 therefore sat
    //      BELOW the worst of it and tripped in three of those eight, which is
    //      issue #57. 100 is 4.5x the worst ramp observed, matching the margin
    //      the sibling has since run clean on.
    //   2. The bound stays a factor of four under the leak it exists to catch.
    //      2 x 200 = 400 descriptors unfixed, against a bound of 100.
    //
    // 200 is then the smallest count invariant 2 allows for that bound. It is
    // kept to that minimum rather than raised to the sibling's 400 because
    // this path spawns a REAL process per iteration and the sibling's does
    // not: measured 1.6 s at 40 iterations and 4.9 s at 200, or about 20 ms a
    // spawn. The ramp is a fixed offset that does not grow with the count, so
    // the extra iterations buy signal and no extra noise.
    #expect(after - before <= 100,
            "descriptor count grew by \(after - before) over 200 runs (\(before) -> \(after))")
}

@Test func realRunnerDoesNotStrandPipeDescriptorsWhenTheSpawnItselfFails() throws {
    // The failed-spawn path leaked twice as fast as the successful one — +4
    // descriptors per call, measured 8 -> 88 over 20 calls — because when
    // `process.run()` throws, `Process` has not yet taken the write ends, so
    // all four of the pipe's descriptors are stranded rather than two.
    //
    // This path is not exotic: a probe pointed at a tool that is absent on
    // this host takes it on every single iteration of the watchdog loop, which
    // is exactly the caller least able to afford a leak.
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("cb-fd-nospawn-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let missing = dir.appendingPathComponent("does-not-exist").path

    // 400 iterations rather than the 40 the successful path uses, because this
    // one costs almost nothing and the descriptor count is process-global.
    // This test finishes in milliseconds, so it samples `before` and `after`
    // on either side of the suite's PARALLEL RAMP-UP and charges every
    // descriptor the sibling tests open in between to itself. Measured over 8
    // full-suite runs at 40 iterations, that ramp alone contributed deltas of
    // 16, 19, 21, 17, 21, 22, 18 and -1 — enough to trip a bound of 20 in
    // three of the eight. The ramp is a fixed offset that does not grow with
    // the iteration count, so raising the count raises only the signal.
    let runner = SystemCommandRunner()
    _ = try? runner.run(missing, [])            // warm-up, as above
    let before = try openFileDescriptorCount()
    for _ in 0..<400 {
        #expect(throws: (any Error).self) { try runner.run(missing, []) }
    }
    let after = try openFileDescriptorCount()

    // Unfixed this delta is +1600; fixed it is the ramp alone. 100 sits a
    // factor of four above the worst ramp observed and a factor of sixteen
    // below the leak it has to catch.
    #expect(after - before <= 100,
            "descriptor count grew by \(after - before) over 400 failed spawns (\(before) -> \(after))")
}

@Test func aDegenerateTimeoutIsBoundedBeforeItReachesDispatch() {
    // `DispatchTime.now() + Double.nan` yields a deadline that NEVER arrives.
    // Measured on macOS 26.5.2: a DispatchGroup with an outstanding enter(),
    // waited on that deadline, was still blocked when the probe was killed at
    // 5 minutes. Passing a caller's NaN straight through would reintroduce —
    // through the bound itself — the exact unbounded hang the bound exists to
    // prevent, and `min`/`max` propagate NaN rather than clamping it.
    //
    // Asserted on the bounding function directly: the only end-to-end
    // discriminator for the unbounded version is "hangs forever", which cannot
    // live in a suite.
    #expect(SystemCommandRunner.boundedTimeout(.nan) == 30)
    #expect(SystemCommandRunner.boundedTimeout(.infinity) == 86_400)
    #expect(SystemCommandRunner.boundedTimeout(-5) == 0.001)
    #expect(SystemCommandRunner.boundedTimeout(1.5) == 1.5)
}
