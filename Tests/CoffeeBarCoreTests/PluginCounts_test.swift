// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import JavaScriptCore
import Testing
@testable import CoffeeBarCore

// How the two plugins report what a request to a model cost.

private let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func object(_ path: String) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: repository.appending(path: path)))
        as? [String: Any], "\(path)")
}

private func source(_ path: String) throws -> String {
    try String(contentsOf: repository.appending(path: path), encoding: .utf8)
}

// MARK: - Claude Code

/// The mod, run for one request in an engine of its own. The answer of the model
/// and the tools of Claude Code are stand-ins that write down what is read of them.
private struct ModRun {
    /// What the mod started, as `[argv, stdin, timeoutMs]`.
    var started: [[Any]] = []
    /// What the mod read of the event and of the answer.
    var read: [String] = []
    /// What happened, in order.
    var log: [String] = []
    var error: String?

    init(usage: String? = "ofTheFixture", agent: String = "undefined", run: String = "", hookEnv: String = "",
         root: String = "'/a b/plugin'") throws {
        let context = try #require(JSContext())
        var thrown: String?
        context.exceptionHandler = { _, value in thrown = value?.toString() }
        let mod = try source("plugin/hooks/register.js")
        #expect(mod.contains("export function register(on) {"))
        context.evaluateScript(mod.replacing("export function", with: "function"))
        context.evaluateScript("""
            const started = [], read = [], log = []
            const watched = (name, value) => new Proxy(value, {
              get: (target, key) => { read.push(name + '.' + String(key)); return target[key] } })
            const ofTheFixture = { model: 'claude-opus-5-6', input_tokens: 2, output_tokens: 4,
              cache_read_input_tokens: 12487, cache_creation_input_tokens: 7096 }
            const $ = {
              process: {
                hookEnv: async () => { \(hookEnv); return { CLAUDE_PLUGIN_ROOT: \(root), CLAUDE_PID: '7' } },
                run: async (argv, init) => {
                  started.push([argv, init.stdin, init.timeoutMs]); \(run); await null; log.push('handed over')
                  return { exitCode: 0, stdout: '', stderr: '' } } },
              session: { id: async () => '11111111-2222-3333-4444-555555555555',
                         root: async () => '/private/tmp/claude/fixtures/tap-demo' } }
            const answer = watched('answer', { answer: 'the reply', toolUses: [], usage: \(usage ?? "null") })
            async function* next(event) { log.push(event === step ? 'asked' : 'asked something else')
              yield 'a piece'; yield 'another'; return answer }
            const step = watched('step', { turnId: 't', index: 0, model: 'opus', messageCount: 3, agentId: \(agent) })
            const hooks = {}
            register((name, hook) => { hooks[name] = hook })
            log.push(Object.keys(hooks).join())
            ;(async () => {
              const pieces = hooks['turn.step']($, step, next)
              for (;;) {
                const { value, done } = await pieces.next()
                log.push(done ? (value === answer ? 'the answer' : 'another answer') : value)
                if (done) break
              }
            })().catch(error => log.push('threw ' + error))
            """)
        error = thrown
        started = try #require(context.evaluateScript("started")?.toArray() as? [[Any]])
        read = try #require(context.evaluateScript("read")?.toArray() as? [String])
        log = try #require(context.evaluateScript("log")?.toArray() as? [String])
    }
}

@Test func theModHandsOverWhatOneRequestCost() throws {
    let run = try ModRun()
    #expect(run.error == nil)
    // Before the answer goes on: a run that prints and ends would lose the last one.
    #expect(run.log == ["turn.step", "asked", "a piece", "another", "handed over", "the answer"])
    let call = try #require(run.started.first)
    #expect(run.started.count == 1)
    #expect(call[0] as? [String] == ["/a b/plugin/scripts/coffeebar", "hook", "--tool=claude-code"])
    // It stands between two requests, so what hangs may cost little.
    #expect(call[2] as? Int == 1500)
    let sent = Data(try #require(call[1] as? String).utf8)
    #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary
            == object("Tests/Fixtures/model-requests/claude-code.json") as NSDictionary)
    let event = try JSONDecoder().decode(HookEvent.self, from: sent)
    #expect(event.usage == RequestUsage(id: nil, model: "claude-opus-5-6", source: "main",
                                        counts: [.input: 2, .output: 4, .cacheRead: 12487, .cacheWrite: 7096]))
}

