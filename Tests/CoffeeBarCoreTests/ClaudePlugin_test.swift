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
    // What git tracks and not what is in the folder: Finder and Claude Code leave things of their own there.
    #expect(Set(try trackedTextFiles().filter { $0.hasPrefix("plugin/") }.map { String($0.split(separator: "/")[1]) }).sorted()
        == [".claude-plugin", ".codex-plugin", ".mcp.json", "codex-mcp.json", "hooks", "scripts", "skills"])
}

@Test func anUpdateOfTheAppIsAnUpdateOfThePlugin() throws {
    // Claude Code takes a changed plugin only with a new version.
    let log = try String(contentsOf: repository.appending(path: "CHANGELOG.md"), encoding: .utf8)
    let newest = try #require(log.split(separator: "\n").first { $0.hasPrefix("## [") }?.dropFirst(4).prefix { $0 != "]" })
    let version = try #require(try object("plugin/.claude-plugin/plugin.json")["version"] as? String)
    // Between two releases `main` can hold what no released app understands. A version
    // of its own keeps such a copy from passing for the release, and makes the release
    // an update for whoever took it.
    let parts = version.split(separator: "-", maxSplits: 1)
    #expect(version == newest || (parts.count == 2 && parts[0].compare(newest, options: .numeric) == .orderedDescending),
            "\(version) is neither \(newest) nor a pre-release of the version after it")
    let checklist = try String(contentsOf: repository.appending(path: ".github/ISSUE_TEMPLATE/release.yml"),
                               encoding: .utf8)
    #expect(checklist.contains("grep '\"version\"' plugin/.claude-plugin/plugin.json"))
}

@Test func thePluginIsRefusedByAClaudeCodeThatDoesNotKnowItsHooks() throws {
    let engines = try object("plugin/.claude-plugin/plugin.json")["engines"] as? [String: String]
    // The oldest one in which `register.js` was seen to report. `Interrupt` came earlier,
    // and whoever pastes the hooks needs no more than that.
    #expect(engines == ["claude-code": ">=2.1.355"])
    #expect(HookHealth.interruptNeedsVersion == "2.1.335")
    let notes = try String(contentsOf: repository.appending(path: "docs/releases/v0.4.0.md"), encoding: .utf8)
    #expect(notes.contains("`claude plugin install coffee-bar --marketplace ArangoGutierrez/coffee-bar`, with 2.1.355 or later"))
}

/// The command names no version, so it takes what is there on that day. Whoever wants
/// one version has to know both that and how.
@Test func thePagesSayThatTheCommandsFollowTheDefaultBranch() throws {
    for page in ["docs/QUICKSTART.md", "SECURITY.md"] {
        let text = try words(of: page)
        #expect(text.contains("the default branch of this repository"), "\(page)")
    }
    let page = try words(of: "docs/QUICKSTART.md")
    for line in ["claude plugin marketplace add ArangoGutierrez/coffee-bar@v0.4.0",
                 "claude plugin install coffee-bar@coffee-bar",
                 "codex plugin marketplace add ArangoGutierrez/coffee-bar@v0.4.0"] {
        #expect(page.contains("`\(line)`"), "\(line)")
    }
}

private func words(of page: String) throws -> String {
    try String(contentsOf: repository.appending(path: page), encoding: .utf8)
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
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
    func run(_ arguments: [String], input: Data = Data()) throws -> Ran {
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
        // A script that ends early is an error here, and not the end of the tests.
        #expect(fcntl(pipes[0].fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0)
        try process.run()
        if !input.isEmpty { try pipes[0].fileHandleForWriting.write(contentsOf: input) }
        try pipes[0].fileHandleForWriting.close()
        let said = pipes.dropFirst().map { String(decoding: $0.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
        process.waitUntilExit()
        return Ran(status: process.terminationStatus, output: said[0], error: said[1])
    }
}

@Test func theScriptLooksWhereTheAppSaysThePluginLooks() throws {
    let text = try String(contentsOf: script, encoding: .utf8)
    #expect(FileManager.default.isExecutableFile(atPath: script.path))
    // The Mac's own folder comes first: any program of the user may write to
    // the one at home.
    #expect(ControlSnippet.pluginPlaces(home: "/Users/a b") == [
        "/Applications", "/opt/homebrew/opt/coffee-bar", "/usr/local/opt/coffee-bar", "/Users/a b/Applications",
    ])
    #expect(text.contains("for place in " + ControlSnippet.pluginPlaces(home: "").dropLast().joined(separator: " ")
                          + " \"$HOME/Applications\"; do\n"))
}

