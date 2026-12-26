// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import CoffeeBarCore
@testable import CoffeeBarPower

private final class Scripted: PowerReadingProviding, @unchecked Sendable {
    var reading: PowerReading
    var time: TimeInterval = 1_000
    init(_ reading: PowerReading) { self.reading = reading }
    func read() -> PowerReading { reading }
}

private let good = PowerReading(source: .battery, percent: 80)
private let lost = PowerReading(source: .unknown, percent: nil)

@Test(arguments: [lost, PowerReading(source: .battery, percent: nil)])
func aLostReadingIsBridgedForAMinuteAndNotLonger(unreadable: PowerReading) {
    // Named bug this catches: one failed sample ended On, the timed hold and
    // lid-closed mode for good.
    let mac = Scripted(good)
    let reader = SteadyPowerReader(mac, now: { mac.time })
    #expect(reader.read() == good)
    mac.reading = unreadable
    mac.time += 60
    #expect(reader.read() == PowerReading(source: .battery, percent: 80, isRemembered: true))
    // The minute runs from the last GOOD reading, not from the last question.
    mac.time += 1
    #expect(reader.read() == unreadable)
    mac.reading = PowerReading(source: .battery, percent: 79)
    #expect(reader.read().percent == 79)
}

@Test func aGoodReadingIsNeverHeldBack() {
    let mac = Scripted(good)
    let reader = SteadyPowerReader(mac, now: { mac.time })
    _ = reader.read()
    // A Mac without a battery reports no percentage on AC. That is no failure.
    for next in [PowerReading(source: .battery, percent: 12), PowerReading(source: .ac, percent: nil)] {
        mac.reading = next
        #expect(reader.read() == next)
    }
    mac.reading = lost
    #expect(reader.read() == PowerReading(source: .ac, percent: nil, isRemembered: true))
}

@Test func withoutAnyGoodReadingThereIsNothingToBridge() {
    let mac = Scripted(lost)
    #expect(SteadyPowerReader(mac, now: { mac.time }).read() == lost)
}

@Test func theHelperReadsThePowerSteadily() {
    // One reader for the life of the environment, or it would remember nothing.
    #expect(SystemWatchdogEnvironment().powerReader is SteadyPowerReader)
}
