// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import CoffeeBarPower
import Foundation
import Testing
@testable import CoffeeBarUI

// What "Your agents" says about each tool, and the one thing it offers to do.

private let command = "one command"

private func row(_ tool: AgentTool, _ plugin: AgentSetUp.Plugin = .none, own: AgentSetUp.OwnHooks = .none,
                 heard: Bool = false, count: AgentState.Count = .notReported, hasCounts: Bool = false,
                 command: String? = command) -> AgentRow {
    AgentRow(tool, AgentState(setUp: AgentSetUp(plugin: plugin, ownHooks: own), isHeard: heard, count: count,
                              hasCounts: hasCounts, command: command))
}

@Test func anAgentThatIsNotSetUpGetsOneCommand() {
    #expect(row(.claudeCode) == AgentRow(
        tool: .claudeCode, mark: .off, line: "Run this in a terminal and start a new session.", action: .run(command)))
    #expect(row(.codex) == AgentRow(
        tool: .codex, mark: .off,
        line: "Run this in a terminal and start a new session. Type /hooks there, and trust those of coffee-bar.",
        action: .run(command)))
    // Cursor has no plugin, and nothing that counts.
    #expect(row(.cursor, command: nil) == AgentRow(
        tool: .cursor, mark: .off, line: """
            Copy the hooks into ~/.cursor/hooks.json, or merge them into the file that is there. \
            Cursor does not report its tokens on this Mac.
            """,
        action: .copyHooks))
}

@Test func aPluginThatIsSwitchedOffIsSwitchedOnAgain() {
    #expect(row(.claudeCode, .off) == AgentRow(
        tool: .claudeCode, mark: .off,
        line: "The plugin is installed and switched off. Run this in a terminal and start a new session.",
        action: .run("claude plugin enable coffee-bar@coffee-bar")))
    // It would not find this app.
    #expect(row(.claudeCode, .off, command: nil).line.hasPrefix("Move CoffeeBar.app to Applications"))
}

@Test func aFileThatCannotBeReadIsNotTakenForOneThatIsNotThere() {
    for (tool, file) in [(AgentTool.claudeCode, "~/.claude/settings.json"), (.codex, "~/.codex/hooks.json"),
                         (.cursor, "~/.cursor/hooks.json")] {
        for heard in [true, false] {
            #expect(AgentRow(tool, AgentState(setUp: AgentSetUp(isBroken: true), isHeard: heard, command: command))
                    == AgentRow(tool: tool, mark: .problem, line: """
                        \(file) could not be read, so coffee-bar cannot tell how it stands with this agent. \
                        Check that it is valid JSON.
                        """, action: nil))
        }
    }
}

@Test func anAppThatThePluginWouldNotFindIsMovedFirst() {
    for tool in [AgentTool.claudeCode, .codex] {
        #expect(row(tool, command: nil) == AgentRow(
            tool: tool, mark: .off,
            line: "Move CoffeeBar.app to Applications, where the plugin looks for it. Then one command connects this agent.",
            action: nil))
        #expect(row(tool, .stranded, command: nil) == AgentRow(
            tool: tool, mark: .problem,
            line: "The plugin is installed and does not find coffee-bar. Move CoffeeBar.app to Applications.",
            action: nil))
        // The pasted hooks go on, and only the tokens are lost.
        #expect(row(tool, .stranded, own: .all, heard: true, command: nil) == AgentRow(
            tool: tool, mark: .connected,
            line: "Connected, but its tokens are not counted. For that, move CoffeeBar.app to Applications first.",
            action: nil))
    }
}

