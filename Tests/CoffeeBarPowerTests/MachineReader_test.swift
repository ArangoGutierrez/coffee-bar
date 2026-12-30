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

// Two of these were read on a Mac. In lid-closed mode `SleepDisabled` was Yes, and
// `AppleClamshellCausesSleep` was Yes too. After a wake by opening the lid the second
// one was No, on battery and with no display connected, and the lid had put that Mac
// to sleep seven minutes before.
@Test(arguments: [
    (["AppleClamshellCausesSleep": true, "SleepDisabled": true], false, Bool?.some(false)),
    (["AppleClamshellCausesSleep": false, "SleepDisabled": true], false, false),
    (["AppleClamshellCausesSleep": true, "SleepDisabled": false, "DesktopMode": false], false, true),
    (["AppleClamshellCausesSleep": false, "SleepDisabled": false, "DesktopMode": false], false, true),
    (["AppleClamshellCausesSleep": false, "SleepDisabled": false, "DesktopMode": false], true, true),
    (["AppleClamshellCausesSleep": false, "SleepDisabled": false, "DesktopMode": true], false, true),
    (["AppleClamshellCausesSleep": false, "SleepDisabled": false, "DesktopMode": true], true, false),
    (["AppleClamshellCausesSleep": false], true, true),
    (["SleepDisabled": true, "DesktopMode": true], true, nil),
])
func theLidDoesNotPutTheMacToSleepOnlyForAReasonThatHolds(
    _ registry: [String: Bool], _ onExternalPower: Bool, _ answer: Bool?
) {
    #expect(SystemMachine.lidCausesSleep(onExternalPower: onExternalPower) { registry[$0] } == answer)
}

@Test func theLidAndTheSleepAnswerComeFromTheRegistry() throws {
    // `ioreg` reads the same place from another program. A Mac without a lid has
    // no line about it, and then there is no answer.
    let shown = try SystemCommandRunner().run("/usr/sbin/ioreg", ["-r", "-c", "IOPMrootDomain", "-d", "1"]).stdout
    try #require(shown.contains("IOPMrootDomain"))
    func says(_ name: String) -> Bool? {
        shown.split(separator: "\n").first { $0.contains("\"\(name)\"") }.map { $0.hasSuffix("Yes") }
    }
    let lid = SystemMachine().lidCausesSleep()
    switch (says("AppleClamshellCausesSleep"), says("SleepDisabled")) {
    case (nil, _): #expect(lid == nil)
    case (_, true?): #expect(lid == false)
    case (true?, _): #expect(lid == true)
    // `ioreg` does not list whether a display is in use. On battery it does not matter.
    case (false?, _): #expect(lid == true || SystemPowerReader().read().source == .ac)
    }
    #expect(SystemMachine().sleepDisabled() == says("SleepDisabled"))
}
