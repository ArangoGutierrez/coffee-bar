// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import Testing
import CoffeeBarCore
import CoffeeBarPower

/// A shell in the place of an app. It starts one child for each line that it
/// reads, and says its number.
private final class SmallApp {
    let process = Process()
    private let input = Pipe(), output = Pipe()
    var pid: pid_t { process.processIdentifier }

    init() throws {
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // For "alone" a shell in between starts the child and ends at once, as the
        // daemon of a program does. The child then has no parent but launchd.
        process.arguments = ["-c", """
            all=""
            echo running
            while read how; do
              if [ "$how" = alone ]; then pid=$(sh -c 'sleep 60 >/dev/null & echo $!')
              else sleep 60 >/dev/null & pid=$!; fi
              all="$all $pid"; echo $pid
            done
            kill $all
            """]
        (process.standardInput, process.standardOutput) = (input, output)
        try process.run()
        // `/bin/sh` starts another shell in its own place. A change of its speed in
        // that moment is lost: 6 of 300 were, although macOS said that they worked.
        #expect(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self) == "running\n")
    }

    func startChild(alone: Bool = false) throws -> pid_t {
        try input.fileHandleForWriting.write(contentsOf: Data((alone ? "alone\n" : "child\n").utf8))
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        return try #require(pid_t(line.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    /// The shell ends its children when nothing more can come.
    func quit() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }
}

private let kernel = SystemProcessInspector()

