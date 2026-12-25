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
        process.arguments = ["-c", "while read x; do sleep 60 >/dev/null & echo $!; done; kill $(jobs -p)"]
        (process.standardInput, process.standardOutput) = (input, output)
        try process.run()
    }

    func startChild() throws -> pid_t {
        try input.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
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
    func governor(_ pids: Set<pid_t>) -> ProcGovernor {
        ProcGovernor(policy: DemotionPolicy(demotableNames: [], demotablePIDs: pids, selfPID: getpid(),
                                            selfUID: getuid(), selfPGID: -1),
                     journal: journal, inspector: kernel, setter: SystemDarwinBackground())
    }

    #expect(try governor([app.pid, older]).demote(all: [app.pid, older]).isEmpty)
    #expect(try isSlow(app.pid) && isSlow(older))
    let younger = try app.startChild()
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
        journal: FileDemotionJournalStore(url: folder.appending(path: "journal.json")), inspector: kernel,
        setter: SystemDarwinBackground())
    #expect(try governor.demote(all: [app.pid, child, 1]).isEmpty)
    #expect(try isSlow(app.pid) && !isSlow(child))
    #expect(try governor.recover().restored == [app.pid])
}
