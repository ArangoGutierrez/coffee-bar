// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import CoffeeBarCore

/// Finds the agent that started this command.
///
/// An agent runs a hook through a shell, so the parent alone is not the answer.
/// It is a guess: a wrapper that is not a shell is named in the agent's place.
/// Such a wrapper ends with the hook and is another process the next time, so
/// `AgentSession.processIsConfirmed` waits for the same answer twice.
public enum ProcessAncestry {

    /// What the kernel says about one process.
    struct Entry {
        let identity: ProcIdentity
        let name: String
        let parent: pid_t
    }

    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish"]

    /// More shells than anybody nests, and an end for a table that goes round.
    private static let longestWalk = 16

    /// The process that this one works for, or `nil` when there is none to name.
    public static func agent() -> ProcIdentity? { agent(from: getppid()) }

    static func agent(from start: pid_t, reading entry: (pid_t) -> Entry? = read) -> ProcIdentity? {
        var pid = start
        for _ in 0..<longestWalk {
            // launchd adopts what is left when an agent dies.
            guard pid > 1, let found = entry(pid) else { return nil }
            if !shells.contains(found.name) { return found.identity }
            pid = found.parent
        }
        return nil
    }

    /// `nil` also for a process of another user, which the kernel does not
    /// describe.
    private static func read(_ pid: pid_t) -> Entry? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let name = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return Entry(identity: ProcIdentity(pid: pid, startedAtSeconds: info.pbi_start_tvsec,
                                            startedAtMicroseconds: info.pbi_start_tvusec),
                     name: name, parent: pid_t(bitPattern: info.pbi_ppid))
    }
}
