// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import CoffeeBarPower
import Foundation
import Testing
@testable import CoffeeBarUI

// What "Your agents" says about each tool, and the one thing it offers to do.

private let command = "one command"

private func row(_ tool: AgentTool, _ hooks: HookHealthStatus?, heard: Bool = false,
                 count: AgentState.Count = .notReported, command: String? = command) -> AgentRow {
    AgentRow(tool, AgentState(hooks: hooks, isHeard: heard, count: count, command: command))
}

@Test func anAgentThatIsNotSetUpGetsOneCommand() {
    let missing = HookHealthStatus.missing(HookHealth.requiredEvents)
    for hooks in [nil, .unreadable, missing] {
        #expect(row(.claudeCode, hooks) == AgentRow(
            tool: .claudeCode, mark: .off, line: "Run this in a terminal, then start a new session.",
            action: .run(command)))
    }
    #expect(row(.codex, nil) == AgentRow(
        tool: .codex, mark: .off,
        line: "Run this in a terminal and start a new session. Type /hooks there, and trust those of coffee-bar.",
        action: .run(command)))
    // Cursor has no plugin, and nothing that counts.
    #expect(row(.cursor, nil, command: nil) == AgentRow(
        tool: .cursor, mark: .off,
        line: "Copy the hooks into ~/.cursor/hooks.json. Cursor does not report its tokens on this Mac.",
        action: .copyHooks))
}

@Test func anAppThatThePluginWouldNotFindIsMovedFirst() {
    for tool in [AgentTool.claudeCode, .codex] {
        #expect(row(tool, nil, command: nil) == AgentRow(
            tool: tool, mark: .off,
            line: "Move CoffeeBar.app to Applications, where the plugin looks for it. Then one command connects this agent.",
            action: nil))
        #expect(row(tool, .strandedPlugin, command: nil) == AgentRow(
            tool: tool, mark: .problem,
            line: "The plugin is installed and does not find coffee-bar. Move CoffeeBar.app to Applications.",
            action: nil))
    }
}

@Test func anInstalledPluginWaitsForItsFirstSession() {
    #expect(row(.claudeCode, .wired, count: .nothingYet) == AgentRow(
        tool: .claudeCode, mark: .waiting,
        line: "Set up, and waiting for a session. One that was open before does not report, so start a new one.",
        action: nil))
    #expect(row(.codex, .wired, count: .nothingYet) == AgentRow(
        tool: .codex, mark: .waiting,
        line: "Set up, and waiting for a session. Start a new one, type /hooks, and trust those of coffee-bar.",
        action: nil))
    #expect(row(.cursor, .wired) == AgentRow(
        tool: .cursor, mark: .waiting, line: "Set up, and waiting for a session.", action: nil))
}

@Test func aConnectedAgentSaysWhenItWasCounted() {
    #expect(row(.codex, .wired, heard: true, count: .last("at 15:12")) == AgentRow(
        tool: .codex, mark: .connected, line: "Connected. The last count came at 15:12.", action: .details))
    #expect(row(.codex, .wired, heard: true, count: .nothingYet) == AgentRow(
        tool: .codex, mark: .connected, line: "Connected. No tokens counted yet.", action: nil))
    #expect(row(.codex, .wired, heard: true, count: .off) == AgentRow(
        tool: .codex, mark: .connected, line: "Connected. Counting tokens is switched off.", action: nil))
    #expect(row(.cursor, .wired, heard: true) == AgentRow(
        tool: .cursor, mark: .connected, line: "Connected. Cursor does not report its tokens on this Mac.", action: nil))
    // Hooks in the settings of one project: the file of the user has none, and events come.
    #expect(row(.claudeCode, nil, heard: true, count: .last("at 15:12")).mark == .connected)
}

@Test func hooksThatWerePastedCountNoTokensAndTheRowSaysWhatDoes() {
    #expect(row(.claudeCode, .wired, heard: true) == AgentRow(
        tool: .claudeCode, mark: .connected,
        line: "Connected, but its tokens are not counted. Run this in a terminal, then take the pasted hooks out.",
        action: .run(command)))
    #expect(row(.claudeCode, .wired) == AgentRow(
        tool: .claudeCode, mark: .waiting,
        line: "Set up, but its tokens are not counted. Run this in a terminal, then take the pasted hooks out.",
        action: .run(command)))
    #expect(row(.codex, .wired, heard: true, command: nil) == AgentRow(
        tool: .codex, mark: .connected,
        line: "Connected, but its tokens are not counted. For that, move CoffeeBar.app to Applications first.",
        action: nil))
}

@Test func hooksThatAreNotCompleteAreAProblemEvenWhileEventsCome() {
    #expect(row(.claudeCode, .missing(["Stop"]), heard: true) == AgentRow(
        tool: .claudeCode, mark: .problem,
        line: "Some of the hooks are missing. This command brings them all. Then take the pasted ones out.",
        action: .run(command)))
    #expect(row(.codex, .missing(["Stop"]), command: nil) == AgentRow(
        tool: .codex, mark: .problem, line: "Some of the hooks are missing. Copy them again, under Set up by hand.",
        action: nil))
    #expect(row(.cursor, .missing(["stop"]), command: nil) == AgentRow(
        tool: .cursor, mark: .problem, line: "Some of the hooks are missing. Copy them again into ~/.cursor/hooks.json.",
        action: .copyHooks))
}

