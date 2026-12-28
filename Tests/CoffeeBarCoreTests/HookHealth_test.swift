// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarCore

// Design §6 is explicit: read a fixture from disk, do not assert against a
// hand-built string that duplicates the parser's own logic.
//
// Every expectation below is a LITERAL — `.wired`, `.missing(["Stop"])` — never
// a value the parser produced. The fixture is only the INPUT.

private var fixtureDirectory: URL {
    URL(fileURLWithPath: #filePath)     // …/Tests/CoffeeBarCoreTests/HookHealth_test.swift
        .deletingLastPathComponent()    // …/Tests/CoffeeBarCoreTests
        .deletingLastPathComponent()    // …/Tests
        .appending(path: "Fixtures/claude-settings")
}

private func settings(_ name: String) throws -> Data {
    try Data(contentsOf: fixtureDirectory.appending(path: name))
}

@Test func theSettingsFixturesAreOnDiskWhereTheseChecksLookForThem() throws {
    // A missing fixture directory would make every `settings(...)` call throw,
    // and a thrown error is not the same failure as a wrong verdict. This names
    // the five files as a literal so a rename cannot quietly shrink the set the
    // checks below exercise.
    let found = try FileManager.default
        .contentsOfDirectory(atPath: fixtureDirectory.path)
        .filter { $0.hasSuffix(".json") }
        .sorted()

    #expect(found == ["malformed.json", "missing-stop.json", "missing-two.json",
                      "no-hooks.json", "wired.json"],
            "the settings fixtures at \(fixtureDirectory.path) changed")
}

@Test func aFullyWiredSettingsFileReportsWired() throws {
    #expect(try HookHealth.status(ofSettings: settings("wired.json")) == .wired)
}

@Test func aMissingEventIsNamed() throws {
    // The user has to know WHICH entry to paste back. "Ingest is broken" sends
    // them to re-paste all of them and risk clobbering the ones that work.
    #expect(try HookHealth.status(ofSettings: settings("missing-stop.json"))
            == .missing(["Stop"]))
}

@Test func twoMissingEventsAreNamedInASortedOrder() throws {
    // The panel prints this list. An order that follows the settings file's own
    // key order would reshuffle the line every time the user edited an
    // unrelated hook, so the order is fixed here as a literal.
    #expect(try HookHealth.status(ofSettings: settings("missing-two.json"))
            == .missing(["PermissionDenied", "Stop"]))
}

@Test func aSettingsFileWithNoHooksNamesEveryRequiredEvent() throws {
    #expect(try HookHealth.status(ofSettings: settings("no-hooks.json"))
            == .missing(["Notification", "PermissionDenied", "PostToolUse",
                         "PostToolUseFailure", "PreToolUse", "SessionEnd",
                         "SessionStart", "Stop", "StopFailure", "UserPromptSubmit"]))
}

@Test func aMalformedSettingsFileIsReportedNotCrashed() throws {
    // Someone else's editor half-wrote the file. The panel must say so, not
    // die, and must not claim the hooks are missing — that would send the user
    // to paste entries that are already there.
    #expect(try HookHealth.status(ofSettings: settings("malformed.json"))
            == .unreadable)
}

@Test func anAbsentSettingsFileIsReportedNotCrashed() {
    #expect(HookHealth.status(ofSettings: nil) == .unreadable)
}

@Test func anEmptyFileIsUnreadableRatherThanEmptyOfHooks() {
    // A zero-byte settings.json is what a truncating writer leaves behind. It
    // carries no evidence that the entries are gone, so it must not be reported
    // as missing entries.
    #expect(HookHealth.status(ofSettings: Data()) == .unreadable)
}

