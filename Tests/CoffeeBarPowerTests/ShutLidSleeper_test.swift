// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation
import Testing
@testable import CoffeeBarPower

/// What the kernel says, and who asked it to sleep. Nothing here reaches this Mac.
private final class Kernel: @unchecked Sendable {
    private let lock = NSLock()
    private var settings: [String: Bool]
    /// How many more times the kernel says that sleep is off, before it has heard of the change.
    private var late: Int
    private let opensMeanwhile: Bool
    private var asked = 0
    var requests: Int { lock.withLock { asked } }

    init(shut: Bool?, causes: Bool? = true, desktop: Bool = false, late: Int = 0, opensMeanwhile: Bool = false) {
        settings = ["DesktopMode": desktop]
        settings["AppleClamshellState"] = shut
        settings["AppleClamshellCausesSleep"] = causes
        self.late = late
        self.opensMeanwhile = opensMeanwhile
    }

    func read(_ name: String) -> Bool? {
        lock.withLock {
            guard name == "SleepDisabled" else { return settings[name] }
            late -= 1
            if opensMeanwhile { settings["AppleClamshellState"] = false }
            return late >= 0
        }
    }

    func sleeper(_ source: PowerSource, refuses: Bool = false) -> ShutLidSleeper {
        ShutLidSleeper(registry: read, source: { source }, request: { [self] in
            lock.withLock { asked += 1 }
            if refuses { throw PowerControlError.notApplied("modelled refusal") }
        }, pause: 0)
    }
}

@Test(arguments: [
    // Shut, and nothing that would keep a Mac awake whose lid closes now.
    (true, true, false, PowerSource.battery, true),
    (true, true, false, .ac, true),
    // A display is in use, but only external power makes that count.
    (true, false, true, .battery, true),
    (true, false, true, .ac, false),
    // Nobody knows the power, and the display is in use.
    (true, false, true, .unknown, false),
    // Open, or no lid, or macOS does not say.
    (false, true, false, .battery, false),
    (nil, true, false, .battery, false),
    (true, nil, false, .battery, false),
] as [(Bool?, Bool?, Bool, PowerSource, Bool)])
func onlyAShutLidThatPutsTheMacToSleepAsksForSleep(shut: Bool?, causes: Bool?, desktop: Bool, source: PowerSource,
                                                    asks: Bool) throws {
    let kernel = Kernel(shut: shut, causes: causes, desktop: desktop)
    #expect(try kernel.sleeper(source).sleepIfShut() == asks)
    #expect(kernel.requests == (asks ? 1 : 0))
}

/// `pmset` reads its own file back, and the kernel, which decides, hears of the change a moment later.
@Test func theKernelMayHearOfTheChangeAMomentLater() throws {
    let late = Kernel(shut: true, late: 3)
    #expect(try late.sleeper(.battery).sleepIfShut())
    #expect(late.requests == 1)

    // Somebody switched sleep off again: no wait without an end, and no sleep.
    let never = Kernel(shut: true, late: .max)
    #expect(try !never.sleeper(.battery).sleepIfShut())
    #expect(never.requests == 0)
}

/// Named bug this catches: somebody opened the lid in that moment, and the Mac went to sleep
/// before their eyes.
@Test func aLidThatOpensMeanwhileAsksForNoSleep() throws {
    let kernel = Kernel(shut: true, late: 3, opensMeanwhile: true)
    #expect(try !kernel.sleeper(.battery).sleepIfShut())
    #expect(kernel.requests == 0)
}

@Test func aRefusalOfMacOSReachesTheCaller() {
    let kernel = Kernel(shut: true)
    #expect(throws: PowerControlError.self) { try kernel.sleeper(.battery, refuses: true).sleepIfShut() }
}
