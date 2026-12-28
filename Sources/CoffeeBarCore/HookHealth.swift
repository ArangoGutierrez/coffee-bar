// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum HookHealthStatus: Equatable, Sendable {
    case wired
    /// Sorted event names, so the panel's line is stable between refreshes.
    case missing([String])
    /// The file is absent, unreadable, or not JSON. NOT the same as missing:
    /// telling the user to paste entries that are already there is how a
    /// settings file gets clobbered.
    case unreadable
    /// The plugin is on and does not find the app, so its hooks send nothing.
    case strandedPlugin
}

/// How one agent is connected, as far as its files say.
///
/// It changes when somebody connects the agent or takes something out, and not with
/// what the agent does. So an event that came before a change says nothing about what
/// is there now.
public struct AgentSetUp: Equatable, Sendable {
    public enum Plugin: Sendable {
        case none
        /// Installed and switched off. Codex says so only in a file that this app
        /// does not open, so there it reads as `on`.
        case off
        /// It is on, and does not find the app.
        case stranded
        case on
    }
    /// Hooks that were pasted into the file of the tool itself.
    public enum OwnHooks: Sendable { case none, some, all }

    public var plugin = Plugin.none
    public var ownHooks = OwnHooks.none
    /// Whether something in it reports what each request to a model cost.
    public var reportsTokens = false
    /// The file is there and could not be read, and nothing else says how it stands.
    public var isBroken = false

    public init(plugin: Plugin = .none, ownHooks: OwnHooks = .none, reportsTokens: Bool = false,
                isBroken: Bool = false) {
        self.plugin = plugin
        self.ownHooks = ownHooks
        self.reportsTokens = reportsTokens
        self.isBroken = isBroken
    }
}

/// Checks that the user's Claude Code settings still point at our socket.
///
/// Design §6: coffee-bar PRINTS the snippet and NEVER writes
/// `~/.claude/settings.json`. That file is shared territory, and this workspace
/// records a critical last-writer-wins clobber pattern in exactly it. Reading
/// costs nothing and turns silent failure into visible, recoverable failure.
///
/// **This measures the settings file and nothing else.** PE finding B2: two app
/// instances fighting over the socket node leave the settings file untouched,
/// so a dead ingest path still reports `.wired` here. `.wired` means "the hook
/// entries are installed", never "events are arriving". Whatever renders this
/// must say the first and must not imply the second.
///
/// Pure, and it never throws — a settings file is user-editable, so every
/// malformed shape has to reach a verdict rather than an error the panel would
/// have to handle.
public enum HookHealth {

    /// The events `SessionHub` acts on, for **Claude Code**.
    ///
    /// `PreCompact` is excluded because the hub maps it to nothing, and
    /// `Interrupt` is in `advisedEvents(for:)`.
    ///
    /// Already sorted, and `Tests/CoffeeBarCoreTests/HookHealth_test.swift`
    /// pins that. `status(ofSettings:)` filters this array and a filter
    /// preserves order, so the sorted panel line rests on this constant.
    ///
    /// Kept as a constant, and kept Claude-Code-shaped, because `DocsClaims_test`
    /// and `SiteClaims_test` check the documented hook block against it. The
    /// documented block IS the Claude Code one. `requiredEvents(for:)` is the
    /// general form, and a test pins the two together.
    public static let requiredEvents = [
        "Notification", "PermissionDenied", "PostToolUse", "PostToolUseFailure",
        "PreToolUse", "SessionEnd", "SessionStart", "Stop", "StopFailure",
        "UserPromptSubmit",
    ]

    /// The events the snippet wires and the check never demands.
    ///
    /// Claude Code knows `Interrupt` from `interruptNeedsVersion` on, and an older
    /// one opens with a warning about an event it does not know. A fault on the
    /// panel would then have no way to clear, so its absence costs the user a
    /// shorter limit on a silent call and nothing else.
    ///
    /// Codex counts no tokens without `PostModelRequest`. Nothing else rests on it.
    public static func advisedEvents(for tool: AgentTool) -> [String] {
        switch tool {
        case .claudeCode: return ["Interrupt"]
        case .codex: return [RequestUsage.eventName]
        case .cursor, .activityBridge: return []
        }
    }

    /// The first Claude Code that sends `Interrupt`.
    public static let interruptNeedsVersion = "2.1.335"

