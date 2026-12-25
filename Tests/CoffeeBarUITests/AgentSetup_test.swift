// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import CoffeeBarCore
@testable import CoffeeBarUI

@MainActor
@Test func eachToolGetsItsOwnLinesWithThePathOfThisApp() {
    let rows = AgentSetup.rows(folder: "/Users/x/src/coffee-bar/build/CoffeeBar.app/Contents/MacOS", home: "/Users/x")
    #expect(rows.count == 3)
    #expect(rows.allSatisfy { $0.lines.contains("/Users/x/src/coffee-bar/build/CoffeeBar.app/Contents/MacOS/coffeebar") })
    #expect(Set(rows.map(\.lines)).count == 3 && Set(rows.map(\.place)).count == 3)
}

@MainActor
@Test(arguments: [
    "/Applications/CoffeeBar.app/Contents/MacOS", "/Users/x/Applications/CoffeeBar.app/Contents/MacOS",
    "/opt/homebrew/Cellar/coffee-bar/0.4.0/CoffeeBar.app/Contents/MacOS",
    "/usr/local/Cellar/coffee-bar/0.4.0/CoffeeBar.app/Contents/MacOS",
])
func thePluginComesFirstWhereItFindsTheApp(_ folder: String) throws {
    let rows = AgentSetup.rows(folder: folder, home: "/Users/x")
    #expect(rows.count == 4)
    let plugin = try #require(rows.first)
    #expect(plugin.lines == "claude plugin install coffee-bar --marketplace ArangoGutierrez/coffee-bar")
    #expect(plugin.place.contains("also wires the hooks"))
    #expect(plugin.place.contains("Needs Claude Code 2.1.335 or later."))
}

@MainActor
@Test(arguments: [
    "/Applications/Other/CoffeeBar.app/Contents/MacOS", "/Users/y/Applications/CoffeeBar.app/Contents/MacOS",
    "/Applications/CoffeeBar 2.app/Contents/MacOS",
])
func thePluginIsNotOfferedWhereItWouldNotFindTheApp(_ folder: String) {
    #expect(AgentSetup.rows(folder: folder, home: "/Users/x").count == 3)
}

@MainActor
@Test func aPathThatDoesNotLastGetsAdviceInsteadOfLines() {
    #expect(AgentSetup.rows(folder: "/private/var/folders/x/AppTranslocation/1/d/CoffeeBar.app/Contents/MacOS",
                            home: "/Users/x").isEmpty)
    #expect(AgentSetup.rows(folder: nil, home: "/Users/x").isEmpty)
    #expect(AgentSetup.moveFirst.contains("Move it to Applications"))
}

@MainActor
@Test func theSectionSaysHowLongARequestMayLast() {
    #expect(AgentSetup.what.contains("for up to 4 hours at a time"))
}
