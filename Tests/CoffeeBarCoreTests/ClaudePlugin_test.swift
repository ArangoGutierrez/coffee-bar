// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import CoffeeBarCore

private let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func object(_ path: String) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: repository.appending(path: path)))
        as? [String: Any], "\(path)")
}

private let script = repository.appending(path: "plugin/scripts/coffeebar")

@Test func theMarketplaceLeadsToThePlugin() throws {
    let market = try object(".claude-plugin/marketplace.json")
    #expect(market["name"] as? String == "coffee-bar")
    let entries = try #require(market["plugins"] as? [[String: Any]])
    #expect(entries.count == 1)
    #expect(entries.first?["name"] as? String == "coffee-bar" && entries.first?["source"] as? String == "./plugin")
    #expect(try object("plugin/.claude-plugin/plugin.json")["name"] as? String == "coffee-bar")
    #expect(ControlSnippet.pluginID == "coffee-bar@coffee-bar")
}

@Test func thePluginWiresTheEventsThatTheSnippetWires() throws {
    let hooks = try #require(try object("plugin/hooks/hooks.json")["hooks"] as? [String: [[String: Any]]])
    #expect(hooks.keys.sorted() == [
        "Interrupt", "Notification", "PermissionDenied", "PostToolUse", "PostToolUseFailure", "PreToolUse",
        "SessionEnd", "SessionStart", "Stop", "StopFailure", "UserPromptSubmit",
    ])
    #expect(Set(hooks.keys) == Set(HookHealth.requiredEvents + HookHealth.advisedEvents(for: .claudeCode)))
    for (event, groups) in hooks {
        let group = try #require(groups.first, "\(event)")
        #expect(groups.count == 1, "\(event)")
        #expect(group["matcher"] as? String == (event.hasSuffix("ToolUse") || event == "PostToolUseFailure" ? "*" : nil),
                "\(event)")
        let handlers = try #require(group["hooks"] as? [[String: Any]], "\(event)")
        #expect(handlers.count == 1, "\(event)")
        #expect(handlers.first?["type"] as? String == "command", "\(event)")
        #expect(handlers.first?["command"] as? String == "${CLAUDE_PLUGIN_ROOT}/scripts/coffeebar", "\(event)")
        #expect(handlers.first?["args"] as? [String] == ["hook", "--tool=claude-code"], "\(event)")
        #expect(handlers.first?["timeout"] as? Int == 5, "\(event)")
        #expect(handlers.first?["async"] == nil, "\(event) must arrive in order")
    }
}

@Test func thePluginBringsTheServerOfTheSameCommand() throws {
    let servers = try #require(try object("plugin/.mcp.json")["mcpServers"] as? [String: [String: Any]])
    #expect(servers.count == 1)
    let server = try #require(servers["coffee-bar"])
    #expect(server["command"] as? String == "${CLAUDE_PLUGIN_ROOT}/scripts/coffeebar")
    #expect(server["args"] as? [String] == ["mcp"])
}

@Test func thePluginAsksForNoPermission() throws {
    // A skill can allow tools for itself, and a plugin can carry settings.
    let skill = try String(contentsOf: repository.appending(path: "plugin/skills/keep-awake/SKILL.md"), encoding: .utf8)
    #expect(skill.hasPrefix("---\nname: keep-awake\ndescription: "))
    #expect(!skill.contains("allowed-tools") && !skill.contains("hooks:"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: repository.appending(path: "plugin").path).sorted()
            == [".claude-plugin", ".mcp.json", "hooks", "scripts", "skills"])
}