@Test func anEntryPointingSomewhereElseDoesNotCount() {
    // Named bug this catches: matching on the EVENT KEY rather than on the
    // command. Another tool's Stop hook would then satisfy our check, the panel
    // would report healthy, and no event would ever arrive.
    //
    // The other tool's command is itself a `curl --unix-socket` POST, aimed at
    // a DIFFERENT socket. That is deliberate: a marker loosened to "curl", or
    // to "--unix-socket", has to fail here rather than pass by accident.
    let raw = Data("""
        {"hooks": {"Stop": [{"hooks": [{"type":"command","command":\
        "curl -sS --unix-socket \\"$HOME/.other-tool/thing.sock\\" \
        -X POST --data-binary @- http://localhost/hook"}]}]}}
        """.utf8)
    let status = HookHealth.status(ofSettings: raw)

    #expect(status != .wired)
    if case .missing(let events) = status {
        #expect(events.contains("Stop"))
    } else {
        Issue.record("expected .missing, got \(status)")
    }
}

@Test func aHooksValueOfTheWrongShapeIsNotAMatch() {
    // Claude Code's settings file is hand-edited, so any key can hold any JSON.
    // Each of these must reach a verdict rather than trap on a failed cast.
    let shapes = [
        #"{"hooks": {"Stop": "curl coffee-bar/ingest.sock"}}"#,
        #"{"hooks": {"Stop": []}}"#,
        #"{"hooks": {"Stop": [{"hooks": []}]}}"#,
        #"{"hooks": {"Stop": [{"hooks": [{"type": "command"}]}]}}"#,
        #"{"hooks": {"Stop": [{"matcher": "*"}]}}"#,
        #"{"hooks": []}"#,
    ]

    for shape in shapes {
        let status = HookHealth.status(ofSettings: Data(shape.utf8))
        #expect(status != .wired, "\(shape) reported wired")
    }
}

@Test func aTopLevelJSONArrayIsUnreadableRatherThanEmptyOfHooks() {
    // Not a settings file at all. Reporting missing entries here would tell the
    // user to paste five hooks into a file that is not theirs to fix.
    #expect(HookHealth.status(ofSettings: Data(#"[1, 2, 3]"#.utf8)) == .unreadable)
}

/// Every event the hub knows is either required or a documented exclusion —
/// **per agent tool**.
///
/// This is the guard the earliest version of this test only claimed to be. That
/// version asserted a literal list plus `required ⊆ known`. Both stay GREEN when
/// `HookEventKind` gains a case, so the bug it named — "the hub gaining an event
/// while the check keeps asking for the old five" — walked straight through it.
///
/// The assertion below is the converse, and that is the direction that catches a
/// new event: an unclassified case is neither required nor excluded, so it goes
/// RED until somebody decides which it is. It caught `UserPromptSubmit` on the
/// commit that added it.
///
/// It now runs once per tool that has an advisory, because the two tools sharing
/// this vocabulary do NOT need the same entries wired.
private let toolExclusions: [AgentTool: Set<String>] = [
    // PreCompact: `SessionHub` maps it to no transition. It drives nothing.
    // Interrupt: advised and not required. An older Claude Code does not know it.
    .claudeCode: ["PreCompact", "Interrupt"],

    // PermissionDenied — no Codex payload carries one, and
    //              `noCodexPayloadCarriesAPermissionDenial` re-checks that every
    //              build. Requiring an entry the tool may never send would leave
    //              the advisory permanently red with nothing the user could do.
    //              The same goes for the last four.
    .codex: ["PreCompact", "SessionEnd", "PermissionDenied", "Notification",
             "PostToolUseFailure", "StopFailure", "Interrupt"],

    // sessionEnd — the same optional terminator as the other two tools'.
    //              Cursor's four events with no recorded payload are not listed
    //              here at all: `CursorEventKind` has no case for them, so there
    //              is nothing to classify. That is the stronger position.
    .cursor: ["sessionEnd"],
]

/// The wire names the hub can act on for `tool`.
///
/// Read from the tool's own vocabulary, because Cursor does not share Claude
/// Code's. Comparing a Cursor advisory against `HookEventKind` would find every
/// entry unclassified and say nothing true.
private func vocabulary(of tool: AgentTool) -> [String] {
    switch tool {
    case .claudeCode, .codex: return HookEventKind.allCases.map(\.rawValue)
    case .cursor: return CursorEventKind.allCases.map(\.rawValue)
    case .activityBridge: return []
    }
}

