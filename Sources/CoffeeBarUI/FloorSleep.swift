// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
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
///
/// It covers this login session only. When somebody else is on the screen after
/// a fast user switch, their input never reaches it, so the answer is `nil` and
/// not an age that grows while they type.
public struct SystemInputAge: InputAgeReporting {
    public init() {}

    public func secondsSinceInput() -> TimeInterval? {
        // `kCGAnyInputEventType`, which Swift does not import.
        guard let anyInput = CGEventType(rawValue: ~0) else { return nil }
        return Self.age(
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput),
            session: CGSessionCopyCurrentDictionary() as? [String: Any])
    }

    static func age(_ seconds: TimeInterval, session: [String: Any]?) -> TimeInterval? {
        // `kCGSessionOnConsoleKey`, a C macro that Swift does not import.
        session?["kCGSSessionOnConsoleKey"] as? Bool == true ? seconds : nil
    }
}

/// What the countdown window shows.
public struct FloorSleepWarning: Equatable, Sendable {
    public let percent: Int
    /// Until the sleep, or until the window closes when the sleep is cancelled.
    public let secondsRemaining: Int
    public let isCancelled: Bool

    public init(percent: Int, secondsRemaining: Int, isCancelled: Bool = false) {
        self.percent = percent
        self.secondsRemaining = secondsRemaining
        self.isCancelled = isCancelled
    }

    public var text: String {
        "Battery \(percent)%. " + (isCancelled ? "Sleep cancelled" : "Sleeping in \(secondsRemaining) s")
    }

    public var detail: String {
        guard isCancelled else { return Self.explanation }
        return "coffee-bar asks again after \(Int(FloorSleepGate.requiredIdle / 60)) minutes without input. "
            + "This closes in \(secondsRemaining) s."
    }

    /// Said once by VoiceOver, which does not read who the window belongs to.
    var announcement: String { "coffee-bar: \(text)" }

    /// It postpones the sleep and nothing else. coffee-bar holds nothing below
    /// the floor, so a label promising to keep the Mac awake would be false.
    public static let postponeLabel = "Not for 15 minutes"

    /// The window opens by itself and has no title bar, so this says whose it is.
    /// The second sentence is true because `FloorSleepGate` reads input during the
    /// countdown too.
    public static let explanation = "coffee-bar sleeps this Mac at its battery floor, "
        + "also when another app keeps it awake. "
        + "Press a key or move the pointer to cancel."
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
