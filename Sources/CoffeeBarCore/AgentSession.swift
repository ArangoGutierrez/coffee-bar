// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Which agent tool a session belongs to. Handoff §5.1.
public enum AgentTool: String, Codable, Sendable, CaseIterable {
    case claudeCode
    case codex
    case cursor
    case activityBridge

    /// Tools with a native hook file and a setup adapter.
    public static let hookTools: [AgentTool] = [.claudeCode, .codex, .cursor]
}

// MARK: - How a payload's origin is decided

/// Where a hook payload came from, and how coffee-bar knows.
///
/// **The invariant: the origin is a property of the SENDER, not of the payload.**
/// The user wires each agent tool separately, in that tool's own configuration
/// file, by pasting a command coffee-bar gives them. The sender therefore knows
/// the origin with certainty at the moment it posts. The bytes it posts do not
/// carry that certainty, and this project measured why.
///
/// **Three ways to decide the origin were weighed. Two were measured and
/// rejected.**
///
/// 1. **The event-name vocabulary.** Rejected: Codex CLI sends the SAME event
///    names as Claude Code — `SessionStart`, `PreToolUse`, `PostToolUse`,
///    `Stop`, `SessionEnd` — in the same `hook_event_name` envelope. The
///    vocabulary separates Cursor, whose names are camelCase, from the other
///    two. It cannot separate the pair that matters.
///
/// 2. **A discriminating key in the payload.** Rejected, by measurement against
///    the recorded corpus: the Codex `SessionEnd` payload's key set is a strict
///    SUBSET of the Claude Code `SessionEnd` payload's. `model` and `turn_id`,
///    the two keys that ARE Codex-only elsewhere, are both absent from exactly
///    that payload, and Claude Code's `prompt_id` is absent from its own
///    `SessionStart`. So no key is present on every payload of one tool and
///    absent from every payload of the other.
///    `noPayloadKeyCanTellCodexFromClaudeCode` re-runs that measurement on every
///    build.
///
///    One field in the recorded payloads DOES separate the two totally, on all
///    twelve. It is the path to the conversation transcript, and design §7
///    forbids reading it — `PrivacyBoundary_test.swift` turns red if any file
///    under `Sources/` so much as names that key. **The only total payload
///    discriminator that exists is one this product may not look at.** That is
///    what closes off sniffing for good, rather than merely making it awkward.
///
/// 3. **The sender declares it. CHOSEN.** The declaration rides on the ingest
///    endpoint the hook command posts to, because that command is authored by
///    coffee-bar and pasted per tool. It needs no shim binary, no rewriting of
///    the payload, and no second thing for the user to keep in step.
///
/// **Why the legacy path keeps meaning Claude Code.** `/event` is what every
/// hook already installed posts to, and `docs/QUICKSTART.md` still prints it.
/// Retagging those sessions on upgrade would be a silent regression for the only
/// users this product has, so the legacy path is Claude Code's endpoint rather
/// than a default applied to unknown paths.
///
/// **Unknown paths resolve to no tool at all.** A misidentified origin drives
/// the wrong state machine silently, which is the whole failure this mechanism
/// exists to prevent, so a path coffee-bar does not recognise is refused instead
/// of guessed at.
///
/// **What this does NOT defend against.** Design §4.1 already states that any
/// process running as this user can post to the socket. Such a process can also
/// choose the endpoint, so the declaration is trusted exactly as far as the
/// socket's own access control reaches — no further, and no less.
extension AgentTool {

    /// The ingest endpoint whose payloads belong to this tool.
    ///
    /// A `switch` with no `default`, so adding a case to `AgentTool` fails to
    /// compile here rather than silently inheriting another tool's endpoint.
    public var ingestEndpoint: String {
        switch self {
        case .claudeCode: return "/event"
        case .codex: return "/event/codex"
        case .cursor: return "/event/cursor"
        case .activityBridge: return "/event/activity"
        }
    }

    /// The tool that declared itself by posting to `endpoint`, or `nil`.
    ///
    /// Matched exactly. No trailing slash is tolerated and no query string is
    /// stripped, because the only client is a command this project authors and
    /// the user pastes verbatim. Leniency here would buy nothing and would widen
    /// what counts as a declaration.
    public static func declared(byEndpoint endpoint: String) -> AgentTool? {
        allCases.first { $0.ingestEndpoint == endpoint }
    }
}

/// The seven session states from handoff §5.1.
///
/// `awaitingPermission` and `awaitingInput` are the ATTENTION states: the agent
/// is blocked on the human. Whether a session holds the machine awake is not
/// readable from its state alone. `SessionHub.holds(_:under:)` decides it.
public enum SessionState: String, Codable, Sendable, CaseIterable {
    case starting
    case working
    case awaitingPermission
    case awaitingInput
    case done
    case failed
    case stale
}

/// One agent conversation. Handoff §5.1.
///
/// It keeps facts and no conclusions. `SessionHub.holds(_:under:)` is what reads
/// them.
public struct AgentSession: Identifiable, Codable, Equatable, Sendable {
    public let tool: AgentTool
    public let sessionID: String
    public internal(set) var cwd: URL?
    /// The first folder an event named. `cwd` follows every `cd` of the agent,
    /// and this one stays.
    public internal(set) var startFolder: URL?
    public internal(set) var repoName: String?
    /// The process that the events come from. Only the hook command names one,
    /// and not the `curl` line.
    public internal(set) var process: ProcIdentity?
    /// Whether a second event named it. A wrapper around the hook ends with the
    /// event, and the session must not end with it.
    public internal(set) var processIsConfirmed: Bool
    /// Another process that an event named since. The second event from it makes
    /// it `process`.
    public internal(set) var otherProcess: ProcIdentity?
    /// The process that worked last.
    var newestProcess: ProcIdentity?
    public internal(set) var state: SessionState
    public internal(set) var stateEnteredAt: Date
    public internal(set) var lastEventAt: Date

