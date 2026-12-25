// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import IOKit.pwr_mgt
import Testing
import CoffeeBarPower

private func hold(_ properties: [String: Any]) throws -> IOPMAssertionID {
    var id = IOPMAssertionID(0)
    var all: [String: Any] = [kIOPMAssertionTypeKey: kIOPMAssertPreventUserIdleSystemSleep,
                              kIOPMAssertionNameKey: "coffee-bar test"]
    all.merge(properties) { $1 }
    try #require(IOPMAssertionCreateWithProperties(all as CFDictionary, &id) == kIOReturnSuccess)
    return id
}

@Suite(.serialized) struct WakefulProcessesTests {
    @Test func aProcessThatKeepsTheMacAwakeIsSeenUntilItLetsGo() throws {
        let id = try hold([:])
        #expect(WakefulProcesses.now().contains(getpid()))
        IOPMAssertionRelease(id)
        #expect(!WakefulProcesses.now().contains(getpid()))
    }

    @Test func oneThatAServiceKeepsAwakeForAnAppIsSeenAsTheApp() throws {
        // Sound works like that: the audio service holds the Mac for the player.
        let id = try hold(["AssertionOnBehalfOfPID": 1])
        defer { IOPMAssertionRelease(id) }
        #expect(WakefulProcesses.now().isSuperset(of: [getpid(), 1]))
    }
}
