// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import CoffeeBarCore
@testable import CoffeeBarPower

// `sys/event.h` gives the numbers: NOTE_MEMORYSTATUS_PRESSURE_NORMAL is 1,
// WARN is 2 and CRITICAL is 4.
@Test(arguments: [(Int32(1), MemoryPressure.normal), (2, .warning), (4, .critical), (0, .unknown), (3, .unknown)])
func eachKernelLevelHasItsOwnWord(_ level: Int32, _ word: MemoryPressure) {
    #expect(SystemMachine.pressure(forLevel: level) == word)
}

@Test(arguments: [(ProcessInfo.ThermalState.nominal, MachineHeat.nominal), (.fair, .fair),
                  (.serious, .serious), (.critical, .critical)])
func eachThermalStateHasItsOwnWord(_ state: ProcessInfo.ThermalState, _ word: MachineHeat) {
    #expect(SystemMachine.heat(for: state) == word)
}

@Test func thisMacAnswers() {
    // A name the kernel does not know reads as `unknown` for ever.
    #expect(SystemMachine().pressure() != .unknown)
    #expect(SystemMachine().heat() != .unknown)
}

@Test func theLoadIsTheOneThatUptimeShows() throws {
    // The same number from another program. The kernel renews it every 5 s, so
    // it is read on both sides of ours.
    func shown() throws -> Double {
        let result = try SystemCommandRunner().run("/usr/sbin/sysctl", ["-n", "vm.loadavg", "hw.activecpu"])
        let numbers = result.stdout.split(whereSeparator: { " {}\n".contains($0) }).compactMap { Double($0) }
        try #require(numbers.count == 4, "sysctl said \(result.stdout)")
        return numbers[0] / numbers[3]
    }
    let before = try shown()
    let ours = try #require(SystemMachine().loadPerCore())
    let after = try shown()
    #expect(ours >= min(before, after) - 0.01 && ours <= max(before, after) + 0.01,
            "ours is \(ours), between \(before) and \(after)")
}

// Read on a Mac in lid-closed mode: `SleepDisabled` was Yes, and
// `AppleClamshellCausesSleep` was Yes too. The lid did not put that Mac to sleep.
@Test(arguments: [
    (["AppleClamshellCausesSleep": true, "SleepDisabled": true], Bool?.some(false)),
    (["AppleClamshellCausesSleep": true, "SleepDisabled": false], true),
    (["AppleClamshellCausesSleep": false, "SleepDisabled": false], false),
    (["AppleClamshellCausesSleep": true], true),
    (["SleepDisabled": true], nil),
])
func theLidDoesNotPutAMacToSleepWhoseSleepIsOff(_ registry: [String: Bool], _ answer: Bool?) {
    #expect(SystemMachine.lidCausesSleep { registry[$0] } == answer)
}

@Test func theLidAndTheSleepAnswerComeFromTheRegistry() throws {
    // `ioreg` reads the same place from another program. A Mac without a lid has
    // no line about it, and then there is no answer.
    let shown = try SystemCommandRunner().run("/usr/sbin/ioreg", ["-r", "-c", "IOPMrootDomain", "-d", "1"]).stdout
    try #require(shown.contains("IOPMrootDomain"))
    func says(_ name: String) -> Bool? {
        shown.split(separator: "\n").first { $0.contains("\"\(name)\"") }.map { $0.hasSuffix("Yes") }
    }
    #expect(SystemMachine().lidCausesSleep() == says("AppleClamshellCausesSleep").map {
        $0 && says("SleepDisabled") != true
    })
    #expect(SystemMachine().sleepDisabled() == says("SleepDisabled"))
}