@Test func everyMarkIsSaidAndNotOnlyDrawn() {
    let marks: [AgentRow.Mark] = [.connected, .waiting, .off, .problem]
    #expect(marks.map(\.spoken) == ["Connected", "Waiting", "Not set up", "Needs attention"])
    #expect(Set(marks.map(\.symbol)).count == 4)
}

// MARK: - From the model

private struct Health: HookHealthProviding {
    var found: [AgentTool: HookHealthStatus] = [:]
    var reporters: Set<AgentTool> = []
    func status() -> HookHealthStatus { found[.claudeCode] ?? .unreadable }
    func statuses(advising selected: Set<AgentTool>) -> [AgentTool: HookHealthStatus] {
        found.merging(selected.map { ($0, .unreadable) }) { here, _ in here }
    }
    func reportsInterrupts() -> Bool? { true }
    func tokenReporters() -> Set<AgentTool> { reporters }
}

@MainActor
private func model(_ health: Health, tokens: TokenTap? = nil) -> ServingModel {
    ServingModel(holder: Holder(), reader: Reader(), health: health, settings: TokenMemorySettings(), tokens: tokens)
}

private final class Holder: AssertionHolding, @unchecked Sendable {
    @discardableResult
    func acquire(displaySleep: Bool) -> Bool { true }
    func release() {}
}

private struct Reader: PowerReadingProviding {
    func read() -> PowerReading { PowerReading(source: .ac, percent: 80) }
}

private let folder = "/Applications/CoffeeBar.app/Contents/MacOS"
private let gmt = TimeZone(identifier: "GMT")!

@MainActor
@Test func theModelFillsTheRows() throws {
    let bench = TokenBench(wiring: .notWired)
    let model = model(Health(found: [.codex: .wired], reporters: [.codex]), tokens: bench.tap)
    model.refresh()
    #expect(model.agentRows(folder: folder, home: "/Users/x", now: bench.now, zone: gmt).map(\.mark) == [.off, .waiting, .off])

    model.ingest(from: .codex, HookEvent(hookEventName: "SessionStart", sessionID: "s", cwd: nil))
    let rows = model.agentRows(folder: folder, home: "/Users/x", now: bench.now, zone: gmt)
    #expect(rows.map(\.tool) == [.claudeCode, .codex, .cursor])
    #expect(rows[0].action == .run("claude plugin install coffee-bar --marketplace ArangoGutierrez/coffee-bar"))
    #expect(rows[1].line == "Connected. No tokens counted yet.")
    #expect(rows[2].action == .copyHooks)

    let usage = RequestUsage(id: nil, model: "m", source: "main", counts: [.input: 10])
    model.ingest(from: .codex, HookEvent(hookEventName: "PostModelRequest", sessionID: "s", cwd: nil, usage: usage))
    let counted = model.agentRows(folder: folder, home: "/Users/x", now: bench.now, zone: gmt)[1]
    #expect(counted.mark == .connected && counted.action == .details)
    #expect(counted.line.hasPrefix("Connected. The last count came at 12:00"))

    bench.tap.setOn(false)
    #expect(model.agentRows(folder: folder, home: "/Users/x", now: bench.now, zone: gmt)[1].line
            == "Connected. Counting tokens is switched off.")
}

@MainActor
@Test func aRequestAloneShowsThatThePluginWorks() {
    // The app started while a session ran. Its next event may be a request.
    let bench = TokenBench(wiring: .notWired)
    let model = model(Health(found: [.claudeCode: .wired], reporters: [.claudeCode]), tokens: bench.tap)
    model.refresh()
    model.ingest(from: .claudeCode, HookEvent(
        hookEventName: "PostModelRequest", sessionID: "s", cwd: nil,
        usage: RequestUsage(id: nil, model: "m", source: "main", counts: [.input: 10])))
    #expect(model.agentRows(folder: folder, home: "/Users/x")[0].mark == .connected)
}

@MainActor
@Test func whoeverUsesAnotherAgentIsNotWarnedAboutClaudeCode() {
    // Nobody chose, and coffee-bar assumes Claude Code until it sees another one at work.
    let codex = model(Health(found: [.codex: .wired]))
    codex.refresh()
    #expect(codex.hookAdvisory == nil)
    #expect(!codex.advises(.claudeCode) && codex.advises(.codex))
    // A file with hooks of somebody else says nothing about that.
    let neither = model(Health(found: [.codex: .missing(["Stop"])]))
    neither.refresh()
    #expect(neither.advises(.claudeCode))
    let nobody = model(Health())
    nobody.refresh()
    #expect(nobody.advises(.claudeCode))
}
