// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import CoffeeBarCore

/// Answers with the last good reading while the battery cannot be read, for up
/// to a minute.
///
/// One failed sample used to end everything for good: On, a timed hold, and
/// lid-closed mode with the lid shut, also with the charger connected. A minute
/// costs next to no battery. After it the answer is "unknown", which releases.
///
/// `now` stops while the Mac sleeps. The first reading after a wake is the one
/// most likely to fail, and by then the clock on the wall is hours further.
public final class SteadyPowerReader: PowerReadingProviding, @unchecked Sendable {
    public static let patience: TimeInterval = 60

    private let reader: any PowerReadingProviding
    private let now: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var last: (reading: PowerReading, at: TimeInterval)?

    public init(_ reader: any PowerReadingProviding = SystemPowerReader(),
                now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.reader = reader
        self.now = now
    }

    public func read() -> PowerReading {
        let reading = reader.read()
        let time = now()
        lock.lock(); defer { lock.unlock() }
        if reading.isKnown {
            last = (reading, time)
        } else if let last, time - last.at <= Self.patience {
            return PowerReading(source: last.reading.source, percent: last.reading.percent, isRemembered: true)
        }
        return reading
    }
}