@Test(arguments: toolExclusions.keys.sorted { $0.rawValue < $1.rawValue })
func everyHookEventIsEitherRequiredOrDeliberatelyExcluded(_ tool: AgentTool) throws {
    let required = try #require(HookHealth.requiredEvents(for: tool),
                                "\(tool.rawValue) has no advisory but is listed with exclusions")
    let excluded = try #require(toolExclusions[tool])
    let known = vocabulary(of: tool)
    #expect(known.count >= 6, "\(tool.rawValue) has \(known.count) known events; this loop would be thin")

    for name in known {
        let isRequired = required.contains(name)
        let isExcluded = excluded.contains(name)
        #expect(isRequired || isExcluded,
                "\(name) is neither required nor a documented exclusion for \(tool.rawValue); classify it")
        #expect(!(isRequired && isExcluded),
                "\(name) is both required and excluded for \(tool.rawValue)")
    }

    // An exclusion naming an event that does not exist is a stale waiver, and it
    // would quietly widen the list above.
    for name in excluded {
        #expect(known.contains(name),
                "\(name) is excluded for \(tool.rawValue) but is not one of its events")
    }

    // Every required entry must be one the hub can actually act on.
    for name in required {
        #expect(known.contains(name),
                "\(tool.rawValue) requires \(name), which is not in its vocabulary")
    }
}

/// The advisory may only ask for events this project has actually recorded.
///
/// The rule that governs the whole adapter effort, applied to the panel's own
/// advice: coffee-bar must not tell a user to wire an entry it has never seen
/// their tool send. Named bug this catches: an event copied from one tool's list
/// into another's because the vocabulary looks the same. `PermissionDenied` is
/// exactly that trap — it is real for Claude Code and unrecorded for Codex.
@Test(arguments: AgentTool.hookTools)
func everyRequiredEventHasARecordedPayloadForThatTool(_ tool: AgentTool) throws {
    let corpus: String
    switch tool {
    case .claudeCode: corpus = "claude-hooks"
    case .codex: corpus = "codex-hooks"
    case .cursor: corpus = "cursor-hooks"
    case .activityBridge: corpus = "claude-hooks" // Excluded by hookTools.
    }
    let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "Fixtures/\(corpus)")

    let names = try FileManager.default
        .contentsOfDirectory(atPath: directory.path)
        .filter { $0.hasSuffix(".json") }
    #expect(names.count >= 6,
            "read \(names.count) fixtures at \(directory.path); the checks below would be vacuous")

    var recorded: Set<String> = []
    for name in names {
        let object = try JSONSerialization.jsonObject(
            with: try Data(contentsOf: directory.appending(path: name)))
        let payload = try #require(object as? [String: Any])
        let event = try #require(payload["hook_event_name"] as? String,
                                 "\(name) carries no hook_event_name")
        recorded.insert(event)
    }

    // The one a tool sends after a request to its model has a folder of its own.
    if tool == .codex {
        let request = try JSONSerialization.jsonObject(with: Data(contentsOf: directory
            .deletingLastPathComponent().appending(path: "model-requests/codex.json"))) as? [String: Any]
        recorded.insert(try #require(request?["hook_event_name"] as? String))
    }

    let required = try #require(HookHealth.requiredEvents(for: tool))
    let documentedCursorSignals: Set<String> = ["beforeSubmitPrompt", "stop"]
    for event in required + HookHealth.advisedEvents(for: tool) {
        #expect(recorded.contains(event)
                || (tool == .cursor && documentedCursorSignals.contains(event)),
                "\(tool.rawValue) requires \(event), but no payload for it exists in \(directory.lastPathComponent). Recorded: \(recorded.sorted())")
    }
}

