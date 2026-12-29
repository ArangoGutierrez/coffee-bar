// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The hook events M2 and M3 act on, in the PascalCase envelope. Design §3.
///
/// Raw values are the wire names, pinned to literals rather than derived from
/// the case names, so renaming a case cannot silently stop matching what the
/// agent sends.
///
/// **This vocabulary is shared by Claude Code AND Codex CLI.** Both send these
/// exact names under the `hook_event_name` key, which is why one enum and one
/// decoder serve both. It is also why neither the names nor the payload can say
/// which of the two sent it — see `AgentTool.declared(byEndpoint:)`. Cursor uses
/// a different vocabulary and has its own enum, `CursorEventKind`. The generic
/// bridge accepts this vocabulary as a caller contract; it does not claim native
/// app support.
///
/// Every one but `preCompact` has a payload captured from Claude Code in
/// `Tests/Fixtures/claude-hooks/`. The generic activity bridge uses this
/// vocabulary as a caller contract; its events are not native captures.
public enum HookEventKind: String, Sendable, CaseIterable {
    case sessionStart = "SessionStart"

    /// The human has handed a prompt back to the agent.
    case userPromptSubmit = "UserPromptSubmit"

    case preToolUse = "PreToolUse"
    case postToolUse = "PostToolUse"

    /// A call that ended in an error. It replaces `postToolUse` for that call.
    case postToolUseFailure = "PostToolUseFailure"

    /// The auto mode classifier refused a call. Nobody was asked and the agent
    /// carries on, so this is not a wait. A real prompt is a `notification`.
    case permissionDenied = "PermissionDenied"

    /// Several meanings under one name: see `NotificationKind`.
    case notification = "Notification"

    case stop = "Stop"

    /// The turn ended in an API error. It replaces `stop` for that turn.
    case stopFailure = "StopFailure"

    /// The user stopped the turn, or declined a permission prompt. It replaces
    /// `stop`, and an open call never reports its end.
    case interrupt = "Interrupt"

    case preCompact = "PreCompact"
    case sessionEnd = "SessionEnd"
}

/// The notifications that say something about who has to act next.
///
/// Claude Code sends others, for a finished sign-in for example. Those decode to
/// no kind and drive nothing.
public enum NotificationKind: String, Sendable, CaseIterable {
    /// A tool call waits for the person to allow it.
    case permissionPrompt = "permission_prompt"
    /// The agent finished some time ago and waits for the next prompt.
    case idlePrompt = "idle_prompt"
    /// An MCP server put a form in front of the person, in the middle of a call.
    case elicitationDialog = "elicitation_dialog"
    /// The same, with a page to open instead of a form.
    case elicitationURLDialog = "elicitation_url_dialog"
    /// The person answered one of the two, or refused to.
    case elicitationResponse = "elicitation_response"
}

/// One process going from one session to another. What it left running in the
/// background goes on.
public enum SessionSwitch: String, Sendable, CaseIterable {
    case clear
    case resume
}

/// One Claude Code hook payload, reduced to the fields the hub acts on.
///
/// **Two fields of the real payload are absent on purpose**, because design §7
/// forbids reading conversation content:
///
/// - the path to the transcript, which every payload carries;
/// - the last assistant message, which the `Stop` payload carries directly.
///   Design §7.1 measured 2747 characters of reply text in the first sample.
///
/// Neither the text of a notification, nor why a call was denied, nor what a
/// background task runs is here either. The first two are prose and the third is
/// a command line, and no decision needs them.
///
/// A property that does not exist cannot be read, logged or rendered, and
/// `Decodable` drops unknown keys, so both are discarded here and neither
/// reaches a variable. `Tests/CoffeeBarCoreTests/PrivacyBoundary_test.swift`
/// holds that line, with the recorded payloads as its positive control.
///
/// Neither field is named anywhere in this file, by design: that same test
/// scans every source file for the two keys, so naming one here — even in a
/// comment — turns the scan red.
///
/// `hookEventName` is a `String`, not a `HookEventKind`. Decoding straight into
/// the enum would make an unrecognised event fail the whole payload, and Claude
/// Code adds events over time. An unknown name decodes and classifies as `nil`.
public struct HookEvent: Decodable, Equatable, Sendable {
    public let hookEventName: String

