// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import CoffeeBarCore

@Test(arguments: [
    ("/Applications/CoffeeBar.app/Contents/MacOS", "/Applications/CoffeeBar.app/Contents/MacOS/coffeebar"),
    ("/opt/homebrew/Cellar/coffee-bar/0.4.0/CoffeeBar.app/Contents/MacOS",
     "/opt/homebrew/opt/coffee-bar/CoffeeBar.app/Contents/MacOS/coffeebar"),
    ("/usr/local/Cellar/coffee-bar/HEAD-1a2b3c4_1/CoffeeBar.app/Contents/MacOS",
     "/usr/local/opt/coffee-bar/CoffeeBar.app/Contents/MacOS/coffeebar"),
    ("/Users/a/Cellar/CoffeeBar.app", "/Users/a/Cellar/CoffeeBar.app/coffeebar"),
])
func theLinesNameAPathThatOutlivesAnUpdate(_ folder: String, _ path: String) {
    #expect(ControlSnippet.lastingPath(ofCommandIn: folder) == path)
}

@Test func anAppAtAPathThatMacOSMadeUpHasNoLines() {
    #expect(ControlSnippet.lastingPath(
        ofCommandIn: "/private/var/folders/x/y/T/AppTranslocation/6F1B/d/CoffeeBar.app/Contents/MacOS") == nil)
}

// The two texts below were given to Claude Code 2.1.358 and Codex 0.180.0, which
// kept the path as it is here.
private let awkward = #"/Users/a b/it's "here"/CoffeeBar.app/Contents/MacOS/coffeebar"#

@Test func theLinesForEachToolKeepAnAwkwardPathWhole() throws {
    #expect(ControlSnippet.lines(for: .claudeCode, command: awkward) == #"claude mcp add --scope user coffee-bar -- "#
            + #"'/Users/a b/it'\''s "here"/CoffeeBar.app/Contents/MacOS/coffeebar' mcp"#)
    #expect(ControlSnippet.lines(for: .codex, command: awkward) == #"""
        [mcp_servers.coffee-bar]
        command = "/Users/a b/it's \"here\"/CoffeeBar.app/Contents/MacOS/coffeebar"
        args = ["mcp"]
        """#)
    #expect(ControlSnippet.lines(for: .codex, command: #"/a\b"#)?.contains(#"command = "/a\\b""#) == true)

    let cursor = try #require(ControlSnippet.lines(for: .cursor, command: awkward))
    let object = try JSONSerialization.jsonObject(with: Data(cursor.utf8)) as? [String: [String: [String: Any]]]
    let entry = try #require(object?["mcpServers"]?["coffee-bar"])
    #expect(entry["command"] as? String == awkward && entry["args"] as? [String] == ["mcp"] && entry.count == 2)
}

@Test func everyToolWithHooksHasLinesAndAPlaceForThem() {
    for tool in AgentTool.hookTools {
        #expect(ControlSnippet.lines(for: tool, command: "/a") != nil)
        #expect(ControlSnippet.place(for: tool) != nil)
    }
    #expect(ControlSnippet.lines(for: .activityBridge, command: "/a") == nil)
}
