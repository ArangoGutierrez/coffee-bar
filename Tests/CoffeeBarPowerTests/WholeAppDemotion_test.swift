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
            while read how; do
              if [ "$how" = alone ]; then pid=$(sh -c 'sleep 60 >/dev/null & echo $!')
              else sleep 60 >/dev/null & pid=$!; fi
              all="$all $pid"; echo $pid
            done
            kill $all
            """]
        (process.standardInput, process.standardOutput) = (input, output)
        try process.run()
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
    let daemon = try app.startChild(alone: true)
    #expect(try isSlow(daemon) && kernel.snapshot(of: daemon)?.ppid == 1)

    #expect(try Set(governor([app.pid, daemon]).recover().restored) == [app.pid, daemon])
    #expect(try !isSlow(daemon))
}
