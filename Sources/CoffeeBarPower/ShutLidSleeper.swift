// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation

/// Sends a Mac to sleep whose lid was shut while sleep was switched off.
///
/// macOS acts on a lid when it closes. Switched on again later, sleep waits for the next
/// closing or for an idle Mac, and another app that asks for a Mac that stays awake keeps
/// a closed one running until its battery is empty.
public protocol ShutLidSleeping: Sendable {
    /// Whether macOS was asked. Throws when it refused.
    func sleepIfShut() throws -> Bool
}

public struct ShutLidSleeper: ShutLidSleeping {
    private let registry: @Sendable (String) -> Bool?
    private let source: @Sendable () -> PowerSource
    private let request: @Sendable () throws -> Void
    private let pause: TimeInterval

    public init() {
        self.init(registry: SystemMachine.powerSetting, source: { SystemPowerReader().read().source },
                  request: SystemSleep.request, pause: 0.2)
    }

    init(registry: @escaping @Sendable (String) -> Bool?, source: @escaping @Sendable () -> PowerSource,
         request: @escaping @Sendable () throws -> Void, pause: TimeInterval) {
        self.registry = registry
        self.source = source
        self.request = request
        self.pause = pause
    }

    public func sleepIfShut() throws -> Bool {
        guard registry("AppleClamshellState") == true else { return false }
        // `pmset` reads its own file back. The kernel, which decides, hears of the change a
        // moment later.
        for _ in 1..<10 {
            guard registry("SleepDisabled") == true else { break }
            Thread.sleep(forTimeInterval: pause)
        }
        // Read again: somebody may have opened the lid meanwhile. With the power unknown, a
        // display in use counts as it does on external power.
        guard registry("AppleClamshellState") == true,
              SystemMachine.lidCausesSleep(onExternalPower: source() != .battery, registry) == true
        else { return false }
        try request()
        return true
    }
}
