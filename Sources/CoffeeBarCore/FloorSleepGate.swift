// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Decides when the battery floor may put the Mac to sleep.
///
/// Releasing coffee-bar's own holds at the floor needs no permission from
/// anybody. Putting the Mac to sleep does: it reaches every other program, so it
/// waits until nobody has touched the Mac for five minutes, says so for a
/// minute, and stops at the first key press. A cancelled warning stays on the
/// screen for a moment, because the pointer on its way to the button is input too.
///
/// `now` is a monotonic reading that includes time asleep. `inputAge` is the
/// seconds since the last keyboard or pointer input, `nil` when it cannot be
/// read. Unreadable never sleeps: macOS still protects the battery by itself,
/// and sleeping a Mac in use is the failure this type exists to prevent.
public struct FloorSleepGate: Equatable, Sendable {
    public static let requiredIdle: TimeInterval = 300
    public static let warningLength: TimeInterval = 60
    public static let cancelledLength: TimeInterval = 10
    public static let postponement: TimeInterval = 900
    /// The countdown is asked once a second. A longer silence between two
    /// questions means the Mac was asleep, or this process was stopped, so
    /// nobody was shown the time that passed.
    private static let longestTick: TimeInterval = 10

    public enum Answer: Equatable, Sendable {
        case wait
        case warn(remaining: TimeInterval)
        /// Somebody is here, so there is no sleep. The window stays this much longer.
        case cancelled(closesIn: TimeInterval)
        case sleep
    }

    private var warningBegan: TimeInterval?
    private var cancelledAt: TimeInterval?
    private var lastTick: TimeInterval?
    private var lastWake: TimeInterval?
    private var postponedUntil: TimeInterval?

    public init() {}

    public mutating func evaluate(now: TimeInterval, inputAge: TimeInterval?) -> Answer {
        guard let inputAge, inputAge.isFinite, inputAge >= 0 else { return stand() }
        if let postponedUntil, now < postponedUntil { return stand() }
        if let cancelledAt {
            let shown = now - cancelledAt
            if shown < Self.cancelledLength { return .cancelled(closesIn: Self.cancelledLength - shown) }
            self.cancelledAt = nil
        }

        // The input age spans a sleep, so after a wake it says "hours ago" to
        // somebody who has just opened the lid. The wake counts as input.
        let idle = lastWake.map { min(inputAge, now - $0) } ?? inputAge

        if let began = warningBegan {
            guard let lastTick, now - lastTick <= Self.longestTick else {
                didWake(at: now)
                return .wait
            }
            let shown = now - began
            guard idle >= shown else {
                warningBegan = nil
                cancelledAt = now
                return .cancelled(closesIn: Self.cancelledLength)
            }
            guard shown >= Self.warningLength else {
                self.lastTick = now
                return .warn(remaining: Self.warningLength - shown)
            }
            warningBegan = nil
            return .sleep
        }
        guard idle >= Self.requiredIdle else { return .wait }
        warningBegan = now
        lastTick = now
        return .warn(remaining: Self.warningLength)
    }

    public mutating func didWake(at now: TimeInterval) {
        lastWake = now
        dropWarning()
    }

    public mutating func postpone(at now: TimeInterval) {
        postponedUntil = now + Self.postponement
        dropWarning()
    }

    /// The floor no longer applies. The warning goes with it. The postponement
    /// and the wake stay, because a charge that flickers across the floor is not
    /// a new decision by the user.
    public mutating func end() {
        dropWarning()
    }

    private mutating func stand() -> Answer {
        dropWarning()
        return .wait
    }

    private mutating func dropWarning() {
        warningBegan = nil
        cancelledAt = nil
    }
}
