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
