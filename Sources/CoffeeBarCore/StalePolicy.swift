// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// How long a session may be silent before it stops holding the Mac awake.
///
/// A SAFETY property, not a feature. A crashed or killed agent sends nothing, so
/// without a limit it would hold the machine awake for ever. The limits differ
/// because silence means different things: an agent between two events is quiet
/// for seconds, and one inside a long build is quiet until the build ends.
///
/// `SessionHub.holds(_:under:)` decides which one applies.
public struct StalePolicy: Equatable, Sendable {
    /// An agent that is working, and a permission prompt nobody has answered.
    ///
    /// This is also the only limit for a sender that gives its calls no id, so
    /// it has to outlive an ordinary tool call. Claude Code ends a shell command
    /// after 600 s unless the user raises that.
    public let workingTimeout: TimeInterval

    /// How long a session that waits on a person stays on the list. It does not
    /// hold the Mac awake for that.
    public let blockedTimeout: TimeInterval

    /// An open tool call, when an interrupt would be reported.
    public let callTimeout: TimeInterval

    /// An open tool call, when an interrupt would NOT be reported. A call the
    /// user stopped then looks the same as one that is still running.
    public let unwatchedCallTimeout: TimeInterval

    /// Background work, on mains power. Nothing arrives until it ends.
    public let backgroundTimeout: TimeInterval

    /// Background work, on battery, on a source nobody could read, or counted by
    /// an earlier turn than the last one.
    public let backgroundTimeoutOnBattery: TimeInterval

    public static let standard = StalePolicy(workingTimeout: 900,
                                             blockedTimeout: 14_400)

    public init(workingTimeout: TimeInterval, blockedTimeout: TimeInterval,
                callTimeout: TimeInterval = 14_400,
                unwatchedCallTimeout: TimeInterval = 3_600,
                backgroundTimeout: TimeInterval = 14_400,
                backgroundTimeoutOnBattery: TimeInterval = 3_600) {
        self.workingTimeout = workingTimeout
        self.blockedTimeout = blockedTimeout
        self.callTimeout = callTimeout
        self.unwatchedCallTimeout = unwatchedCallTimeout
        self.backgroundTimeout = backgroundTimeout
        self.backgroundTimeoutOnBattery = backgroundTimeoutOnBattery
    }
}