    /// The longest `sessionID` accepted, in bytes. A UUID has 36. An event with a
    /// longer one is refused: cut short, it could be the name of another session.
    static let longestSessionID = 256

    /// An empty one is refused too: every session without a name would be the same one, and
    /// the end of one would end the hold of the others.
    static func isPossibleSessionID(_ id: String) -> Bool { !id.isEmpty && id.utf8.count <= longestSessionID }

    public let sessionID: String
    /// `nil` too for a path longer than macOS allows.
    public let cwd: String?

    /// `startup`, `resume`, `clear` or `compact`, on `SessionStart` only.
    ///
    /// All four were observed from Claude Code 2.1.358 on 2026-12-25. Only
    /// `compact` can arrive in the middle of a turn.
    public let source: String?

    /// Set on both halves of a change of session: the end of the old one and the
    /// start of the new one. A new process that resumes a session says `resume`
    /// too, and then no end came before it.
    public let sessionSwitch: SessionSwitch?

    public let toolName: String?

    /// The longest `toolUseID` and `agentID` accepted, in bytes. The calls of Claude Code
    /// have 30.
    static let longestCallID = 256

    /// Pairs the end of a tool call with its start. `nil` for a sender that has
    /// no such id, and for an id over `longestCallID`.
    public let toolUseID: String?

    /// The subagent that the event comes from. `nil` for the agent that the user talks to,
    /// and for a sender that does not say.
    public let agentID: String?

    /// What a `notification` is about, or `nil` for one this version ignores.
    public let notification: NotificationKind?

    /// How many background tasks still use this Mac at the end of a turn.
    public let runningBackgroundTasks: Int

    /// Whether one of them runs an agent, which can ask for a permission.
    public let runsSubagent: Bool

    /// What a request to the model cost, on the event of a request only.
    public let usage: RequestUsage?
    /// Whether the event says what the request cost in a way this version does not
    /// know, in whole or in part.
    public let usageIsMisread: Bool

    /// The process the hook ran under, when the sender names it. The listener
    /// sets it from a header, and nothing in a payload can.
    public var process: ProcIdentity?

    private enum CodingKeys: String, CodingKey {
        case hookEventName = "hook_event_name"
        case sessionID = "session_id"
        case cwd
        case source
        case reason
        case toolName = "tool_name"
        case toolUseID = "tool_use_id"
        case agentID = "agent_id"
        case notificationType = "notification_type"
        case backgroundTasks = "background_tasks"
    }

    /// `nil` for an event this version does not act on.
    public var kind: HookEventKind? { HookEventKind(rawValue: hookEventName) }

    /// Whether this is about one request to a model, and not about who works.
    public var isRequest: Bool { hookEventName == RequestUsage.eventName }

    /// Whether a session begins here, with the hooks that are there now. `/clear` and a
    /// compaction say the same word of a session that goes on.
    ///
    /// Cursor has its own spelling, which `kind` does not know.
    public var startsASession: Bool {
        (kind == .sessionStart && source != "clear" && source != "compact")
            || hookEventName == CursorEventKind.sessionStart.rawValue
    }

