// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import IOKit.pwr_mgt
import Testing
import CoffeeBarPower

@Test func whoKeepsTheMacAwakeIsSeenUntilItLetsGo() throws {
    // Sound works like this: the audio service holds the Mac for the player. The
    // process that is named here is launchd, which nobody holds anything for, so
    // the other tests of this process do not matter.
    let properties: [String: Any] = [
        kIOPMAssertionTypeKey: kIOPMAssertPreventUserIdleSystemSleep, kIOPMAssertionNameKey: "coffee-bar test",
        "AssertionOnBehalfOfPID": 1,
    ]
    var id = IOPMAssertionID(0)
    #expect(!WakefulProcesses.now().contains(1))
    try #require(IOPMAssertionCreateWithProperties(properties as CFDictionary, &id) == kIOReturnSuccess)
    let held = WakefulProcesses.now()
    IOPMAssertionRelease(id)
    #expect(held.isSuperset(of: [getpid(), 1]))
    #expect(!WakefulProcesses.now().contains(1))
}