@Test func theClaudeCodeAdvisoryIsTheConstantTheDocumentsAreCheckedAgainst() {
    // `DocsClaims_test` and `SiteClaims_test` both read `HookHealth`
    // `.requiredEvents`. Named bug this catches: the per-tool function and the
    // constant drifting apart, which would let the documented block and the
    // advisory the panel prints disagree while both guards stayed green.
    #expect(HookHealth.requiredEvents(for: .claudeCode) == HookHealth.requiredEvents)
}

@Test func everyAdvisoryAsksForSomethingAndIsAlreadySorted() {
    // All three tools have an advisory today. The optional return stays the way
    // to say "no advice": `nil` and `[]` are different claims, and an empty list
    // would make a filter match everything and report `.wired` for a check that
    // never ran.
    //
    // Sorted matters because `status(ofSettings:)` filters the array and a
    // filter preserves order, so the panel's line rests on the source list.
    for tool in AgentTool.hookTools {
        if let events = HookHealth.requiredEvents(for: tool) {
            #expect(!events.isEmpty, "\(tool.rawValue) has an advisory that asks for nothing")
            #expect(events == events.sorted(), "\(tool.rawValue)'s advisory is not sorted")
        }
    }
}

@Test func theRequiredEventsAreTheOnesTheHubActsOn() {
    // Pinned as a literal so a change here is a decision rather than a drift. The
    // guard against an UNCLASSIFIED event lives in
    // `everyHookEventIsEitherRequiredOrDeliberatelyExcluded`; this one only
    // records what was chosen.
    //
    // Named bug this catches: audit A2. `UserPromptSubmit` was not asked for, so
    // nothing held the Mac from the prompt to the first tool call.
    #expect(HookHealth.requiredEvents ==
            ["Notification", "PermissionDenied", "PostToolUse", "PostToolUseFailure",
             "PreToolUse", "SessionEnd", "SessionStart", "Stop", "StopFailure",
             "UserPromptSubmit"])
    #expect(HookHealth.advisedEvents(for: .claudeCode) == ["Interrupt"])

    // The other two tools have no such event, and no capture of the new ones.
    #expect(HookHealth.requiredEvents(for: .codex) ==
            ["PostToolUse", "PreToolUse", "SessionStart", "Stop", "UserPromptSubmit"])
    #expect(HookHealth.advisedEvents(for: .codex) == ["PostModelRequest"])
    #expect(HookHealth.advisedEvents(for: .cursor).isEmpty)

    for event in HookHealth.requiredEvents + HookHealth.advisedEvents(for: .claudeCode) {
        #expect(HookEventKind(rawValue: event) != nil,
                "\(event) is required but SessionHub does not know it")
    }
}

@Test func theRequiredEventsAreAlreadySorted() {
    // `status(ofSettings:)` filters this array, and a filter preserves order.
    // The sorted panel line therefore rests on THIS constant being sorted, so
    // the invariant is pinned where it actually lives rather than inferred from
    // the one call site downstream.
    #expect(HookHealth.requiredEvents == HookHealth.requiredEvents.sorted())
}

/// A tool event with no `matcher` cannot fire, so it is not wired.
///
/// Issue #55, and it is not hypothetical: `~/.codex/hooks.json` was merged
/// without matchers on 2026-08-06 and the panel reported Codex healthy for a
/// day while no Codex tool event reached the ingest socket. The check was the
/// reason nobody noticed — it actively said the thing was working.
@Test func aToolEventWithoutAMatcherIsNotWired() throws {
    let json = """
    {"hooks":{
      "PreToolUse":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "PostToolUse":[{"matcher":"*","hooks":[{"command":"coffeebar-hook ingest"}]}],
      "SessionStart":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "Stop":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "UserPromptSubmit":[{"hooks":[{"command":"coffeebar-hook ingest"}]}]
    }}
    """
    let status = HookHealth.status(of: Data(json.utf8), for: .codex)
    #expect(status == .missing(["PreToolUse"]),
            "PreToolUse has no matcher and cannot fire, but the verdict is \(String(describing: status))")
}