    public init(hookEventName: String, sessionID: String, cwd: String? = nil,
                source: String? = nil, sessionSwitch: SessionSwitch? = nil, toolName: String? = nil,
                toolUseID: String? = nil, agentID: String? = nil, notification: NotificationKind? = nil,
                runningBackgroundTasks: Int = 0, runsSubagent: Bool = false,
                usage: RequestUsage? = nil, usageIsMisread: Bool = false) {
        self.hookEventName = hookEventName
        self.sessionID = sessionID
        self.cwd = cwd
        self.source = source
        self.sessionSwitch = sessionSwitch
        self.toolName = toolName
        self.toolUseID = toolUseID
        self.agentID = agentID
        self.notification = notification
        self.runningBackgroundTasks = runningBackgroundTasks
        self.runsSubagent = runsSubagent
        self.usage = usage
        self.usageIsMisread = usageIsMisread
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        hookEventName = try fields.decode(String.self, forKey: .hookEventName)
        sessionID = try fields.decode(String.self, forKey: .sessionID)
        guard Self.isPossibleSessionID(sessionID) else {
            throw DecodingError.dataCorruptedError(forKey: .sessionID, in: fields,
                                                   debugDescription: "The session id is empty or too long.")
        }

        // `try?` on the rest. An agent release that changes one of them must cost
        // that one fact and not the event: a `Stop` that fails to decode is a
        // turn that never ends.
        cwd = (try? fields.decode(String.self, forKey: .cwd)).flatMap { isPossiblePath($0) ? $0 : nil }
        source = try? fields.decode(String.self, forKey: .source)
        toolName = try? fields.decode(String.self, forKey: .toolName)
        // `reason` is prose on other events, so only these two words leave it.
        let word: String? = switch HookEventKind(rawValue: hookEventName) {
        case .sessionStart: source
        case .sessionEnd: try? fields.decode(String.self, forKey: .reason)
        default: nil
        }
        sessionSwitch = word.flatMap(SessionSwitch.init(rawValue:))
        func id(_ key: CodingKeys) -> String? {
            (try? fields.decode(String.self, forKey: key)).flatMap { $0.utf8.count <= Self.longestCallID ? $0 : nil }
        }
        toolUseID = id(.toolUseID)
        agentID = id(.agentID)
        notification = (try? fields.decode(String.self, forKey: .notificationType))
            .flatMap(NotificationKind.init(rawValue:))
        let tasks = (try? fields.decode([BackgroundTask].self, forKey: .backgroundTasks)) ?? []
        runningBackgroundTasks = tasks.count(where: \.usesThisMac)
        runsSubagent = tasks.contains(where: \.runsAgent)
        (usage, usageIsMisread) = hookEventName == RequestUsage.eventName
            ? RequestUsage.read(from: decoder) : (nil, false)
    }

    /// The two words read off a background task. It also carries its command
    /// line and a description of it, and neither has a property here.
    private struct BackgroundTask: Decodable {
        let type: String?
        let status: String?

        /// A `cloud session` runs on another machine. A `monitor` waits for
        /// something to happen, and an agent that needs the Mac awake for a wait
        /// asks for that.
        var usesThisMac: Bool {
            status == "running" && type != "cloud session" && type != "monitor"
        }

        var runsAgent: Bool {
            status == "running" && ["subagent", "teammate", "workflow"].contains(type)
        }

        private enum CodingKeys: String, CodingKey { case type, status }

        /// Never throws, so one odd entry does not hide the ones beside it.
        init(from decoder: any Decoder) {
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            type = try? fields?.decode(String.self, forKey: .type)
            status = try? fields?.decode(String.self, forKey: .status)
        }
    }
}

// MARK: - Cursor, the second envelope

/// The Cursor hook event names used by the adapter.
///
/// Six names have recorded payloads in the local fixture set. `stop` and
/// `beforeSubmitPrompt` follow the documented event contract and have synthetic
/// transition tests, not local captures. `beforeMCPExecution` and `preCompact`
/// remain absent because neither has a local payload or mapped transition.
public enum CursorEventKind: String, Sendable, CaseIterable {
    case sessionStart = "sessionStart"
    case beforeShellExecution = "beforeShellExecution"
    case afterShellExecution = "afterShellExecution"
    case beforeReadFile = "beforeReadFile"
    case afterFileEdit = "afterFileEdit"
    case beforeSubmitPrompt = "beforeSubmitPrompt"
    case stop = "stop"
    case sessionEnd = "sessionEnd"
}