@Test func theScriptBecomesTheCommandOfTheFirstAppItFinds() throws {
    let places = try Places()
    let mac = places.root.appending(path: "Applications")
    try places.install("own", in: places.home.appending(path: "Applications"))
    #expect(try places.run(["mcp"]).output == "own 1 mcp\n")
    try places.install("homebrew", in: places.root.appending(path: "opt/homebrew/opt/coffee-bar"))
    #expect(try places.run(["hook", "--tool=claude-code", "a b"], input: Data("{}\n".utf8))
            == Ran(status: 3, output: "homebrew 3 hook --tool=claude-code a b\n{}\n"))
    // An app of an earlier version has no such command, and is passed over.
    try FileManager.default.createDirectory(at: mac.appending(path: "CoffeeBar.app/Contents/MacOS"),
                                            withIntermediateDirectories: true)
    #expect(try places.run(["mcp"]).output == "homebrew 1 mcp\n")
    // So is one that may not run.
    try places.install("mac", in: mac, mode: 0o644)
    #expect(try places.run(["mcp"]).output == "homebrew 1 mcp\n")
    try places.install("mac", in: mac)
    #expect(try places.run(["mcp"]).output == "mac 1 mcp\n")
}

@Test func withoutTheAppAHookIsSilentAndTheServerSaysWhatToInstall() throws {
    let places = try Places()
    // More than a pipe holds: the agent is still writing when the script starts.
    let large = Data(repeating: 0x20, count: 1 << 20)
    #expect(try places.run(["hook", "--tool=claude-code"], input: large) == Ran())
    #expect(try places.run(["mcp"]) == Ran(status: 4, error: """
        coffee-bar 0.4.0 or later is not in the Applications folder and did not come from Homebrew. \
        Get it from https://github.com/ArangoGutierrez/coffee-bar and open it once.

        """))
}

@Test func theQuickStartHasTheLineOfTheAppAndItsConditions() throws {
    let page = try String(contentsOf: repository.appending(path: "docs/QUICKSTART.md"), encoding: .utf8)
    let line = try #require(ControlSnippet.pluginLine(
        for: .claudeCode, command: "/Applications/CoffeeBar.app/Contents/MacOS/coffeebar", home: "/Users/a"))
    #expect(line == "claude plugin install coffee-bar --marketplace ArangoGutierrez/coffee-bar")
    #expect(page.contains("```bash\n\(line)\n```"))
    #expect(page.contains("It needs coffee-bar 0.4.0 or later and Claude Code 2.1.355 or later."))
    for verb in ["update", "uninstall"] {
        #expect(page.contains("`claude plugin \(verb) \(ControlSnippet.pluginID)`"))
    }
}

@Test func theQuickStartHasTheLineForCodexAndTheTrustItNeeds() throws {
    let page = try String(contentsOf: repository.appending(path: "docs/QUICKSTART.md"), encoding: .utf8)
    let line = try #require(ControlSnippet.pluginLine(
        for: .codex, command: "/Applications/CoffeeBar.app/Contents/MacOS/coffeebar", home: "/Users/a"))
    #expect(page.contains("```bash\n\(line)\n```"))
    // Without it Codex runs none of the hooks, and nothing says so here.
    #expect(page.contains("type `/hooks`, and trust those of coffee-bar"))
    #expect(page.contains("`codex plugin marketplace upgrade`"))
    #expect(page.contains("`codex plugin remove \(ControlSnippet.pluginID)`"))
}

/// The user chose the plugins with this gap known. Whoever comes later learns of
/// it from the page, and with what was measured.
@Test(arguments: ["docs/QUICKSTART.md", "docs/ACCEPTED-RISKS.md"])
func thePagesSayWhatThePluginDoesNotCount(page: String) throws {
    let text = try words(of: page)
    #expect(text.contains("a request that you stop"), "\(page)")
    #expect(text.contains("32,556 of 94,032"), "\(page)")
    #expect(text.contains("66,452 of 128,271"), "\(page)")
}

@Test func codexGetsALineOfItsOwnAndCursorNone() {
    let app = "/Applications/CoffeeBar.app/Contents/MacOS/coffeebar"
    #expect(ControlSnippet.pluginLine(for: .codex, command: app, home: "/Users/a")
            == "codex plugin marketplace add ArangoGutierrez/coffee-bar && codex plugin add coffee-bar@coffee-bar")
    #expect(ControlSnippet.pluginLine(for: .cursor, command: app, home: "/Users/a") == nil)
    #expect(ControlSnippet.pluginLine(for: .codex, command: "/Users/a/build/coffeebar", home: "/Users/a") == nil)
}

@Test(arguments: ["/Applications/Other/CoffeeBar.app", "/Applications/CoffeeBar 2.app", "/Users/b/Applications/CoffeeBar.app"])
func anAppThatThePluginWouldNotFindGetsNoLine(app: String) {
    #expect(ControlSnippet.pluginLine(for: .claudeCode, command: "\(app)/Contents/MacOS/coffeebar", home: "/Users/a") == nil)
}
