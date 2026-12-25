// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoreGraphics
import Foundation

/// Asks macOS to sleep the whole Mac.
@MainActor
public protocol SystemSleepRequesting {
    func requestSleep() throws
}

/// How long ago somebody last used the Mac.
public protocol InputAgeReporting: Sendable {
    /// Seconds since the last keyboard or pointer input, `nil` when unreadable.
    func secondsSinceInput() -> TimeInterval?
}

/// The production reading.
///
/// It says WHEN the last event was and nothing about what it was, so macOS asks
/// the user for no permission. `.combinedSessionState` includes events another
/// program posts, which is how a person on Screen Sharing arrives.
public struct SystemInputAge: InputAgeReporting {
    public init() {}

    public func secondsSinceInput() -> TimeInterval? {
        // `kCGAnyInputEventType`, which Swift does not import.
        guard let anyInput = CGEventType(rawValue: ~0) else { return nil }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}

/// What the countdown window shows.
public struct FloorSleepWarning: Equatable, Sendable {
    public let percent: Int
    public let secondsRemaining: Int

    public init(percent: Int, secondsRemaining: Int) {
        self.percent = percent
        self.secondsRemaining = secondsRemaining
    }

    public var text: String { "Battery \(percent)%. Sleeping in \(secondsRemaining) s" }

    /// It postpones the sleep and nothing else. coffee-bar holds nothing below
    /// the floor, so a label promising to keep the Mac awake would be false.
    public static let postponeLabel = "Not for 15 minutes"

    /// True because `FloorSleepGate` reads input during the countdown too.
    public static let cancelHint = "Press a key or move the pointer to cancel."
}

@MainActor
public protocol FloorWarningPresenting: AnyObject {
    /// Shows the window, or updates the one on screen.
    func show(_ warning: FloorSleepWarning, postpone: @escaping @MainActor () -> Void)
    func hide()
}

/// Everything the battery floor needs before it may sleep the Mac.
///
/// One value, so an application cannot wire the sleep and forget the check for
/// a person or the warning. `ServingModel.init` gives it no default for the same
/// reason: leaving it out does not compile (audit R3).
@MainActor
public struct FloorSleep {
    let sleep: any SystemSleepRequesting
    let input: any InputAgeReporting
    let warning: any FloorWarningPresenting

    public init(sleep: any SystemSleepRequesting,
                input: any InputAgeReporting,
                warning: any FloorWarningPresenting) {
        self.sleep = sleep
        self.input = input
        self.warning = warning
    }
}