/// The mirror: a lifecycle event must NOT carry one.
@Test func aLifecycleEventWithAMatcherIsNotWired() throws {
    // Named bug: enforcing "matcher present" everywhere instead of "present on
    // exactly the two tool events". That would accept a file the tool does not
    // run and is the same false-healthy failure in the other direction.
    let json = """
    {"hooks":{
      "PreToolUse":[{"matcher":"*","hooks":[{"command":"coffeebar-hook ingest"}]}],
      "PostToolUse":[{"matcher":"*","hooks":[{"command":"coffeebar-hook ingest"}]}],
      "SessionStart":[{"matcher":"*","hooks":[{"command":"coffeebar-hook ingest"}]}],
      "Stop":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "UserPromptSubmit":[{"hooks":[{"command":"coffeebar-hook ingest"}]}]
    }}
    """
    let status = HookHealth.status(of: Data(json.utf8), for: .codex)
    #expect(status == .missing(["SessionStart"]),
            "SessionStart carries a matcher it must not have, but the verdict is \(String(describing: status))")
}

/// The correct file still passes, or the rule is unusable.
@Test func theShapeQuickstartTeachesIsWired() throws {
    let json = """
    {"hooks":{
      "PreToolUse":[{"matcher":"*","hooks":[{"command":"coffeebar-hook ingest"}]}],
      "PostToolUse":[{"matcher":"*","hooks":[{"command":"coffeebar-hook ingest"}]}],
      "SessionStart":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "Stop":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "UserPromptSubmit":[{"hooks":[{"command":"coffeebar-hook ingest"}]}]
    }}
    """
    #expect(HookHealth.status(of: Data(json.utf8), for: .codex) == .wired)
}