    /// `lastEventAt` on the clock that stops while the Mac sleeps. See `Moment`.
    public internal(set) var lastEventAwake: TimeInterval

    /// The tool calls that started and have not reported an end.
    ///
    /// A call is silent for its whole length, so this is what tells a long build
    /// from a dead agent.
    public internal(set) var openCalls: Set<String>

    /// The background tasks that the last finished turn reported.
    ///
    /// Kept beside the state, because a subagent sends events of its own and the
    /// state follows the newest one.
    public internal(set) var backgroundTasks: Int

    /// Whether `backgroundTasks` is older than the turn that ended last.
    ///
    /// A turn that ends in an error or with Esc lists no tasks, so the number
    /// left from the turn before may count work that is over.
    public internal(set) var backgroundIsGuess: Bool

    /// Whether the last turn has ended and no prompt has started another.
    ///
    /// The state cannot say it: a subagent in the background goes on calling
    /// tools after the turn, and that reads as work.
    var turnIsOver = false

    /// When a permission prompt appeared, while a call it may belong to is still
    /// open. Same clock as `lastEventAwake`.
    ///
    /// Nothing reports which call the prompt was for, or that somebody answered.
    public internal(set) var promptedAwake: TimeInterval?

    /// The open calls that a permission prompt can be about, each with the subagent that made
    /// it, or with no name for the agent that the user talks to.
    ///
    /// The call that runs a subagent is not in here. It asks for nothing and stays open for
    /// as long as the subagent works.
    var askable: [String: String] = [:]

    /// A permission prompt that may still be on the screen.
    struct Prompt: Codable, Equatable, Sendable {
        let since: Date
        /// When the newest one appeared, on the clock of `lastEventAwake`.
        let awake: TimeInterval
        /// Those of `askable` that it can be about. Nothing reports which of them it is.
        var calls: [String: String]
        /// Whether somebody has used the Mac since. That is no answer: to look at the panel
        /// is to use the Mac.
        var maybeAnswered = false
        /// Whether one of the calls went on since the last look at `maybeAnswered`. After
        /// input that is an answer, and without input it can be any other call.
        var hasMoved = false
    }

    /// Who waits, for the list. `promptedAwake` is for the hold, and input ends that one,
    /// because the call may be running since.
    var prompt: Prompt?

    public internal(set) var attentionSince: Date?
    public internal(set) var turnCount: Int

    /// How a turn came to its end.
    public enum TurnEnding: String, Codable, Sendable {
        case finished
        /// The user pressed Esc.
        case stopped
        /// An error of the service or of the agent.
        case failed
    }

    /// How the last turn ended. `nil` while a turn runs, and before the first one.
    ///
    /// All three leave the session in `awaitingInput`, and only the last one needs a person.
    public internal(set) var turnEnding: TurnEnding?

    /// When the turn began. `stateEnteredAt` starts again after every permission prompt.
    public internal(set) var turnBeganAt: Date?

    /// Keyed by (tool, sessionID) per §5.1 — two tools may use the same
    /// session id and must not merge.
    public var id: String { "\(tool.rawValue):\(sessionID)" }

    public init(tool: AgentTool, sessionID: String, cwd: URL?, startFolder: URL? = nil,
                repoName: String?, process: ProcIdentity? = nil, processIsConfirmed: Bool = false,
                state: SessionState, stateEnteredAt: Date, lastEventAt: Date, lastEventAwake: TimeInterval,
                openCalls: Set<String> = [], backgroundTasks: Int = 0,
                backgroundIsGuess: Bool = false, promptedAwake: TimeInterval? = nil, attentionSince: Date?,
                turnCount: Int) {
        self.tool = tool
        self.sessionID = sessionID
        self.cwd = cwd
        self.startFolder = startFolder
        self.repoName = repoName
        self.process = process
        self.processIsConfirmed = processIsConfirmed
        self.state = state
        self.stateEnteredAt = stateEnteredAt
        self.lastEventAt = lastEventAt
        self.lastEventAwake = lastEventAwake
        self.openCalls = openCalls
        self.backgroundTasks = backgroundTasks
        self.backgroundIsGuess = backgroundIsGuess
        self.promptedAwake = promptedAwake
        self.attentionSince = attentionSince
        self.turnCount = turnCount
    }

    /// Takes in that an event came from `named`.
    ///
    /// Two copies of an event may name two processes: the agent, and a wrapper
    /// that is another one every time. The one that comes back is the agent.
    mutating func note(_ named: ProcIdentity) {
        if named == process {
            processIsConfirmed = true
        } else if named == otherProcess {
            (process, otherProcess, processIsConfirmed) = (named, nil, true)
        } else if process == nil {
            process = named
        } else if processIsConfirmed || otherProcess == nil {
            otherProcess = named
        } else {
            (process, otherProcess) = (otherProcess, named)
        }
    }
}
