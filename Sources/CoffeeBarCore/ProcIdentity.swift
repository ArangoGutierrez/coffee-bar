// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Which process a pid was, at the moment it was read.
///
/// **A pid is not an identity.** macOS reuses pids, so a journal that names only
/// a pid tells a later run to clear a background bit on whatever process happens
/// to hold that number when it reads. The start time settles it: two processes
/// cannot occupy the same pid at the same microsecond, and a pid can only be
/// reused after the kernel has wrapped through the whole pid space. Measured on
/// macOS 26.5.2 (25F84): `pbi_start_tvsec`/`pbi_start_tvusec` are stable across
/// reads of one process and differ between two processes started in the same
/// second.
///
/// `Codable`, because it is the part of a snapshot that goes into the journal.
public struct ProcIdentity: Codable, Hashable, Sendable {
    public let pid: pid_t
    public let startedAtSeconds: UInt64
    public let startedAtMicroseconds: UInt64

    public init(pid: pid_t, startedAtSeconds: UInt64, startedAtMicroseconds: UInt64) {
        self.pid = pid
        self.startedAtSeconds = startedAtSeconds
        self.startedAtMicroseconds = startedAtMicroseconds
    }
}

// MARK: - On the wire

extension ProcIdentity {
    /// How the hook command names the process it ran under.
    public var headerValue: String { "\(pid).\(startedAtSeconds).\(startedAtMicroseconds)" }

    /// `nil` for anything that `headerValue` cannot have written. launchd is not
    /// an agent, so 1 is no answer either.
    public init?(headerValue: String) {
        let parts = headerValue.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let pid = pid_t(parts[0]), pid > 1,
              let seconds = UInt64(parts[1]), let microseconds = UInt64(parts[2])
        else { return nil }
        self.init(pid: pid, startedAtSeconds: seconds, startedAtMicroseconds: microseconds)
    }
}