/// A tool event whose `matcher` is a JSON `null` cannot fire, so it is not wired.
///
/// Named bug, and it WIDENS #55 rather than repeating it. `JSONSerialization`
/// represents a JSON `null` as `NSNull()`, which is a NON-NIL `Any` — so the
/// key-presence test this code shipped with read `"matcher": null` as "carries a
/// matcher" and reported the file `.wired`. The panel then actively told the
/// user a hook was working while the tool ran nothing from it, which is the
/// false-healthy #55 itself was, arriving through a second door.
///
/// Not hypothetical as a shape: `null` is what a hand-edit leaves behind when
/// somebody clears a value rather than deleting the line, and every one of these
/// files is hand-edited.
@Test func aToolEventWhoseMatcherIsNullIsNotWired() throws {
    let json = """
    {"hooks":{
      "PreToolUse":[{"matcher":null,"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "PostToolUse":[{"matcher":"*","hooks":[{"command":"coffeebar-hook ingest"}]}],
      "SessionStart":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "Stop":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "UserPromptSubmit":[{"hooks":[{"command":"coffeebar-hook ingest"}]}]
    }}
    """
    let status = HookHealth.status(of: Data(json.utf8), for: .codex)
    #expect(status == .missing(["PreToolUse"]), """
        PreToolUse carries "matcher": null, which is no matcher at all and \
        cannot fire, but the verdict is \(String(describing: status))
        """)
}

/// The same, for a matcher of the wrong TYPE.
@Test func aToolEventWhoseMatcherIsNotAStringIsNotWired() throws {
    // A number, an array and an object are all non-nil `Any`s, and none of them
    // is something either tool can match a tool name against. The check reads
    // what the value IS rather than whether the key is there.
    let json = """
    {"hooks":{
      "PreToolUse":[{"matcher":42,"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "PostToolUse":[{"matcher":"*","hooks":[{"command":"coffeebar-hook ingest"}]}],
      "SessionStart":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "Stop":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "UserPromptSubmit":[{"hooks":[{"command":"coffeebar-hook ingest"}]}]
    }}
    """
    let status = HookHealth.status(of: Data(json.utf8), for: .codex)
    #expect(status == .missing(["PreToolUse"]), """
        PreToolUse carries "matcher": 42, which no tool can match against, but \
        the verdict is \(String(describing: status))
        """)
}

/// A matcher that is not `"*"` is STILL a matcher, and this is measured.
///
/// The obvious fix for the two checks above is to require the documented value
/// `"*"` — the shape `HookSnippet_test.swift` asserts on the snippet coffee-bar
/// GENERATES. Measured on 2026-08-10 by planting exactly that: it turns EIGHT
/// checks red against correct code, because `Tests/Fixtures/codex-settings/wired.json`
/// is a CAPTURED real configuration whose tool events carry
/// `"Bash|apply_patch|Edit|Write"`. That file is wired, the tool does run the
/// hook, and a checker that called it broken would send a working user to
/// hand-edit a file this design never writes.
///
/// So the rule is that a tool event carries a matcher the tool can USE — a
/// string — and never that it carries one particular string.
@Test func aNarrowerMatcherOnAToolEventIsStillWired() throws {
    let json = """
    {"hooks":{
      "PreToolUse":[{"matcher":"Bash|apply_patch|Edit|Write","hooks":[{"command":"coffeebar-hook ingest"}]}],
      "PostToolUse":[{"matcher":"Bash|apply_patch|Edit|Write","hooks":[{"command":"coffeebar-hook ingest"}]}],
      "SessionStart":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "Stop":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "UserPromptSubmit":[{"hooks":[{"command":"coffeebar-hook ingest"}]}]
    }}
    """
    #expect(HookHealth.status(of: Data(json.utf8), for: .codex) == .wired)
}

/// A lifecycle event carrying a WRONG-TYPED matcher is still not wired.
///
/// The mirror of the two checks above, and the direction that is easy to lose.
/// Reading the key as "is it a usable matcher" in BOTH directions would make
/// `"matcher": 42` on a lifecycle event mean "no matcher" and report the file
/// healthy — trading one false-healthy for another. Presence answers the
/// lifecycle question and usability answers the tool question, because the two
/// halves of `docs/QUICKSTART.md`'s rule are different claims.
@Test func aLifecycleEventWithAWrongTypedMatcherIsNotWired() throws {
    let json = """
    {"hooks":{
      "PreToolUse":[{"matcher":"*","hooks":[{"command":"coffeebar-hook ingest"}]}],
      "PostToolUse":[{"matcher":"*","hooks":[{"command":"coffeebar-hook ingest"}]}],
      "SessionStart":[{"matcher":42,"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "Stop":[{"hooks":[{"command":"coffeebar-hook ingest"}]}],
      "UserPromptSubmit":[{"hooks":[{"command":"coffeebar-hook ingest"}]}]
    }}
    """
    let status = HookHealth.status(of: Data(json.utf8), for: .codex)
    #expect(status == .missing(["SessionStart"]), """
        SessionStart carries a matcher key it must not have, and its type does \
        not excuse it, but the verdict is \(String(describing: status))
        """)
}

// MARK: - Whether an interrupted call would be reported

@Test func interruptsAreReportedOnlyWhenTheEntryWouldReachUs() throws {
    let ours = #"{"type": "command", "command": "coffeebar-hook"}"#
    func file(_ entry: String) -> Data { Data(#"{"hooks": {"Interrupt": \#(entry)}}"#.utf8) }

    #expect(HookHealth.reportsInterrupts(inSettings: file("[{\"hooks\": [\(ours)]}]")) == true)
    // Somebody else's command, and ours behind a matcher the event never has.
    #expect(HookHealth.reportsInterrupts(inSettings: file(
        #"[{"hooks": [{"type": "command", "command": "/opt/other.sh"}]}]"#)) == false)
    #expect(HookHealth.reportsInterrupts(inSettings: file("[{\"matcher\": \"*\", \"hooks\": [\(ours)]}]")) == false)
    // Every other entry wired, and a file with no hooks at all.
    #expect(HookHealth.reportsInterrupts(inSettings: try settings("missing-stop.json")) == false)
    #expect(HookHealth.reportsInterrupts(inSettings: Data("{}".utf8)) == false)
    // A file that is not JSON, and no file, say nothing about the entry.
    #expect(HookHealth.reportsInterrupts(inSettings: try settings("malformed.json")) == nil)
    #expect(HookHealth.reportsInterrupts(inSettings: nil) == nil)
}

// MARK: - The one lifecycle event that takes a matcher

@Test func aNotificationEntryIsWiredWhenItsMatcherLetsEveryKindThrough() throws {
    let ours = #"{"type": "command", "command": "coffeebar-hook"}"#
    /// Whether the check reports `Notification` as missing, for groups with
    /// these matchers. `nil` writes no such key.
    func isMissing(_ matchers: [String?]) throws -> Bool {
        let groups = matchers.map { matcher in
            matcher.map { "{\"matcher\": \($0), \"hooks\": [\(ours)]}" } ?? "{\"hooks\": [\(ours)]}"
        }
        let json = "{\"hooks\": {\"Notification\": [\(groups.joined(separator: ","))]}}"
        guard case .missing(let events) = HookHealth.status(ofSettings: Data(json.utf8)) else {
            Issue.record("the file is not one with entries missing"); return true
        }
        return events.contains("Notification")
    }
    let every = NotificationKind.allCases.map(\.rawValue)
    for passes in [nil, "null", #""""#, #""*""#, #"".*""#, "\"\(every.joined(separator: "|"))\"",
                   #""prompt|elicitation_.*""#] as [String?] {
        #expect(try !isMissing([passes]), "\(passes ?? "no matcher")")
    }
    // One group for each kind is as good as one for all.
    #expect(try !isMissing(every.map { "\"\($0)\"" }))

    // A form that nobody answers would hold the Mac for four hours.
    #expect(try isMissing([#""permission_prompt|idle_prompt""#]))
    for stops in [#""permission_prompt""#, #""Bash""#, #""prompt""#, #""(""#, "42"] {
        #expect(try isMissing([stops]), "\(stops)")
    }
}

// MARK: - The plugin

@Test func thePluginWiresTheHooksWithoutAnEntryInTheFile() {
    let on = Data(#"{"enabledPlugins": {"other@market": false, "coffee-bar@coffee-bar": true}}"#.utf8)
    #expect(HookHealth.status(ofSettings: on) == .wired)
    #expect(HookHealth.reportsInterrupts(inSettings: on) == true)
    // Entries that are there as well, and not all of them, change nothing.
    let both = Data(#"{"hooks": {}, "enabledPlugins": {"coffee-bar@coffee-bar": true}}"#.utf8)
    #expect(HookHealth.status(ofSettings: both) == .wired)
}

@Test(arguments: [
    #"{"coffee-bar@coffee-bar": false}"#, #"{"coffee-bar@another": true}"#, #"{"coffee-bar": true}"#,
    #"{"coffee-bar@coffee-bar": "true"}"#, #"{"coffee-bar@coffee-bar": null}"#, #"["coffee-bar@coffee-bar"]"#,
])
func aPluginThatIsNotOursOrNotOnWiresNothing(_ plugins: String) {
    let settings = Data(#"{"enabledPlugins": \#(plugins)}"#.utf8)
    #expect(HookHealth.status(ofSettings: settings) == .missing(HookHealth.requiredEvents))
    #expect(HookHealth.reportsInterrupts(inSettings: settings) == false)
}

@Test(arguments: [AgentTool.codex, .cursor])
func thePluginOfClaudeCodeWiresNoOtherTool(_ tool: AgentTool) throws {
    let file = Data(#"{"enabledPlugins": {"coffee-bar@coffee-bar": true}}"#.utf8)
    #expect(try HookHealth.status(of: file, for: tool) == .missing(#require(HookHealth.requiredEvents(for: tool))))
}