/// One Cursor hook payload, reduced to the fields M3 acts on.
///
/// Cursor needs its own decoder, and that is measured rather than assumed: four
/// of the six recorded payloads carry NO `session_id` at all. `HookEvent` makes
/// that field non-optional, so it throws on every one of them.
/// `cursorPayloadsTheSharedDecoderCannotRead` re-runs the measurement.
///
/// **The identifier is `conversation_id`.** Issue #10a measured
/// `conversation_id == generation_id == session_id` on 33 of 33 captured lines,
/// across three captures including a two-generation experiment inside one
/// conversation. `generation_id` tracks the CONVERSATION, not the response — the
/// name misleads, and round 1 of that issue was misled by it. `conversation_id`
/// is chosen because it is the one of the three present on ALL six payloads.
///
/// **Four fields of the real payload are absent on purpose**, because design §7
/// forbids reading conversation content, and Cursor delivers that content
/// directly rather than behind a path:
///
/// - the text of a file the agent read;
/// - the whole standard output of a command it ran;
/// - the before and after text of every edit it made;
/// - the command line itself.
///
/// A fifth is absent for a different reason. Cursor stamps the signed-in
/// account's address on EVERY event. Issue #10a found twelve occurrences of a
/// real address in a single capture bound for a public repository. It is not
/// conversation content; it is personal data this product has no use for.
///
/// None of those keys is named anywhere in this file, and
/// `noSourceFileNamesTheCursorAccountOrEditKeys` scans every source file for the
/// ones specific enough to scan for.
public struct CursorHookEvent: Codable, Equatable, Sendable {
    public let hookEventName: String
    public let sessionID: String

    /// Present on `beforeShellExecution` and nowhere else, and CONDITIONAL even
    /// there — issue #10a measured it on 1 of 3 occurrences in a fresh capture.
    /// The committed fixture keeps the occurrence that has it, so the JSON alone
    /// would mislead a reader into making this required.
    public let cwd: String?

    /// The open workspace directories. On all six recorded payloads.
    ///
    /// The only thing that can name the repository for the five events with no
    /// `cwd`. Read only when there is exactly ONE — see `workingDirectory`.
    public let workspaceRoots: [String]?

    private enum CodingKeys: String, CodingKey {
        case hookEventName = "hook_event_name"
        case sessionID = "conversation_id"
        case cwd
        case workspaceRoots = "workspace_roots"
    }

    /// `nil` for an event with no recorded payload behind it.
    public var kind: CursorEventKind? { CursorEventKind(rawValue: hookEventName) }

    /// The directory the panel names this session's repository after.
    ///
    /// `cwd` when the payload carries one, otherwise the workspace root — but
    /// ONLY when there is exactly one. The order of `workspace_roots` is
    /// specified nowhere, so with two roots the panel would name whichever
    /// happened to be first and could change its mind between captures. Naming
    /// no repository is honest; naming an arbitrary one is not.
    public var workingDirectory: String? {
        if let cwd { return cwd }
        guard let roots = workspaceRoots, roots.count == 1 else { return nil }
        return roots.first
    }

    /// This payload in the shape `SessionHub` applies.
    ///
    /// Cursor's own vocabulary is preserved in `hookEventName` rather than
    /// translated into Claude Code's. The hub resolves the name against
    /// `CursorEventKind` because it knows the origin, so two tools that both
    /// have a "start" event keep their own spellings and neither has to be
    /// bent into the other's.
    public var normalised: HookEvent {
        HookEvent(hookEventName: hookEventName,
                  sessionID: sessionID,
                  cwd: workingDirectory)
    }

    public init(hookEventName: String, sessionID: String, cwd: String? = nil,
                workspaceRoots: [String]? = nil) {
        self.hookEventName = hookEventName
        self.sessionID = sessionID
        self.cwd = cwd
        self.workspaceRoots = workspaceRoots
    }

    /// The limits of `HookEvent.init(from:)`, for the same reasons.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        hookEventName = try fields.decode(String.self, forKey: .hookEventName)
        sessionID = try fields.decode(String.self, forKey: .sessionID)
        guard HookEvent.isPossibleSessionID(sessionID) else {
            throw DecodingError.dataCorruptedError(forKey: .sessionID, in: fields,
                                                   debugDescription: "The session id is empty or too long.")
        }
        cwd = (try? fields.decode(String.self, forKey: .cwd)).flatMap { isPossiblePath($0) ? $0 : nil }
        // All or none: with one of two left out, the other would look like the only one.
        workspaceRoots = (try? fields.decode([String].self, forKey: .workspaceRoots))
            .flatMap { $0.allSatisfy(isPossiblePath) ? $0 : nil }
    }
}

/// Whether macOS allows a path of this length.
private func isPossiblePath(_ path: String) -> Bool { path.utf8.count <= Int(PATH_MAX) }