@Test func theSkillNamesTheToolsThatThereAre() throws {
    let skill = try String(contentsOf: repository.appending(path: "plugin/skills/keep-awake/SKILL.md"), encoding: .utf8)
    for tool in ["`keep_awake`", "`release`", "`power_status`"] { #expect(skill.contains(tool), "\(tool)") }
    #expect(skill.split(separator: "\n", omittingEmptySubsequences: false).count <= 60)
}

// MARK: - The script

private struct Ran: Equatable {
    var status: Int32 = 0, output = "", error = ""
}

/// A home folder for the script, and folders in place of the ones outside of it.
private final class Places {
    let root: URL
    var home: URL { root.appending(path: #"it's "my" home"#) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "plugin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    /// An app in `folder` whose command says its name, its arguments and its input.
    func install(_ name: String, in folder: URL, mode: Int = 0o755) throws {
        let programs = folder.appending(path: "CoffeeBar.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
        let command = programs.appending(path: "coffeebar")
        try "#!/bin/sh\necho \(name) \"$#\" \"$@\"\ncat\nexit 3\n".write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: command.path)
    }

    /// Runs the script with every place outside of the home folder moved under
    /// `root`, so that an app on this Mac plays no part.
    func run(_ arguments: [String], input: String = "") throws -> Ran {
        var text = try String(contentsOf: script, encoding: .utf8)
        for place in ["/Applications", "/opt/homebrew", "/usr/local"] {
            text = text.replacing(" \(place)", with: " \(root.path)\(place)")
        }
        let copy = root.appending(path: "coffeebar.sh")
        try text.write(to: copy, atomically: true, encoding: .utf8)
        let process = Process(), pipes = [Pipe(), Pipe(), Pipe()]
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [copy.path] + arguments
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        (process.standardInput, process.standardOutput, process.standardError) = (pipes[0], pipes[1], pipes[2])
        try process.run()
        try pipes[0].fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try pipes[0].fileHandleForWriting.close()
        let said = pipes.dropFirst().map { String(decoding: $0.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
        process.waitUntilExit()
        return Ran(status: process.terminationStatus, output: said[0], error: said[1])
    }
}

@Test func theScriptLooksWhereTheAppSaysThePluginLooks() throws {
    let text = try String(contentsOf: script, encoding: .utf8)
    #expect(FileManager.default.isExecutableFile(atPath: script.path))
    #expect(ControlSnippet.pluginPlaces(home: "/Users/a b") == [
        "/Users/a b/Applications", "/Applications", "/opt/homebrew/opt/coffee-bar", "/usr/local/opt/coffee-bar",
    ])
    #expect(text.contains("for place in \"$HOME/Applications\" "
                          + ControlSnippet.pluginPlaces(home: "").dropFirst().joined(separator: " ") + "; do\n"))
}

@Test func theScriptBecomesTheCommandOfTheFirstAppItFinds() throws {
    let places = try Places()
    let homebrew = places.root.appending(path: "opt/homebrew/opt/coffee-bar")
    try places.install("homebrew", in: homebrew)
    #expect(try places.run(["hook", "--tool=claude-code", "a b"], input: "{}\n")
            == Ran(status: 3, output: "homebrew 3 hook --tool=claude-code a b\n{}\n"))
    // An app of an earlier version has no such command, and is passed over.
    try FileManager.default.createDirectory(
        at: places.root.appending(path: "Applications/CoffeeBar.app/Contents/MacOS"), withIntermediateDirectories: true)
    #expect(try places.run(["mcp"]).output == "homebrew 1 mcp\n")
    try places.install("own", in: places.home.appending(path: "Applications"))
    #expect(try places.run(["mcp"]).output == "own 1 mcp\n")
    // One that may not run is passed over as well.
    try places.install("own", in: places.home.appending(path: "Applications"), mode: 0o644)
    #expect(try places.run(["mcp"]).output == "homebrew 1 mcp\n")
}

@Test func withoutTheAppAHookIsSilentAndTheServerSaysWhatToInstall() throws {
    let places = try Places()
    #expect(try places.run(["hook", "--tool=claude-code"], input: "{}") == Ran())
    #expect(try places.run(["mcp"]) == Ran(status: 4, error: """
        coffee-bar 0.4.0 or later is not in the Applications folder and did not come from Homebrew. \
        Get it from https://github.com/ArangoGutierrez/coffee-bar and open it once.

        """))
}

@Test func theQuickStartHasTheLineOfTheAppAndItsConditions() throws {
    let page = try String(contentsOf: repository.appending(path: "docs/QUICKSTART.md"), encoding: .utf8)
    let line = try #require(ControlSnippet.pluginLine(
        command: "/Applications/CoffeeBar.app/Contents/MacOS/coffeebar", home: "/Users/a"))
    #expect(line == "claude plugin install coffee-bar --marketplace ArangoGutierrez/coffee-bar")
    #expect(page.contains("```bash\n\(line)\n```"))
    // An older one refuses the hook that it does not know.
    #expect(page.contains("It needs Claude Code \(HookHealth.interruptNeedsVersion) or later."))
    for verb in ["update", "uninstall"] {
        #expect(page.contains("`claude plugin \(verb) \(ControlSnippet.pluginID)`"))
    }
}
