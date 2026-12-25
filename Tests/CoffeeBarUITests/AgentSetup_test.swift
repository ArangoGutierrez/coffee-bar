// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import CoffeeBarCore
@testable import CoffeeBarUI

@MainActor
@Test func eachToolGetsItsOwnLinesWithThePathOfThisApp() {
    let rows = AgentSetup.rows(folder: "/opt/homebrew/Cellar/coffee-bar/0.4.0/CoffeeBar.app/Contents/MacOS")
    #expect(rows.map(\.tool) == [.claudeCode, .codex, .cursor])
    #expect(rows.allSatisfy { $0.lines.contains("/opt/homebrew/opt/coffee-bar/CoffeeBar.app/Contents/MacOS/coffeebar") })
    #expect(Set(rows.map(\.lines)).count == 3 && Set(rows.map(\.place)).count == 3)
}

@MainActor
@Test func aPathThatDoesNotLastGetsAdviceInsteadOfLines() {
    #expect(AgentSetup.rows(folder: "/private/var/folders/x/AppTranslocation/1/d/CoffeeBar.app/Contents/MacOS").isEmpty)
    #expect(AgentSetup.rows(folder: nil).isEmpty)
    #expect(AgentSetup.moveFirst.contains("Move it to Applications"))
}

@MainActor
@Test func theSectionSaysHowLongARequestMayLast() {
    #expect(AgentSetup.what.contains("for up to 4 hours at a time"))
}
