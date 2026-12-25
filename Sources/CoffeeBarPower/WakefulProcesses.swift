// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import IOKit.pwr_mgt

/// The processes that keep this Mac or its screen awake: a call, a film, music,
/// a download. None of them is something to quit.
public enum WakefulProcesses {

    /// The process that a system service keeps the Mac awake for. The headers of
    /// macOS do not have the name, and `pmset -g assertions` shows it.
    private static let onBehalfOf = "AssertionOnBehalfOfPID"

    public static func now() -> Set<pid_t> {
        var found: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&found) == kIOReturnSuccess,
              let held = found?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return held.reduce(into: []) { pids, holder in
            for assertion in holder.value where assertion[kIOPMAssertionLevelKey] as? Int != Int(kIOPMAssertionLevelOff) {
                pids.insert(holder.key.int32Value)
                if let other = assertion[onBehalfOf] as? NSNumber { pids.insert(other.int32Value) }
            }
        }
    }
}
