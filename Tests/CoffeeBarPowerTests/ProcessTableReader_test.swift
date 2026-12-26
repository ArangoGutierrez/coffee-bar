// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import Testing
@testable import CoffeeBarCore
import CoffeeBarPower

@Test func theTableOfThisMacHasThisProcessItsParentAndItsChild() throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["60"]
    try child.run()
    defer {
        child.terminate()
        child.waitUntilExit()
    }
    let table = SystemProcessInspector().processTable()
    #expect(table.ancestors(of: getpid()).contains(getppid()) || getppid() == 1)
    #expect(table.descendants(of: getpid()).contains(child.processIdentifier))
    #expect(table.entries[child.processIdentifier]?.path == "/bin/sleep")
    #expect(table.entries[1]?.path == "/sbin/launchd", "a process of another user is in it too")
}
