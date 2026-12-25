// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import CoffeeBarCore
import CoffeeBarPower

/// The real kernel, seen through a table that holds only the processes of one
/// test.
///
/// All tests of a run are in one coalition. So a recovery that reads the whole
/// table finds the slow processes of the tests beside it and speeds them up.
struct KernelOfOneTest: ProcessInspecting {
    let pids: Set<pid_t>
    private let kernel = SystemProcessInspector()

    init(pids: Set<pid_t>) { self.pids = pids }

    func snapshot(of pid: pid_t) -> ProcSnapshot? { kernel.snapshot(of: pid) }
    func identity(of pid: pid_t) -> ProcIdentity? { kernel.identity(of: pid) }
    func coalition(of pid: pid_t) -> UInt64? { kernel.coalition(of: pid) }
    func processTable() -> ProcessTable {
        ProcessTable(pids.compactMap { pid in
            kernel.snapshot(of: pid).map { ProcessTable.Entry(pid: pid, parent: $0.ppid, path: "") }
        })
    }
}