@Test func aNewSetUpWaitsForItsFirstSession() {
    #expect(row(.claudeCode, .on, count: .none(since: .launch)) == AgentRow(
        tool: .claudeCode, mark: .waiting,
        line: "Set up, and waiting for a session. One that was open before does not report, so start a new one.",
        action: nil))
    // Whether it is switched on is in a file that this app does not open.
    #expect(row(.codex, .on, count: .none(since: .setUp)) == AgentRow(
        tool: .codex, mark: .waiting, line: """
            Set up, and waiting for a session. Start a new one, type /hooks, and trust those of coffee-bar. \
            If this stays, type /plugins and check that coffee-bar is on.
            """, action: nil))
    #expect(row(.codex, own: .all, count: .none(since: .launch)).line
            == "Set up, and waiting for a session. Start a new one, type /hooks, and trust those of coffee-bar.")
    #expect(row(.cursor, own: .all) == AgentRow(
        tool: .cursor, mark: .waiting, line: "Set up, and waiting for a session.", action: nil))
    #expect(row(.claudeCode, .on, count: .off).line.hasSuffix(" start a new one. Counting tokens is switched off."))
}

@Test func aConnectedAgentSaysWhenItWasCounted() {
    #expect(row(.codex, .on, heard: true, count: .last("at 15:12")) == AgentRow(
        tool: .codex, mark: .connected, line: "Connected. The last count came at 15:12.", action: .details))
    #expect(row(.codex, .on, heard: true, count: .off) == AgentRow(
        tool: .codex, mark: .connected, line: "Connected. Counting tokens is switched off.", action: nil))
    #expect(row(.cursor, own: .all, heard: true) == AgentRow(
        tool: .cursor, mark: .connected, line: "Connected. Cursor does not report its tokens on this Mac.", action: nil))
    // Hooks in the settings of one project: the file of the user has none, and events come.
    #expect(row(.claudeCode, heard: true, count: .last("at 15:12")).mark == .connected)
    #expect(row(.claudeCode, heard: true).line == """
        Connected, but its tokens are not counted. Run this in a terminal and start a new session.
        """)
}

/// Named bug this catches: "No tokens counted yet", said after every restart beside
/// the total of the day.
@Test func aRestartIsNotTakenForACountThatNeverCame() {
    #expect(row(.codex, .on, heard: true, count: .none(since: .launch)) == AgentRow(
        tool: .codex, mark: .connected, line: "Connected. No count since coffee-bar started.", action: nil))
    #expect(row(.codex, .on, heard: true, count: .none(since: .launch), hasCounts: true).action == .details)
    #expect(row(.codex, .on, heard: true, count: .none(since: .setUp)).line
            == "Connected. No count since its set-up changed.")
}

@Test func aTurnWithoutACountSaysWhatToUpdate() {
    #expect(row(.claudeCode, .on, heard: true, count: .missedATurn) == AgentRow(
        tool: .claudeCode, mark: .connected, line: """
            Connected, but a turn ended without a count. Run this in a terminal and start a new session. \
            If that does not help, update Claude Code.
            """, action: .run("claude plugin update coffee-bar@coffee-bar")))
    #expect(row(.codex, .on, own: .all, heard: true, count: .missedATurn) == AgentRow(
        tool: .codex, mark: .connected, line: """
            Connected, but a turn ended without a count. Run this in a terminal and start a new session. \
            Type /hooks there, and trust those of coffee-bar. Then take the pasted hooks out of ~/.codex/hooks.json. \
            If that does not help, update Codex.
            """, action: .run("codex plugin marketplace upgrade")))
    #expect(row(.codex, own: .all, heard: true, count: .missedATurn) == AgentRow(
        tool: .codex, mark: .connected, line: """
            Connected, but a turn ended without a count. \
            Update Codex, and copy its hooks again, under Set up by hand.
            """, action: nil))
}

@Test func hooksThatWerePastedCountNoTokensAndTheRowSaysWhatDoes() {
    for (heard, start, mark) in [(true, "Connected", AgentRow.Mark.connected), (false, "Set up", .waiting)] {
        #expect(row(.claudeCode, own: .all, heard: heard) == AgentRow(
            tool: .claudeCode, mark: mark, line: """
                \(start), but its tokens are not counted. Run this in a terminal and start a new session. \
                Then take the pasted hooks out of ~/.claude/settings.json.
                """, action: .run(command)))
        // Codex runs no hook that was not trusted, so that comes before the old ones go.
        #expect(row(.codex, own: .all, heard: heard) == AgentRow(
            tool: .codex, mark: mark, line: """
                \(start), but its tokens are not counted. Run this in a terminal and start a new session. \
                Type /hooks there, and trust those of coffee-bar. Then take the pasted hooks out of ~/.codex/hooks.json.
                """, action: .run(command)))
    }
    #expect(row(.codex, own: .all, heard: true, command: nil) == AgentRow(
        tool: .codex, mark: .connected,
        line: "Connected, but its tokens are not counted. For that, move CoffeeBar.app to Applications first.",
        action: nil))
}

/// Named bug this catches: the second half of a two-step instruction that goes away
/// with the first.
@Test func aPluginBesidePastedHooksSaysToTakeThoseOut() {
    for own in [AgentSetUp.OwnHooks.some, .all] {
        #expect(row(.claudeCode, .on, own: own, heard: true, count: .last("at 15:12")) == AgentRow(
            tool: .claudeCode, mark: .connected, line: """
                Connected. The last count came at 15:12. The plugin brings the hooks too, so take the pasted ones out \
                of ~/.claude/settings.json.
                """, action: .details))
        #expect(row(.codex, .on, own: own, heard: true, count: .none(since: .setUp)).line == """
            Connected. No count since its set-up changed. The plugin brings the hooks too: type /hooks and trust \
            those of coffee-bar, then take the pasted ones out of ~/.codex/hooks.json.
            """)
        #expect(row(.codex, .on, own: own, count: .none(since: .setUp)).line == """
            Set up, and waiting for a session. Start a new one, type /hooks, and trust those of coffee-bar. \
            Then take the pasted hooks out of ~/.codex/hooks.json. \
            If this stays, type /plugins and check that coffee-bar is on.
            """)
    }
}

@Test func hooksThatAreNotCompleteAreAProblemEvenWhileEventsCome() {
    #expect(row(.claudeCode, own: .some, heard: true) == AgentRow(
        tool: .claudeCode, mark: .problem, line: """
            Some of the hooks are missing. Run this in a terminal and start a new session. \
            Then take the pasted hooks out of ~/.claude/settings.json.
            """, action: .run(command)))
    #expect(row(.codex, own: .some) == AgentRow(
        tool: .codex, mark: .problem, line: """
            Some of the hooks are missing. Run this in a terminal and start a new session. Type /hooks there, and \
            trust those of coffee-bar. Then take the pasted hooks out of ~/.codex/hooks.json.
            """, action: .run(command)))
    #expect(row(.codex, own: .some, command: nil) == AgentRow(
        tool: .codex, mark: .problem, line: "Some of the hooks are missing. Copy them again, under Set up by hand.",
        action: nil))
    #expect(row(.cursor, own: .some, command: nil) == AgentRow(
        tool: .cursor, mark: .problem, line: "Some of the hooks are missing. Copy them again into ~/.cursor/hooks.json.",
        action: .copyHooks))
}

@Test func everyMarkIsSaidAndNotOnlyDrawn() {
    let marks: [AgentRow.Mark] = [.connected, .waiting, .off, .problem]
    #expect(marks.map(\.spoken) == ["Connected", "Waiting", "Not connected", "Needs attention"])
    #expect(Set(marks.map(\.symbol)).count == 4)
    #expect(row(.codex, .on).spokenName == "Codex, Waiting")
}

@Test func aButtonThatIsReadAloudNamesItsAgent() throws {
    func said(_ row: AgentRow, copied: Bool = false) throws -> [String] {
        let title = try #require(row.buttonTitle(isCopied: copied))
        return [title.shown, title.spoken]
    }
    #expect(try said(row(.claudeCode)) == ["Copy command", "Copy the command for Claude Code"])
    #expect(try said(row(.codex), copied: true) == ["Copied", "Copied the command for Codex"])
    #expect(try said(row(.cursor)) == ["Copy hooks", "Copy the hooks for Cursor"])
    #expect(try said(row(.cursor), copied: true) == ["Copied", "Copied the hooks for Cursor"])
    // Nothing was copied here, whatever was before.
    #expect(try said(row(.codex, .on, heard: true, count: .last("")), copied: true)
            == ["Details…", "Details of the tokens of Codex"])
    #expect(row(.codex, .on, count: .off).buttonTitle(isCopied: true) == nil)
}

// MARK: - From the model

private final class Health: HookHealthProviding, @unchecked Sendable {
    var found: [AgentTool: HookHealthStatus]
    var setUp: [AgentTool: AgentSetUp]
    init(found: [AgentTool: HookHealthStatus] = [:], setUp: [AgentTool: AgentSetUp] = [:]) {
        (self.found, self.setUp) = (found, setUp)
    }
    func status() -> HookHealthStatus { found[.claudeCode] ?? .unreadable }
    func statuses(advising selected: Set<AgentTool>) -> [AgentTool: HookHealthStatus] {
        found.merging(selected.map { ($0, .unreadable) }) { here, _ in here }
    }
    func reportsInterrupts() -> Bool? { true }
    func setUps() -> [AgentTool: AgentSetUp] { setUp }
}

private let plugin = AgentSetUp(plugin: .on, reportsTokens: true)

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
private func rows(_ model: ServingModel, _ bench: TokenBench, folder: String = folder) -> [AgentRow] {
    model.agentRows(folder: folder, home: "/Users/x", now: bench.now, zone: gmt)
}

private func event(_ name: String, session: String = "s", source: String? = nil) -> HookEvent {
    HookEvent(hookEventName: name, sessionID: session, source: source)
}

private func request() -> HookEvent {
    HookEvent(hookEventName: "PostModelRequest", sessionID: "s",
              usage: RequestUsage(id: nil, model: "m", source: "main", counts: [.input: 10]))
}

@MainActor
@Test func theModelFillsTheRows() throws {
    let bench = TokenBench(wiring: .notWired)
    let model = model(Health(setUp: [.codex: plugin]), tokens: bench.tap)
    model.refresh()
    #expect(rows(model, bench).map(\.mark) == [.off, .waiting, .off])

    model.ingest(from: .codex, event("SessionStart"))
    let all = rows(model, bench)
    #expect(all.map(\.tool) == [.claudeCode, .codex, .cursor])
    #expect(all[0].action == .run("claude plugin install coffee-bar --marketplace ArangoGutierrez/coffee-bar"))
    #expect(all[1].line == "Connected. No count since coffee-bar started.")
    #expect(all[2].action == .copyHooks)

    model.ingest(from: .codex, request())
    let counted = rows(model, bench)[1]
    #expect(counted.mark == .connected && counted.action == .details)
    #expect(counted.line.hasPrefix("Connected. The last count came at 12:00"))

    bench.tap.setOn(false)
    #expect(rows(model, bench)[1].line == "Connected. Counting tokens is switched off.")
}

@MainActor
@Test func aRestartOffersWhatWasCountedBefore() {
    let before = TokenBench(wiring: .notWired)
    before.tap.hear(request(), from: .codex)
    before.tick()
    let bench = TokenBench(wiring: .notWired) { $0.file = before.store.file }
    let model = model(Health(setUp: [.codex: plugin]), tokens: bench.tap)
    model.refresh()
    model.ingest(from: .codex, event("SessionStart"))
    #expect(rows(model, bench)[1].line == "Connected. No count since coffee-bar started.")
    #expect(rows(model, bench)[1].action == .details)
}

@MainActor
@Test func aRequestAloneShowsThatThePluginWorks() {
    // The app started while a session ran. Its next event may be a request.
    let bench = TokenBench(wiring: .notWired)
    let model = model(Health(setUp: [.claudeCode: plugin]), tokens: bench.tap)
    model.refresh()
    model.ingest(from: .claudeCode, request())
    #expect(rows(model, bench)[0].mark == .connected)
}

/// Named bug this catches: a tick beside an agent that reports nothing. Codex runs no
/// hook of a plugin that was not trusted, and what came before came from hooks that
/// are gone.
@MainActor
@Test func theWayFromPastedHooksToThePluginOfCodexEndsWithATickOnlyWhenItWorks() {
    let bench = TokenBench(wiring: .notWired), health = Health(setUp: [.codex: AgentSetUp(ownHooks: .all)])
    let model = model(health, tokens: bench.tap)
    model.refresh()
    model.ingest(from: .codex, event("PreToolUse"))
    #expect(rows(model, bench)[1].line.hasPrefix("Connected, but its tokens are not counted. "))

    // The command ran, and the session of before goes on with the hooks it has.
    health.setUp[.codex] = AgentSetUp(plugin: .on, ownHooks: .all, reportsTokens: true)
    model.refresh()
    model.ingest(from: .codex, event("PreToolUse"))
    #expect(rows(model, bench)[1].mark == .waiting)
    #expect(rows(model, bench)[1].line.contains(
        "trust those of coffee-bar. Then take the pasted hooks out of ~/.codex/hooks.json."))
    // A new one reports through the pasted hooks, trusted or not.
    model.ingest(from: .codex, event("SessionStart", session: "new", source: "startup"))
    #expect(rows(model, bench)[1].mark == .connected)

    health.setUp[.codex] = plugin
    model.refresh()
    for old in [event("PreToolUse", session: "new"), event("SessionStart", session: "new", source: "clear"),
                event("SessionStart", session: "new", source: "compact"), request()] {
        model.ingest(from: .codex, old)
        #expect(rows(model, bench)[1] == AgentRow(
            tool: .codex, mark: .waiting, line: """
                Set up, and waiting for a session. Start a new one, type /hooks, and trust those of coffee-bar. \
                If this stays, type /plugins and check that coffee-bar is on.
                """, action: nil), "\(old.hookEventName) \(old.source ?? "")")
    }
    model.ingest(from: .codex, event("SessionStart", session: "third", source: "startup"))
    #expect(rows(model, bench)[1].mark == .connected)
}

@MainActor
@Test(arguments: [AgentSetUp(), AgentSetUp(plugin: .off), AgentSetUp(plugin: .stranded), AgentSetUp(ownHooks: .some)])
func aSetUpThatGoesAwayTakesItsTickAlong(next: AgentSetUp) {
    let bench = TokenBench(wiring: .notWired), health = Health(setUp: [.claudeCode: plugin])
    let model = model(health, tokens: bench.tap)
    model.refresh()
    model.ingest(from: .claudeCode, request())
    #expect(rows(model, bench)[0].mark == .connected)
    health.setUp[.claudeCode] = next
    model.refresh()
    #expect(rows(model, bench)[0].mark != .connected, "\(next)")
    #expect(!rows(model, bench)[0].line.contains("Connected"), "\(next)")
}

/// Named bug this catches: a time beside the tick that belongs to a plugin which is gone.
@MainActor
@Test func theLastCountGoesWithTheSetUpItCameThrough() {
    let bench = TokenBench(wiring: .notWired), health = Health(setUp: [.claudeCode: plugin])
    let model = model(health, tokens: bench.tap)
    model.refresh()
    model.ingest(from: .claudeCode, request())
    #expect(rows(model, bench)[0].line.hasPrefix("Connected. The last count came at 12:00"))
    for next in [AgentSetUp(), plugin] {
        health.setUp[.claudeCode] = next
        model.refresh()
    }
    model.ingest(from: .claudeCode, event("SessionStart", session: "new", source: "startup"))
    #expect(rows(model, bench)[0].line == "Connected. No count since its set-up changed.")
}

@MainActor
@Test func aSessionThatStartsRightAfterTheCommandIsNotForgotten() {
    // The files are read every 30 seconds, and a session starts in two.
    let bench = TokenBench(wiring: .notWired), health = Health(setUp: [.claudeCode: AgentSetUp(ownHooks: .all)])
    let model = model(health, tokens: bench.tap)
    model.refresh()
    model.ingest(from: .claudeCode, event("PreToolUse"))
    health.setUp[.claudeCode] = plugin
    model.ingest(from: .claudeCode, event("SessionStart", session: "new", source: "startup"))
    model.ingest(from: .claudeCode, request())
    model.refresh()
    #expect(rows(model, bench)[0].line.hasPrefix("Connected. The last count came at 12:00"))
}

@MainActor
@Test func anAgentWithoutAnyFileStaysConnected() {
    // Its hooks are in the settings of one project, where this app does not look.
    let bench = TokenBench(wiring: .notWired), health = Health(setUp: [.claudeCode: AgentSetUp()])
    let model = model(health, tokens: bench.tap)
    model.refresh()
    model.ingest(from: .claudeCode, event("PreToolUse"))
    // Another tool is set up meanwhile, and the user says which ones they run.
    health.setUp[.codex] = plugin
    model.setAdvises(true, for: .cursor)
    model.refresh()
    #expect(rows(model, bench).map(\.mark) == [.connected, .waiting, .off])
}

/// Named bug this catches: the hooks for Cursor were pasted while coffee-bar ran, and its row
/// waited for a session until the app was restarted. Cursor spells its events in another way.
@MainActor
@Test func aNewSessionOfCursorConnectsTheHooksThatWereJustPasted() throws {
    let bench = TokenBench(wiring: .notWired), health = Health(setUp: [.cursor: AgentSetUp()])
    let model = model(health, tokens: bench.tap)
    model.refresh()
    health.setUp[.cursor] = AgentSetUp(ownHooks: .all)
    model.refresh()
    model.ingest(from: .cursor, HookEvent(hookEventName: "beforeShellExecution", sessionID: "c1"))
    #expect(rows(model, bench)[2].mark == .waiting, "that one may have started with the hooks of before")
    model.ingest(from: .cursor, HookEvent(hookEventName: "sessionStart", sessionID: "c2"))
    #expect(rows(model, bench)[2].mark == .connected)
}

@MainActor
@Test func aHalfWrittenFileForgetsNothing() {
    let bench = TokenBench(wiring: .notWired), health = Health(setUp: [.claudeCode: plugin])
    let model = model(health, tokens: bench.tap)
    model.refresh()
    model.ingest(from: .claudeCode, request())
    health.setUp[.claudeCode] = AgentSetUp(isBroken: true)
    model.refresh()
    #expect(rows(model, bench)[0].mark == .problem)
    #expect(bench.tap.isCounted(.claudeCode))
    health.setUp[.claudeCode] = plugin
    model.refresh()
    #expect(rows(model, bench)[0].line.hasPrefix("Connected. The last count came at 12:00"))
}

/// Named bug this catches: every user of Homebrew without a command, because the path
/// of the version is not where the plugin looks.
@MainActor
@Test func theCommandIsThereForEveryWayTheAppIsInstalled() {
    let bench = TokenBench(wiring: .notWired), model = model(Health(), tokens: bench.tap)
    model.refresh()
    func action(_ folder: String) -> AgentRow.Action? { rows(model, bench, folder: folder)[0].action }
    let install = AgentRow.Action.run("claude plugin install coffee-bar --marketplace ArangoGutierrez/coffee-bar")
    #expect(action("/opt/homebrew/Cellar/coffee-bar/0.4.0/CoffeeBar.app/Contents/MacOS") == install)
    #expect(action("/usr/local/Cellar/coffee-bar/0.4.0_1/CoffeeBar.app/Contents/MacOS") == install)
    #expect(action("/Users/x/Applications/CoffeeBar.app/Contents/MacOS") == install)
    // macOS runs a download that was never moved from a path that it made up.
    #expect(action("/private/var/folders/ab/T/AppTranslocation/1-2/d/CoffeeBar.app/Contents/MacOS") == nil)
    #expect(action("/Users/x/Downloads/CoffeeBar.app/Contents/MacOS") == nil)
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
