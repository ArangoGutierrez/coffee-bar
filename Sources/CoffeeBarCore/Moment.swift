// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One instant on the two clocks a session record needs.
///
/// `date` is what the panel shows. `awake` is what silence is measured on: it
/// counts seconds since some fixed point and stops while the Mac sleeps, so a
/// night with the lid shut is not hours of silence, and a corrected wall clock
/// is not a step in either direction. Only two `awake` values from the same run
/// of the Mac can be compared.
public struct Moment: Equatable, Sendable {
    public let date: Date
    public let awake: TimeInterval

    public init(date: Date, awake: TimeInterval) {
        self.date = date
        self.awake = awake
    }
}