private func isSlow(_ pid: pid_t) throws -> Bool { try #require(kernel.snapshot(of: pid)).isExternallyBackgrounded }

/// - Parameter looksAgain: whether coffee-bar sees the child while the app is
///   slow, or only when it gives the app back.
@Test(arguments: [true, false])
func aChildThatIsBornSlowIsGivenBackWithItsApp(looksAgain: Bool) throws {
    let app = try SmallApp()
    defer { app.quit() }
    let folder = FileManager.default.temporaryDirectory.appending(path: "cb-whole-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let journal = FileDemotionJournalStore(url: folder.appending(path: "journal.json"))
    let older = try app.startChild()
    var started = [app.pid, older] as Set
    func governor(_ pids: Set<pid_t>) -> ProcGovernor {
        ProcGovernor(policy: DemotionPolicy(demotableNames: [], demotablePIDs: pids, selfPID: getpid(),
                                            selfUID: getuid(), selfPGID: -1),
                     journal: journal, inspector: KernelOfOneTest(pids: started), setter: SystemDarwinBackground())
    }

    #expect(try governor([app.pid, older]).demote(all: [app.pid, older]).isEmpty)
    #expect(try isSlow(app.pid) && isSlow(older))
    let younger = try app.startChild()
    started.insert(younger)
    #expect(try isSlow(younger), "macOS gives a child the state of its parent")
    if looksAgain {
        try governor([app.pid, older, younger]).demote(all: [app.pid, older, younger])
        #expect(try journal.load()?.entries.map(\.identity.pid).sorted() == [app.pid, older, younger].sorted())
    }

    #expect(try Set(governor([]).recover().restored) == [app.pid, older, younger])
    #expect(try !isSlow(app.pid) && !isSlow(older) && !isSlow(younger))
    #expect(try !isSlow(app.startChild()), "and none is born slow any more")
    #expect(try journal.load() == nil)
}

@Test func aProcessThatThePolicyRefusesIsNotSlowedDownWithTheOthers() throws {
    let app = try SmallApp()
    defer { app.quit() }
    let child = try app.startChild()
    let folder = FileManager.default.temporaryDirectory.appending(path: "cb-whole-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let governor = ProcGovernor(
        policy: DemotionPolicy(demotableNames: [], demotablePIDs: [app.pid, child, 1], agentPIDs: [child],
                               selfPID: getpid(), selfUID: getuid(), selfPGID: -1),
        journal: FileDemotionJournalStore(url: folder.appending(path: "journal.json")),
        inspector: KernelOfOneTest(pids: [app.pid, child]), setter: SystemDarwinBackground())
    #expect(try governor.demote(all: [app.pid, child, 1]).isEmpty)
    #expect(try isSlow(app.pid) && !isSlow(child))
    #expect(try governor.recover().restored == [app.pid])
}

@Test func aProcessKeepsTheCoalitionOfTheOneThatStartedIt() throws {
    let app = try SmallApp()
    defer { app.quit() }
    let child = try app.startChild(alone: true)
    #expect(try #require(kernel.snapshot(of: child)).ppid == 1, "its parent has ended")
    let coalition = try #require(kernel.coalition(of: app.pid))
    #expect(kernel.coalition(of: child) == coalition)
    #expect(kernel.coalition(of: 1) != coalition)
    #expect(kernel.coalition(of: -1) == nil)
    let start = try #require(SystemBootTime.currentSessionID())
    #expect(coalition.hasPrefix(start + "/"), "the number starts again with the Mac")
}

/// Git starts a daemon like this for a repository that it watches.
@Test func aProcessThatOutlivedItsParentIsGivenBackWithTheApp() throws {
    let app = try SmallApp()
    defer { app.quit() }
    let folder = FileManager.default.temporaryDirectory.appending(path: "cb-whole-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let journal = FileDemotionJournalStore(url: folder.appending(path: "journal.json"))
    func governor(_ pids: Set<pid_t>) -> ProcGovernor {
        ProcGovernor(policy: DemotionPolicy(demotableNames: [], demotablePIDs: pids, selfPID: getpid(),
                                            selfUID: getuid(), selfPGID: -1),
                     journal: journal, inspector: KernelOfOneTest(pids: pids), setter: SystemDarwinBackground())
    }
    #expect(try governor([app.pid]).demote(all: [app.pid]).isEmpty)
    #expect(try isSlow(app.pid))
    let daemon = try app.startChild(alone: true)
    #expect(try isSlow(daemon) && kernel.snapshot(of: daemon)?.ppid == 1)

    #expect(try Set(governor([app.pid, daemon]).recover().restored) == [app.pid, daemon])
    #expect(try !isSlow(daemon))
}

// MARK: - A process that starts its program just then

/// Gives the speed back at the moment when the process starts its program.
///
/// macOS makes the new program a task of its own and copies the state to it
/// first. A change that comes after the copy goes to the old task and is lost,
/// although the call says that it worked.
private final class WhileItStarts: DarwinBackgroundSetting, @unchecked Sendable {
    /// The pipe with a name that each process waits at. Each opens once: nobody
    /// reads from it later, and opening it again would wait for ever.
    private var gates: [pid_t: URL]

    init(gates: [pid_t: URL]) { self.gates = gates }

    func setBackground(_ on: Bool, for pid: pid_t) -> Int32 {
        if !on, let gate = gates.removeValue(forKey: pid), let writer = FileHandle(forWritingAtPath: gate.path) {
            try? writer.write(contentsOf: Data("go\n".utf8))
            usleep(UInt32(pid % 8) * 50)
        }
        return SystemDarwinBackground().setBackground(on, for: pid)
    }
}

@Test func aProcessThatStartsItsProgramMeanwhileIsGivenBackToo() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "cb-start-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    // Each child is a copy of the shell until its gate opens. `env` then starts
    // the last program in its own place, as a script with `#!/usr/bin/env` does.
    let shell = Process(), output = Pipe(), input = Pipe()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", """
        cd "$1" || exit 1
        all=""
        for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24; do
          mkfifo $n
          (read go <$n; exec /usr/bin/env sleep 60) >/dev/null &
          all="$all $!"
        done
        echo $all
        read end
        kill $all
        """, "sh", folder.path]
    (shell.standardInput, shell.standardOutput) = (input, output)
    try shell.run()
    defer {
        try? input.fileHandleForWriting.close()
        shell.waitUntilExit()
    }
    let children = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        .split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
    #expect(children.count == 24)
    let gates = Dictionary(uniqueKeysWithValues: children.enumerated().map { ($1, folder.appending(path: "\($0 + 1)")) })
    let governor = ProcGovernor(
        policy: DemotionPolicy(demotableNames: [], demotablePIDs: Set(children), selfPID: getpid(),
                               selfUID: getuid(), selfPGID: -1),
        journal: FileDemotionJournalStore(url: folder.appending(path: "journal.json")),
        inspector: KernelOfOneTest(pids: Set(children)), setter: WhileItStarts(gates: gates))
    #expect(try governor.demote(all: Set(children)).isEmpty)

    let report = try governor.recover()

    #expect(Set(report.restored) == Set(children) && report.failed.isEmpty)
    #expect(report.restored.count == 24, "and each is named once")
    usleep(50_000)
    #expect(try children.filter(isSlow) == [], "slow, and in no journal")
}

/// One process whose slow state comes back some time after it was taken away.
private final class ComesBack: ProcessInspecting, DarwinBackgroundSetting, @unchecked Sendable {
    static let subject = ProcIdentity(pid: 5000, startedAtSeconds: 1_785_911_481, startedAtMicroseconds: 0)
    private let after: TimeInterval, times: Int, takenOver: Bool
    private(set) var given: [Date] = []

    /// - Parameter takenOver: whether the process ends after it was given back,
    ///   and another one gets its number.
    init(after: TimeInterval, times: Int, takenOver: Bool = false) {
        (self.after, self.times, self.takenOver) = (after, times, takenOver)
    }

    var isSlow: Bool {
        guard let last = given.last else { return true }
        return given.count <= times && Date().timeIntervalSince(last) >= after
    }
    func setBackground(_ on: Bool, for pid: pid_t) -> Int32 { given.append(Date()); return 0 }
    func identity(of pid: pid_t) -> ProcIdentity? {
        guard pid == 5000 else { return nil }
        guard takenOver, !given.isEmpty else { return Self.subject }
        return ProcIdentity(pid: 5000, startedAtSeconds: 1_785_999_999, startedAtMicroseconds: 0)
    }
    func coalition(of pid: pid_t) -> String? { nil }
    func processTable() -> ProcessTable { ProcessTable([ProcessTable.Entry(pid: 5000, parent: 1, path: "")]) }
    func snapshot(of pid: pid_t) -> ProcSnapshot? {
        guard pid == 5000 else { return nil }
        // 0x1_0000: somebody slowed it down.
        return ProcSnapshot(pid: 5000, uid: getuid(), ppid: 1, pgid: 999_001, name: "cb-back",
                            flags: 0x4010 | (isSlow ? 0x1_0000 : 0))
    }
}

private func recover(_ kernel: ComesBack) throws -> (report: RecoveryReport, kept: [pid_t]) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "cb-back-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let journal = FileDemotionJournalStore(url: folder.appending(path: "journal.json"))
    try journal.append(DemotionEntry(identity: ComesBack.subject, name: "cb-back", priorFlags: 0x4010,
                                     demotedAt: Date(timeIntervalSince1970: 1_785_911_500)))
    let report = try ProcGovernor(policy: DemotionPolicy(demotableNames: [], selfPID: 1_000_001,
                                                         selfUID: getuid(), selfPGID: 1_000_002),
                                  journal: journal, inspector: kernel, setter: kernel).recover()
    return (report, try journal.load()?.entries.map(\.identity.pid) ?? [])
}

@Test func aProcessThatTakesLongToStartIsWatchedUntilThen() throws {
    // It is fast at the first look, and slow again only later: a large program
    // takes longer to start, and a busy Mac makes that longer still.
    let kernel = ComesBack(after: 0.008, times: 1)
    let (report, kept) = try recover(kernel)
    #expect(report.restored == [5000] && report.failed.isEmpty && kept.isEmpty)
    #expect(kernel.given.count == 2)
    #expect(!kernel.isSlow)
}

@Test(arguments: [0, 0.001])
func aProcessThatStaysSlowIsNotCalledRestored(after: TimeInterval) throws {
    // The call says that it worked, and nothing comes of it. The journal keeps
    // the process, so that the next tick tries again. Nor is it called restored
    // when nobody looked after the last try.
    let kernel = ComesBack(after: after, times: .max)
    let (report, kept) = try recover(kernel)
    #expect(report.failed == [5000] && report.restored.isEmpty && kept == [5000])
    #expect(kernel.given.count == 5, "and the tries have an end")
}

@Test func aSlowProcessThatTakesOverTheNumberMeanwhileStaysSlow() throws {
    // Somebody else slowed that one down, and it is not the one in the journal.
    let kernel = ComesBack(after: 0, times: .max, takenOver: true)
    let (report, kept) = try recover(kernel)
    #expect(kernel.given.count == 1)
    #expect(report.restored == [5000] && report.failed.isEmpty && kept.isEmpty)
}

@Test func aProcessThatStaysFastIsAskedOnce() throws {
    let kernel = ComesBack(after: 0, times: 0)
    let (report, kept) = try recover(kernel)
    #expect(report.restored == [5000] && kept.isEmpty && kernel.given.count == 1)
}