    /// The events that take a `matcher`, and the only ones that may.
    ///
    /// `docs/QUICKSTART.md` states the same split. Both directions are enforced,
    /// because accepting a matcher on a lifecycle event reports a file healthy
    /// that the tool runs nothing from: the same failure as #55 pointing the
    /// other way. `HookSnippet` writes from this set and this type reads by it.
    ///
    /// Cursor is absent deliberately. Its shape is `.flat` and has no matcher
    /// level, so no Cursor event ever reaches this set.
    static let matcherEvents: Set<String> = ["PreToolUse", "PostToolUse", "PostToolUseFailure"]

    /// Whether a `Notification` group with this `matcher` runs for `kind`.
    ///
    /// The one lifecycle event whose matcher selects something this app needs, so
    /// a group with one is judged by what it lets through. The snippet writes
    /// none. As in Claude Code, a plain word list is compared whole and anything
    /// else is a regular expression.
    private static func passes(_ matcher: Any?, _ kind: NotificationKind) -> Bool {
        guard let matcher, !(matcher is NSNull) else { return true }
        guard let pattern = matcher as? String else { return false }
        if pattern.isEmpty || pattern == "*" { return true }
        if pattern.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "|") }) {
            return pattern.split(separator: "|").contains { $0 == kind.rawValue }
        }
        return kind.rawValue.range(of: pattern, options: .regularExpression) != nil
    }

    /// The hook entries `tool` needs wired, or `nil` when there is no advisory.
    ///
    /// **Each list holds only events with a recorded payload for that tool.**
    /// `everyRequiredEventHasARecordedPayloadForThatTool` enforces it. Telling a
    /// user to wire an entry their tool may never send would leave the panel
    /// permanently reporting a fault they cannot clear.
    ///
    /// The two lists differ even though Claude Code and Codex share one event
    /// vocabulary, and the differences are the measurement, not a preference:
    ///
    /// - `PermissionDenied`, `Notification`, `PostToolUseFailure`, `SessionEnd` and
    ///   `StopFailure` are Claude Code only. No Codex capture recorded one.
    ///
    /// **`nil` is not `[]`.** Every tool has an advisory today, but the return
    /// stays optional because those are different claims: an empty list would
    /// satisfy every filter and report `.wired` for a check that never ran,
    /// whereas `nil` says there is no advice to give.
    public static func requiredEvents(for tool: AgentTool) -> [String]? {
        switch tool {
        case .claudeCode:
            return requiredEvents
        case .codex:
            return ["PostToolUse", "PreToolUse", "SessionStart", "Stop",
                    "UserPromptSubmit"]
        case .cursor:
            // Cursor's own vocabulary. The six-event local capture does not
            // contain these two documented turn signals, so synthetic tests
            // cover them separately from the recorded payload oracle.
            return ["afterFileEdit", "afterShellExecution", "beforeReadFile",
                    "beforeShellExecution", "beforeSubmitPrompt", "sessionStart",
                    "stop"]
        case .activityBridge:
            return nil
        }
    }

    /// Where `tool` keeps the hook file this check reads, relative to the user's
    /// home directory.
    ///
    /// **All three are JSON, and that is measured rather than researched.** An
    /// earlier version of this comment named `~/.codex/config.toml` as Codex's
    /// location and called it TOML rather than JSON. That is FALSE for
    /// codex-cli 0.146.0, and believing it is why no Codex reader was ever
    /// written. The real file is `~/.codex/hooks.json`, in Claude Code's exact
    /// nesting. `config.toml` carries a `[features] hooks = true` gate and a
    /// `[hooks.state]` table of trust hashes, and every one of those hash keys
    /// points AT `~/.codex/hooks.json`.
    ///
    /// So this package parses no TOML and takes no dependency to do it.
    /// `noSourceOrDocumentStillPutsTheCodexHooksInConfigToml` goes red if the
    /// claim returns.
    ///
    /// A RELATIVE path, because `CoffeeBarCore` performs no I/O — design §8. The
    /// app layer resolves these against the home directory, and
    /// `HookHealthReader` is the one place that does.
    ///
    /// Design §6 fixes the Claude Code location. The other two were read off the
    /// running tools.
    public static func settingsPath(for tool: AgentTool) -> String? {
        switch tool {
        case .claudeCode: return ".claude/settings.json"
        case .codex: return ".codex/hooks.json"
        case .cursor: return ".cursor/hooks.json"
        case .activityBridge: return nil
        }
    }

    /// What an installed hook command must contain to be ours.
    ///
    /// Matched on the COMMAND, not on the event key: another tool's
    /// `SessionStart` hook must not make us report healthy while no event ever
    /// arrives. It carries the directory as well as the file name because
    /// `ingest.sock` alone is a name any tool could pick.
    public static let commandMarker = "coffee-bar/ingest.sock"

    /// The `coffeebar-hook` shim's binary name.
    ///
    /// Codex and Cursor accept COMMAND handlers only — neither has an HTTP
    /// handler type — so neither can post to the socket the way Claude Code's
    /// `curl` line does. Their wiring invokes this binary instead, and that
    /// command string need never name the socket at all.
    ///
    /// With `commandMarker` as the only marker, the panel reports a correctly
    /// wired Codex or Cursor user as broken, permanently, with nothing they can
    /// do to clear it.
    public static let shimCommandName = "coffeebar-hook"

    /// `coffeebar hook`, which does the same. The path in front of it may be
    /// quoted, and then the quote ends between the two words.
    private static let commandHook = ["", "\"", "'"].map { "coffeebar\($0) hook" }

    /// Every string that identifies an installed command as coffee-bar's.
    ///
    /// Three routes to one socket. Each marker is SPECIFIC: one carries a
    /// directory as well as a file name, the others are names this project
    /// owns. A marker widened to `curl`, to `--unix-socket`, to `hook`
    /// or to `coffee` would match another tool's command, and three checks
    /// refuse exactly that — `anEntryPointingSomewhereElseDoesNotCount`,
    /// `anotherToolsFlatCursorEntryDoesNotCount` and
    /// `noMarkerIsLooseEnoughToMatchAnotherToolsCommand`.
    public static let commandMarkers = [commandMarker, shimCommandName] + commandHook

    /// Reads a Claude Code settings file's bytes, or `nil` when there were none.
    ///
    /// Kept as the Claude Code entry point because design §6, `HookHealthReader`
    /// and a dozen existing checks are written in terms of it. It DELEGATES, so
    /// there is one parser and never two: two readers agree until they do not,
    /// and the disagreement is invisible.
    /// `theClaudeCodeVerdictIsTheSameThroughBothEntryPoints` pins the pair over
    /// every committed fixture.
    ///
    /// `.claudeCode` always has an advisory, so the optional below is never
    /// `nil` — `aToolWithAnAdvisoryAlwaysReachesAVerdict` holds that. `??` is
    /// the safe direction anyway: a tool with nothing to check must never report
    /// `.wired`.
    public static func status(ofSettings data: Data?, pluginFindsApp: Bool = true) -> HookHealthStatus {
        status(of: data, for: .claudeCode, pluginFindsApp: pluginFindsApp) ?? .unreadable
    }

    /// What `tool`'s hook file says, or `nil` when that tool has no advisory.
    ///
    /// **`nil` is not `.wired`.** It means there is no advice to give, which is
    /// the distinction `requiredEvents(for:)` draws: an empty required list
    /// would satisfy every filter and report `.wired` for a check that never
    /// ran. Reporting healthy over a file nothing examined is the strongest form
    /// of the silent failure design §6 exists to remove.
    ///
    /// Pure, and it never throws. All three files are user-editable, so every
    /// malformed shape has to reach a verdict rather than an error the panel
    /// would have to handle.
    ///
    /// - Parameters:
    ///   - pluginInstalled: whether the plugin of a tool is there whose hook file
    ///     does not say so. The settings of Claude Code do.
    ///   - pluginFindsApp: whether the plugin would find the app. The plugin drops
    ///     every event in silence when it does not.
    public static func status(of data: Data?, for tool: AgentTool, pluginInstalled: Bool = false,
                              pluginFindsApp: Bool = true) -> HookHealthStatus? {
        guard let required = requiredEvents(for: tool) else { return nil }
        let root = data.flatMap(decodeObject)
        let status = root.map { statusOfHooks(in: $0, for: tool, required: required) } ?? .unreadable
        let hasPlugin = pluginInstalled || (tool == .claudeCode && root.map(hasPlugin) == true)
        guard hasPlugin, status != .wired else { return status }
        return pluginFindsApp ? .wired : .strandedPlugin
    }

    /// What `data`, the hook file of `tool`, says about its set-up. `nil` where there
    /// is no such file.
    ///
    /// - Parameters:
    ///   - pluginInstalled, pluginFindsApp: as for `status(of:for:)`.
    public static func setUp(of tool: AgentTool, in data: Data?, pluginInstalled: Bool = false,
                             pluginFindsApp: Bool = true) -> AgentSetUp {
        let root = data.flatMap(decodeObject)
        var out = AgentSetUp()
        // An empty file is one that nobody wrote yet, and no fault.
        // With the plugin, what the file says decides nothing.
        out.isBroken = root == nil && data?.isEmpty == false && !pluginInstalled

        let switched = tool == .claudeCode ? root.flatMap(pluginSwitch) : pluginInstalled ? true : nil
        if let isOn = switched { out.plugin = !isOn ? .off : pluginFindsApp ? .on : .stranded }

        let hooks = root?["hooks"] as? [String: Any] ?? [:], nesting = nesting(of: tool)
        if hooks.values.contains(where: { hasOurCommand($0, nesting: nesting) }) {
            let required = requiredEvents(for: tool) ?? []
            out.ownHooks = required.allSatisfy { isWired(hooks[$0], event: $0, nesting: nesting) } ? .all : .some
        }

        // Claude Code has no event for the cost of a request. Its plugin reports that
        // by itself.
        let event = RequestUsage.eventName
        out.reportsTokens = out.plugin == .on
            || (advisedEvents(for: tool).contains(event) && isWired(hooks[event], event: event, nesting: nesting))
        return out
    }

    private static func hasOurCommand(_ entry: Any?, nesting: HookNesting) -> Bool {
        let entries = entry as? [[String: Any]] ?? []
        switch nesting {
        case .flat: return entries.contains { isOurCommand($0["command"]) }
        case .nested:
            return entries.contains { group in
                (group["hooks"] as? [[String: Any]])?.contains { isOurCommand($0["command"]) } == true
            }
        }
    }

    private static func statusOfHooks(in root: [String: Any], for tool: AgentTool,
                                      required: [String]) -> HookHealthStatus {
        // A readable hook file with no `hooks` key simply has no entries. That
        // is MISSING, not unreadable: the user can fix it by pasting, and
        // telling them the file is broken would send them somewhere else.
        guard let hooks = root["hooks"] as? [String: Any] else {
            return .missing(required)
        }

        let nesting = nesting(of: tool)
        let missing = required.filter { !isWired(hooks[$0], event: $0, nesting: nesting) }.sorted()
        return missing.isEmpty ? .wired : .missing(missing)
    }

    /// Whether Claude Code would tell coffee-bar that the user stopped a call.
    ///
    /// Without that entry a call ended with Esc looks the same as a long build,
    /// so `SessionHub` trusts an open call for less time.
    ///
    /// `nil` when the file is absent or not JSON. That says nothing about the
    /// entry: a file is both for a moment while another program rewrites it.
    public static func reportsInterrupts(inSettings data: Data?) -> Bool? {
        guard let data, let root = decodeObject(data) else { return nil }
        if hasPlugin(root) { return true }
        guard let hooks = root["hooks"] as? [String: Any] else { return false }
        let event = HookEventKind.interrupt.rawValue
        return isWired(hooks[event], event: event, nesting: nesting(of: .claudeCode))
    }

    /// Whether these Claude Code settings have our plugin on. It wires every event,
    /// from a file of its own.
    ///
    /// Only an install for the user is in this file. One for a single project is in
    /// that project's settings, where this app does not look.
    private static func hasPlugin(_ settings: [String: Any]) -> Bool { pluginSwitch(settings) == true }

    /// `false` for a plugin that is installed and switched off. Claude Code takes the
    /// entry away with the plugin.
    private static func pluginSwitch(_ settings: [String: Any]) -> Bool? {
        (settings["enabledPlugins"] as? [String: Any])?[ControlSnippet.pluginID] as? Bool
    }

    /// The parsed top level, or `nil` when the bytes are not a JSON object.
    ///
    /// A top-level array or string parses as JSON and is still not a settings
    /// file, so it reports unreadable rather than sending the user to paste
    /// hooks into a file that is not theirs to fix.
    private static func decodeObject(_ data: Data) -> [String: Any]? {
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return parsed as? [String: Any]
    }

    /// How one tool's hook file nests the command inside an event's entry.
    ///
    /// Two shapes, both measured from the running tools rather than researched.
    private enum HookNesting {
        /// `hooks.<Event>[].hooks[].command` — Claude Code AND Codex.
        ///
        /// Codex shares this exactly, `matcher` key and all. `~/.codex/hooks.json`
        /// on codex-cli 0.146.0 is one `PreToolUse` entry carrying
        /// `"matcher": "Bash|apply_patch|Edit|Write"` beside an inner `hooks`
        /// array. Its event names are PascalCase, like Claude Code's.
        case nested

        /// `hooks.<event>[].command` — Cursor, and Cursor alone.
        ///
        /// One level LESS. No `matcher`, no inner array, and camelCase event
        /// names. The nested reader casts a Cursor entry to `[[String: Any]]`
        /// successfully and then finds no `hooks` key inside it, so it reports
        /// EVERY Cursor entry as unwired — which is the defect issue #10c fixes.
        case flat
    }

    /// Which nesting `tool`'s hook file uses.
    ///
    /// Exhaustive on purpose: a fourth `AgentTool` fails to compile here, which
    /// is the moment somebody measures that tool's file instead of guessing. A
    /// reader that guessed would report a fault the user could not clear, or
    /// worse, report healthy over a file it misread.
    private static func nesting(of tool: AgentTool) -> HookNesting {
        switch tool {
        case .claudeCode, .codex: return .nested
        case .cursor: return .flat
        case .activityBridge: return .nested
        }
    }

    /// Whether one event's entry runs a coffee-bar command.
    ///
    /// Every level is an optional cast rather than a forced one. All three files
    /// are hand-edited, so any key can hold any JSON, and a wrong shape has to
    /// mean "not wired" instead of a trap.
    ///
    /// The two nestings are kept apart rather than tried in turn. Accepting
    /// either shape for either tool would report a file healthy that the tool
    /// itself runs nothing from — `theNestedShapeIsNotAcceptedForCursor` and
    /// `theFlatShapeIsNotAcceptedForCodex` refuse both directions.
    private static func isWired(_ entry: Any?, event: String, nesting: HookNesting) -> Bool {
        guard let entries = entry as? [[String: Any]] else { return false }

        switch nesting {
        case .nested:
            let ours = entries.filter { group in
                (group["hooks"] as? [[String: Any]])?.contains { isOurCommand($0["command"]) } == true
            }
            if event == HookEventKind.notification.rawValue {
                return NotificationKind.allCases.allSatisfy { kind in
                    ours.contains { passes($0["matcher"], kind) }
                }
            }
            for group in ours {
                // The key this function ignored until #55. The old loop bound
                // its variable to the name `matcher` and never read the key of
                // that name, so a tool-event group with none passed exactly as
                // a correct one did.
                //
                // **What the key IS, never merely whether it is there.**
                // `JSONSerialization` represents a JSON `null` as `NSNull()`,
                // which is a NON-NIL `Any`, so `!= nil` read `"matcher": null`
                // and `"matcher": 42` as a matcher and reported the file
                // `.wired`. That is #55's false-healthy arriving through a
                // second door, in a release whose whole point is closing the
                // first — and `null` is what a hand-edit leaves behind when
                // somebody clears a value instead of deleting the line.
                let matcher = group["matcher"]

                // The two directions ask DIFFERENT questions, and collapsing
                // them into one would trade a false-healthy for a false-healthy.
                //
                // A tool event needs a matcher the tool can USE, so this reads
                // the type. It does NOT require the documented `"*"`: measured
                // 2026-08-10, requiring that literal turns eight checks red
                // against correct code, because `Tests/Fixtures/codex-settings/wired.json`
                // is a captured real configuration matching
                // `Bash|apply_patch|Edit|Write`. That file is wired.
                let usableMatcher = matcher is String

                // A lifecycle event must carry no matcher AT ALL, so this reads
                // PRESENCE. Testing it for usability instead would let
                // `"matcher": 42` on `SessionStart` mean "no matcher" and report
                // the file healthy — and a matcher on a lifecycle event is what
                // stops the entry firing, which is why both directions are
                // enforced. `null` counts as absent here: it carries no value
                // for the tool to match on.
                let carriesMatcher = matcher != nil && !(matcher is NSNull)

                let satisfied = matcherEvents.contains(event) ? usableMatcher
                                                              : !carriesMatcher
                if satisfied { return true }
            }
            return false
        case .flat:
            return entries.contains { isOurCommand($0["command"]) }
        }
    }

    /// Whether an installed command string is one of ours.
    ///
    /// Matched on the COMMAND and never on the event key, for the reason
    /// `commandMarker` records: another tool's `SessionStart` hook must not make
    /// us report healthy while no event ever arrives.
    private static func isOurCommand(_ value: Any?) -> Bool {
        guard let text = value as? String else { return false }
        return commandMarkers.contains { text.contains($0) }
    }
}
