// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import CoffeeBarCore
@testable import CoffeeBarPower

// `sys/event.h` gives the numbers: NOTE_MEMORYSTATUS_PRESSURE_NORMAL is 1,
// WARN is 2 and CRITICAL is 4.
@Test(arguments: [(Int32(1), MemoryPressure.normal), (2, .warning), (4, .critical), (0, .unknown), (3, .unknown)])
func eachKernelLevelHasItsOwnWord(_ level: Int32, _ word: MemoryPressure) {
    #expect(SystemMemoryPressure.pressure(forLevel: level) == word)
}

@Test func thisMacAnswers() {
    // A name the kernel does not know reads as `unknown` for ever.
    #expect(SystemMemoryPressure().pressure() != .unknown)
}
