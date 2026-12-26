// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import CoffeeBarCore

private func process(_ pid: Int32, under parent: Int32, _ path: String = "/usr/libexec/thing") -> ProcessTable.Entry {
    ProcessTable.Entry(pid: pid, parent: parent, path: path)
}

/// A browser with two levels of helpers, and a terminal in which an agent runs
/// a test that drives a browser of its own.
private let mac = ProcessTable([
    process(1, under: 0, "/sbin/launchd"),
    process(100, under: 1, "/Applications/Browser.app/Contents/MacOS/Browser"),
    process(101, under: 100), process(102, under: 101), process(103, under: 100),
    process(200, under: 1, "/Applications/Some Terminal.app/Contents/MacOS/terminal"),
    process(201, under: 200, "/bin/zsh"),
    process(202, under: 201, "/Users/me/.local/bin/claude"),
    process(203, under: 202, "/bin/zsh"),
    process(204, under: 203, "/Applications/Browser.app/Contents/MacOS/Browser"),
    process(205, under: 201, "/usr/bin/top"),
])

@Test func aProcessTableKnowsEverythingAnAppStarted() {
    #expect(mac.descendants(of: 100) == [101, 102, 103])
    #expect(mac.descendants(of: 102) == [])
    #expect(mac.descendants(of: 999) == [])
}

@Test func aProcessTableThatGoesRoundStillEnds() {
    let ring = ProcessTable([process(10, under: 12), process(11, under: 10), process(12, under: 11)])
    #expect(ring.descendants(of: 10) == [11, 12])
    #expect(ring.family(ofAgents: [10]) == [10, 11, 12])
}

@Test func theFamilyOfAnAgentIsWhatItStartedAndWhatStartedIt() {
    let family = mac.family(ofAgents: [])
    #expect(family == [200, 201, 202, 203, 204], "the terminal, its shell, the agent, and the browser the agent drives")
    #expect(!family.contains(100), "the same browser, started by the user, is not the agent's")
    #expect(!family.contains(205), "a neighbour of the agent is not its family")
    #expect(!family.contains(1), "launchd starts everything, which says nothing")
    #expect(mac.startedByAgents([]) == [203, 204], "neither the agent nor what it runs in")
}

@Test func anAgentWhoseProgramSaysNothingIsKnownByItsHook() {
    let table = ProcessTable([process(300, under: 1), process(301, under: 300, "/opt/homebrew/bin/node"),
                              process(302, under: 301)])
    #expect(table.family(ofAgents: []) == [])
    #expect(table.family(ofAgents: [301]) == [300, 301, 302])
    #expect(table.family(ofAgents: [999]) == [999], "one that has just ended costs nothing")
    #expect(table.startedByAgents([301]) == [302], "the app in which it runs is none of its own")
    #expect(table.startedByAgents([]) == [])
}

@Test(arguments: [
    ("/Users/me/.local/bin/claude", true),
    ("/Users/me/.local/share/claude/versions/2.1.358", true),
    ("/Users/me/Library/Application Support/Claude/claude-code/2.1.357/1f/claude.app/Contents/MacOS/claude", true),
    ("/opt/homebrew/Caskroom/codex/0.90.0/codex-aarch64-apple-darwin", true),
    ("/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex-code-mode-host", true),
    ("/Users/me/.local/share/cursor-agent/versions/2026.12.01/node", true),
    ("/Applications/Claude.app/Contents/MacOS/Claude", false),
    ("/Applications/Claudette.app/Contents/MacOS/claudette", false),
    ("/opt/homebrew/bin/node", false),
    // The name of a user, and of a folder with sources.
    ("/Users/claude/Applications/Music.app/Contents/MacOS/Music", false),
    ("/Users/me/src/codex/node_modules/esbuild/bin/esbuild", false),
    ("/Users/me/src/claude/build/server", false),
    ("", false),
])
func anAgentIsKnownByThePathOfItsProgram(path: String, isAgent: Bool) {
    let table = ProcessTable([process(50, under: 1, path)])
    #expect(table.family(ofAgents: []) == (isAgent ? [50] : []))
}
