// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum PowerControlError: Error, Equatable {
    case commandFailed(exitCode: Int32, stderr: String)
    case unreadableState(String)
    /// The command ran and the setting did not move. Carries what it printed.
    case notApplied(String)
}

public protocol SleepDisabledControlling: Sendable {
    func isEnabled() throws -> Bool
    func set(_ on: Bool) throws
}

/// Reads and writes the undocumented `SleepDisabled` system power setting.
///
/// Verified on macOS 26.5.2 (25F84): `disablesleep` appears zero times in
/// `man pmset`, and when unset the key is omitted from `pmset -g` entirely
/// rather than printed as 0. It persists in
/// `/Library/Preferences/com.apple.PowerManagement.plist` under
/// `SystemPowerSettings`, so it survives reboot.
public struct PmsetSleepDisabledController: SleepDisabledControlling {
    public static let pmsetPath = "/usr/bin/pmset"

    private let runner: any CommandRunning
    private let readBackPause: TimeInterval
    /// Five reads, 0.2 s apart. macOS publishes the setting by itself, and a
    /// value that is late by a moment must not fail an arm that worked.
    private static let readBackAttempts = 5

    public init(runner: any CommandRunning) {
        self.init(runner: runner, readBackPause: 0.2)
    }

    init(runner: any CommandRunning, readBackPause: TimeInterval) {
        self.runner = runner
        self.readBackPause = readBackPause
    }

    public func isEnabled() throws -> Bool {
        let r = try runner.run(Self.pmsetPath, ["-g"])
        guard r.exitCode == 0 else {
            throw PowerControlError.commandFailed(
                exitCode: r.exitCode, stderr: r.stderr)
        }
        for line in r.stdout.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count >= 2, fields[0] == "SleepDisabled" {
                switch fields[1] {
                case "1": return true
                case "0": return false
                // A value we cannot interpret must not collapse to "off". The
                // caller would conclude there is nothing to revert and leave a
                // genuinely-held flag set across the next reboot, which is the
                // failure this whole component exists to prevent.
                default:
                    throw PowerControlError.unreadableState(
                        "SleepDisabled=\(fields[1])")
                }
            }
        }
        return false   // key absent means unset
    }

    /// Returns only when the setting reads back as `on`.
    ///
    /// The exit code is not enough. `pmset` exits 0 when macOS refuses this write
    /// and says so on standard output only. The watchdog believed that 0, cleared
    /// its journal and announced a restore that had not happened.
    public func set(_ on: Bool) throws {
        let r = try runner.run(Self.pmsetPath,
                               ["-a", "disablesleep", on ? "1" : "0"])
        guard r.exitCode == 0 else {
            throw PowerControlError.commandFailed(
                exitCode: r.exitCode, stderr: r.stderr)
        }
        for attempt in 1...Self.readBackAttempts {
            if try isEnabled() == on { return }
            if attempt < Self.readBackAttempts { Thread.sleep(forTimeInterval: readBackPause) }
        }
        throw PowerControlError.notApplied(
            r.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
