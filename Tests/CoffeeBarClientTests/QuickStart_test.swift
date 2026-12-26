// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import CoffeeBarCore
@testable import CoffeeBarClient

private func text(_ path: String) throws -> String {
    try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: path), encoding: .utf8)
}

private func quickStart() throws -> String { try text("docs/QUICKSTART.md") }

@Test func theSkillNamesEveryToolAndItsLimit() throws {
    let skill = try text("plugin/skills/keep-awake/SKILL.md")
    for tool in MCPTool.allCases { #expect(skill.contains("`\(tool.rawValue)`"), "\(tool.rawValue)") }
    #expect(skill.contains("The most is \(MCPTool.minutes.upperBound) minutes."))
    #expect(!skill.lowercased().contains("commit"), "what to do with the user's work is not this app's business")
    #expect(skill.split(separator: "\n", omittingEmptySubsequences: false).count <= 60)
}

@Test func theQuickStartNamesEveryToolAndItsLimits() throws {
    let page = try quickStart()
    for tool in MCPTool.allCases {
        #expect(page.contains("| `\(tool.rawValue)` |"), "the quick start has no row for \(tool.rawValue)")
    }
    #expect(page.contains("awake for \(MCPTool.minutes.lowerBound) to \(MCPTool.minutes.upperBound) minutes"))
}

@Test func theLinesInTheQuickStartWork() throws {
    let page = try quickStart()
    let command = "/Applications/CoffeeBar.app/Contents/MacOS/coffeebar"
    // The app quotes the path, and this one needs no quotes.
    let line = try #require(ControlSnippet.lines(for: .claudeCode, command: command))
    #expect(page.contains(line.replacing("'", with: "") + "\n"))

    let hold = try #require(page.split(separator: "\n").first { $0.hasPrefix("\(command) hold ") })
    #expect(hold == "\(command) hold --for 90m --reason \"nightly build\" --pid $$")
    let typed = ["hold", "--for", "90m", "--reason", "nightly build", "--pid", "41", "--id", "a"]
    #expect(try Command.parse(typed).0 == .hold(try LeaseRequest(id: "a", holder: "Command line",
                                                                reason: "nightly build", seconds: 5_400, pid: 41)))
}
