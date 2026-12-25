// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import Testing
import CoffeeBarCore
import CoffeeBarPower
@testable import CoffeeBarClient

/// A made-up process table: pid, name, parent. Each started at second `pid`.
private func ancestor(of pid: pid_t, in table: [(pid_t, String, pid_t)]) -> pid_t? {
    ProcessAncestry.agent(from: pid) { wanted in
        table.first { $0.0 == wanted }.map {
            ProcessAncestry.Entry(identity: ProcIdentity(pid: $0.0, startedAtSeconds: UInt64($0.0),
                                                         startedAtMicroseconds: 7),
                                  name: $0.1, parent: $0.2)
        }
    }?.pid
}

@Test func theAgentIsTheNearestAncestorThatIsNotAShell() {
    #expect(ancestor(of: 30, in: [(30, "claude", 20), (20, "zsh", 1)]) == 30)
    // What an agent starts is a shell that starts the hook.
    #expect(ancestor(of: 40, in: [(40, "sh", 30), (30, "claude", 20), (20, "zsh", 1)]) == 30)
    #expect(ancestor(of: 50, in: [(50, "bash", 40), (40, "sh", 30), (30, "node", 20)]) == 30)
}

@Test(arguments: ["sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish"])
func everyShellIsPassedOver(_ shell: String) {
    #expect(ancestor(of: 40, in: [(40, shell, 30), (30, "claude", 1)]) == 30)
}

@Test func nobodyIsNamedWhenThereIsNoAgentAbove() {
    // The agent has died, so launchd has adopted the shell.
    #expect(ancestor(of: 40, in: [(40, "sh", 1), (1, "launchd", 0)]) == nil)
    #expect(ancestor(of: 1, in: [(1, "launchd", 0)]) == nil)
    // Another user's process cannot be read.
    #expect(ancestor(of: 40, in: [(40, "sh", 30)]) == nil)
    // A table that points at itself ends too.
    #expect(ancestor(of: 40, in: [(40, "sh", 40)]) == nil)
}

@Test func theWalkReadsTheRealProcessTable() throws {
    // This process, found from a shell under it.
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    // The second command keeps the shell from becoming `sleep`.
    shell.arguments = ["-c", "sleep 5; true"]
    try shell.run()
    defer { shell.terminate() }
    let found = try #require(ProcessAncestry.agent(from: shell.processIdentifier))
    #expect(found.pid == getpid())
    // The app reads the process by itself and compares every field. One that
    // differs would end the session at the next tick, in the middle of its work.
    #expect(found == SystemProcessInspector().identity(of: getpid()))

    let started = Date(timeIntervalSince1970: TimeInterval(found.startedAtSeconds))
    let age = Date().timeIntervalSince(started)
    #expect(age > 0 && age < 3_600, "this process is said to have started \(age) s ago")
}