@Test func aRequestOfASubagentIsOneOfASubagent() throws {
    let run = try ModRun(agent: "'a1b2'")
    let sent = Data(try #require(run.started.first?[1] as? String).utf8)
    #expect(try JSONDecoder().decode(HookEvent.self, from: sent).usage?.source == "subagent")
}

@Test func theModReadsTheCostAndNothingElse() throws {
    // `answer.answer` is the reply, and `answer.toolUses` the commands.
    // `then` is the engine's own question to whatever an async function returns.
    let run = try ModRun()
    #expect(Set(run.read) == ["step.agentId", "answer.usage", "answer.then"])
}

@Test(arguments: [
    (usage: "null", run: "", hookEnv: "", started: 0),
    (usage: "ofTheFixture", run: "throw new Error('no such file')", hookEnv: "", started: 1),
    (usage: "ofTheFixture", run: "", hookEnv: "throw new Error('no folder')", started: 0),
])
func whatGoesWrongInTheModChangesNothingForTheAgent(
    usage: String, run: String, hookEnv: String, started: Int
) throws {
    let result = try ModRun(usage: usage, run: run, hookEnv: hookEnv)
    #expect(result.error == nil)
    #expect(result.log == ["turn.step", "asked", "a piece", "another", "the answer"])
    #expect(result.started.count == started)
}

/// Named bug this catches: `undefined/scripts/coffeebar`, looked for in the folder the
/// session works in, where anybody may have put one.
@Test(arguments: ["undefined", "null", "''"])
func withoutItsOwnFolderTheModStartsNothing(root: String) throws {
    let result = try ModRun(root: root)
    #expect(result.error == nil && result.started.isEmpty)
    #expect(result.log == ["turn.step", "asked", "a piece", "another", "the answer"])
}

/// The tests above run the mod and see what they thought of. This one sees every
/// change: it is code that Claude Code loads into itself, and handed the reply too, so
/// whoever changes it reads it here once more, and what SECURITY.md says about it.
@Test func theModIsThisTextAndNoOther() throws {
    #expect(try source("plugin/hooks/register.js") == """
        // Copyright 2026 Carlos Eduardo Arango Gutierrez
        // SPDX-License-Identifier: Apache-2.0

        // Tells coffee-bar what each request to the model cost: the model and four counts.
        // It reads no message and no reply, and changes nothing of either.
        export function register(on) {
          on('turn.step', async function* ($, step, next) {
            const answer = yield* next(step)
            try {
              await handOver($, step.agentId, answer.usage)
            } catch {
              // A count is no reason to disturb the agent.
            }
            return answer
          })
        }

        async function handOver($, agent, usage) {
          if (!usage) return
          const { CLAUDE_PLUGIN_ROOT: plugin } = await $.process.hookEnv()
          if (!plugin) return
          const event = {
            hook_event_name: 'PostModelRequest',
            session_id: await $.session.id(),
            cwd: await $.session.root(),
            agent_id: agent ?? null,
            model: usage.model,
            usage: {
              input_tokens: usage.input_tokens,
              output_tokens: usage.output_tokens,
              cache_read_input_tokens: usage.cache_read_input_tokens,
              cache_creation_input_tokens: usage.cache_creation_input_tokens,
            },
          }
          await $.process.run([`${plugin}/scripts/coffeebar`, 'hook', '--tool=claude-code'],
            { stdin: JSON.stringify(event), timeoutMs: 1500 })
        }

        """)
}

@Test func theModCanBeReadInAMinute() throws {
    // It runs inside Claude Code, with everything that the user may do. Whoever
    // installs it must be able to see at once that it does this and nothing more.
    let hooks = try object("plugin/hooks/hooks.json")
    #expect(hooks["modules"] as? [String] == ["./register.js"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: repository.appending(path: "plugin/hooks").path)
        .filter { $0 != ".DS_Store" }.sorted() == ["codex.json", "hooks.json", "register.js"])
    let mod = try source("plugin/hooks/register.js")
    #expect(mod.split(separator: "\n", omittingEmptySubsequences: false).count <= 40)
    #expect(!mod.contains("import"))
    let calls = try mod.matches(of: Regex(#"\$\.[A-Za-z.]+"#)).map { String(mod[$0.range]) }
    #expect(calls.sorted() == ["$.process.hookEnv", "$.process.run", "$.session.id", "$.session.root"])
}

// MARK: - A cost in another shape

private func event(_ usage: String, name: String = "PostModelRequest") throws -> HookEvent {
    try JSONDecoder().decode(HookEvent.self, from: Data(#"{"hook_event_name": "\#(name)", "session_id": "s"\#(usage)}"#.utf8))
}

/// Named bug this catches: a release of an agent that names its counts differently, and
/// a row that says "No count" for ever, as if nobody had worked.
@Test(arguments: [
    #"token_usage": "12 tokens""#,
    #"token_usage": [1, 2]"#,
    #"usage": {"tokens_in": 5, "tokens_out": 2}"#,
    #"usage": {"input_tokens": -5, "output_tokens": 0}"#,
])
func aCostThatCannotBeReadIsNotTakenForNone(usage: String) throws {
    let read = try event(#", ""# + usage)
    #expect(read.usage == nil && read.usageIsMisread, "\(usage)")
}

@Test func whatCanBeReadOfACostIsStillCounted() throws {
    let read = try event(#", "usage": {"input_tokens": 5, "output_tokens": "two", "cache_read_input_tokens": 7}"#)
    #expect(read.usage?.counts == [.input: 5, .cacheRead: 7] && read.usageIsMisread)
    let cache = try event(#", "token_usage": {"input_tokens": 5, "output_tokens": 2, "cached_input_tokens": 1.5}"#)
    #expect(cache.usage?.counts == [.input: 5, .output: 2] && cache.usageIsMisread)
}

@Test(arguments: [
    "", #", "usage": null"#, #", "token_usage": null"#, #", "usage": {"input_tokens": 0, "output_tokens": 0}"#,
])
func aRequestThatCostNothingIsNoFault(usage: String) throws {
    let read = try event(usage)
    #expect(read.usage == nil && !read.usageIsMisread, "\(usage)")
}

@Test func theCacheMayBeLeftOut() throws {
    let read = try event(#", "usage": {"input_tokens": 5, "output_tokens": 2, "cache_read_input_tokens": null}"#)
    #expect(read.usage?.counts == [.input: 5, .output: 2] && !read.usageIsMisread)
    // Another event may use the word for something else.
    #expect(try !event(#", "usage": "high""#, name: "Stop").usageIsMisread)
}

// MARK: - Codex

private let codexEvents = ["PostModelRequest", "PostToolUse", "PreToolUse", "SessionStart", "Stop", "UserPromptSubmit"]

@Test func theCodexPluginWiresTheEventsThatTheSnippetWires() throws {
    let hooks = try #require(try object("plugin/hooks/codex.json")["hooks"] as? [String: [[String: Any]]])
    #expect(hooks.keys.sorted() == codexEvents)
    #expect(try Set(hooks.keys) == Set(#require(HookHealth.requiredEvents(for: .codex))
                                       + HookHealth.advisedEvents(for: .codex)))
    for (event, groups) in hooks {
        let group = try #require(groups.first, "\(event)")
        #expect(groups.count == 1, "\(event)")
        #expect(group["matcher"] as? String == (event.hasSuffix("ToolUse") ? "*" : nil), "\(event)")
        let handlers = try #require(group["hooks"] as? [[String: Any]], "\(event)")
        #expect(handlers.count == 1, "\(event)")
        // One string for a shell. The folder of the plugin can have a space.
        #expect(handlers.first as NSDictionary? == [
            "type": "command", "command": #""${PLUGIN_ROOT}/scripts/coffeebar" hook --tool=codex"#, "timeout": 5,
        ], "\(event)")
    }
}

@Test func codexGetsThePluginOfTheSameFolder() throws {
    let codex = try object("plugin/.codex-plugin/plugin.json")
    let claude = try object("plugin/.claude-plugin/plugin.json")
    for key in ["name", "version", "homepage", "repository", "license"] {
        #expect(codex[key] as? String == claude[key] as? String && codex[key] != nil, "\(key)")
    }
    #expect(codex["hooks"] as? String == "./hooks/codex.json")
    #expect(codex["mcpServers"] as? String == "./codex-mcp.json")
    #expect(codex["skills"] as? String == "./skills/")
    // Codex 0.180.0 puts no variable into this file, and starts nothing for one.
    // A relative path works, and only with `cwd`.
    #expect(try object("plugin/codex-mcp.json") as NSDictionary == ["mcpServers": ["coffee-bar": [
        "command": "./scripts/coffeebar", "args": ["mcp"], "cwd": ".",
    ]]])
}
