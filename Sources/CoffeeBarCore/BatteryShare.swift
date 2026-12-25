// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The gauge's own reading, in mAh. Finer than the percentage in the menu bar.
public struct BatteryCharge: Equatable, Sendable {
    public let raw: Int
    public let full: Int

    public init(raw: Int, full: Int) {
        self.raw = raw
        self.full = full
    }
}

/// Puts the battery the Mac loses beside the repository that worked meanwhile.
///
/// The gauge measures the whole Mac, screen and all. So this says what the
/// battery lost WHILE a repository worked, and never what the repository used.
public struct BatteryShare: Sendable {

    public struct Loss: Equatable, Sendable {
        /// Of a full battery.
        public let percent: Double
        public let owner: BatteryOwner

        public init(percent: Double, owner: BatteryOwner) {
            self.percent = percent
            self.owner = owner
        }
    }

    /// Two readings further apart than this have a sleep between them, or a
    /// stopped app. The clock counts sleep.
    private static let longestGap: TimeInterval = 300
    /// No Mac loses this much in five minutes.
    private static let largestLoss = 15.0

    private struct Reading {
        let raw: Int
        let time: TimeInterval
        /// Who was working when it was taken. `nil` when nobody was.
        let owner: BatteryOwner?
    }

    private var last: Reading?

    public init() {}

    /// Takes one reading, and returns what was lost since the one before.
    ///
    /// The loss belongs to whoever worked at the EARLIER reading, because that
    /// is the time it happened in. `working` has one entry per session that
    /// holds the Mac, `nil` where the repository is not known.
    public mutating func sample(charge: BatteryCharge?, source: PowerSource,
                                working: [String?], at time: TimeInterval) -> Loss? {
        guard let charge, charge.full > 0, source == .battery else {
            last = nil
            return nil
        }
        let before = last
        last = Reading(raw: charge.raw, time: time, owner: Self.owner(of: working))

        guard let before, let owner = before.owner,
              time - before.time <= Self.longestGap, charge.raw < before.raw else { return nil }
        let percent = Double(before.raw - charge.raw) / Double(charge.full) * 100
        return percent <= Self.largestLoss ? Loss(percent: percent, owner: owner) : nil
    }

    private static func owner(of working: [String?]) -> BatteryOwner? {
        let names = Set(working)
        guard let first = names.first else { return nil }
        guard names.count == 1, let name = first else { return .shared }
        return .repository(name)
    }
}
