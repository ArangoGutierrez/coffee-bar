// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Turns hook events from any supported agent into `AgentSession` values.
///
/// A caseless enum of static functions, the shape `PowerBroker` uses: no I/O,
/// no clock, no stored state. `apply` is a pure function of
/// `(sessions, event, moment)`, so every transition tests from a recorded
/// payload with no socket and no Mac in the loop. The moment is a parameter for
/// that reason: a `Date()` read in here would make the result depend on when it
/// ran.
///
/// **Every transition below is driven by a payload under `Tests/Fixtures/`.**
/// Design §9: writing the state machine first and inventing payloads to match it
/// is the failure mode this project has already paid for. `PreCompact` is the one
/// `HookEventKind` with no recorded payload, and it maps to no state.
///
/// The tool a session belongs to arrives as a parameter, not as a guess about
/// the payload. `AgentTool.declared(byEndpoint:)` carries the reasoning and the
/// measurement that rejected the alternatives.
///
/// **There is no transition into `.failed`.** A turn that ends in an error is
/// one the user can continue, so it waits on them like any other. A session that
/// simply stops is retired by the limits in `StalePolicy`.
public enum SessionHub {

    static let terminalHistoryLimit = 256

    /// The most open calls kept for one session. The ids come from outside, and
    /// an agent runs a few dozen calls at once at most.
    static let openCallLimit = 256

    /// How long after one session ends the next one of the same process may open
    /// and still take over its background work. One hook follows the other.
    static let switchWindow: TimeInterval = 30

    /// How far apart two copies of one event can arrive. The plugin and the
    /// settings file may both send it, and the snippets give a hook this long.
    static let copyWindow: TimeInterval = 5

    /// Applies one event from `tool` and returns the new session list.
    ///
    /// Unknown events return the input unchanged, so an agent release that adds
    /// an event cannot mint a phantom session that holds the machine awake.
    ///
    /// **`tool` is a parameter and has no default.** It used to be the literal
    /// `.claudeCode`, written into `make` below, so every session was a Claude
    /// Code session whatever had sent the payload. A default would put that
    /// same defect back one level down: the origin has to be stated by whoever
    /// received the bytes, because that is the only layer that knows it. See
    /// `AgentTool.declared(byEndpoint:)` for how it is established and for the
    /// measurement that rules out reading it off the payload.
    public static func apply(from tool: AgentTool,
                             _ event: HookEvent,
                             to sessions: [AgentSession],
                             at moment: Moment) -> [AgentSession] {
        guard let transition = transition(for: event, from: tool) else {
            return compacted(sessions)
        }

        // Matched on (tool, sessionID) and never on position: two tools may use
        // the same session id and must not merge. Codex and Claude Code both use
        // plain UUIDs, so this is not hypothetical.
        var updated = sessions
        let index = updated.firstIndex {
            $0.tool == tool && $0.sessionID == event.sessionID
        } ?? updated.endIndex
        let isCopy = index < updated.endIndex && isSecondStart(transition, of: updated[index], at: moment)
        let left = transition.takesBackground && !isCopy ? takeBackground(of: tool, from: &updated, at: moment) : nil
        if index < updated.endIndex, isAnotherWindow(event, by: transition, than: updated[index]) {
            // It brings its own background work along and changes nothing else.
            if let left {
                updated[index].backgroundTasks += left.tasks
                updated[index].backgroundIsGuess = updated[index].backgroundIsGuess || left.isGuess
            }
            return compacted(updated)
        }
        if index < updated.endIndex {
            updated[index] = advance(updated[index], with: event, by: transition, at: moment)
        } else {
            updated.append(make(event, from: tool, by: transition, at: moment))
        }
        if let left {
            updated[index].backgroundTasks = left.tasks
            updated[index].backgroundIsGuess = left.isGuess
        }
        return compacted(updated)
    }

    /// Whether `event` opens or closes a conversation that another process works
    /// in, as `claude --resume` in a second window does.
    ///
    /// Only that process can say that its work is over, so the event is not even
    /// noted: an idle second window must not vouch for a call of the first one. A
    /// second window that worked last is the one that works.
    private static func isAnotherWindow(_ event: HookEvent, by transition: Transition,
                                        than session: AgentSession) -> Bool {
        guard transition.state == .starting || transition.state == .done,
              !session.state.isOver, session.processIsConfirmed,
              let process = event.process else { return false }
        return process != session.process && process != session.newestProcess
    }

    /// Whether this is the second copy of a start. It must not drop the work that
    /// the first one took over, nor take more.
    private static func isSecondStart(_ transition: Transition, of session: AgentSession, at moment: Moment) -> Bool {
        transition.state == .starting && session.state == .starting
            && moment.awake - session.lastEventAwake <= copyWindow
    }

    /// Takes the background work off the session of `tool` that gave way last.
    ///
    /// Only a change of session leaves a count on a session that is over, so the
    /// count itself is the mark.
    private static func takeBackground(of tool: AgentTool, from sessions: inout [AgentSession],
                                       at moment: Moment) -> (tasks: Int, isGuess: Bool)? {
        let gaveWay = sessions.indices.filter {
            sessions[$0].tool == tool && sessions[$0].state == .done
                && sessions[$0].backgroundTasks > 0
                && moment.awake - sessions[$0].lastEventAwake <= switchWindow
        }
        guard let last = gaveWay.max(by: {
            sessions[$0].lastEventAwake < sessions[$1].lastEventAwake
        }) else { return nil }
        let left = (sessions[last].backgroundTasks, sessions[last].backgroundIsGuess)
        sessions[last].backgroundTasks = 0
        sessions[last].backgroundIsGuess = false
        return left
    }

    static func compacted(_ sessions: [AgentSession]) -> [AgentSession] {
        let terminal = sessions.indices.filter { sessions[$0].state.isOver }
        guard terminal.count > terminalHistoryLimit else { return sessions }

        let retained = Set(terminal.sorted { left, right in
            let lhs = sessions[left].stateEnteredAt
            let rhs = sessions[right].stateEnteredAt
            if lhs != rhs { return lhs > rhs }
            let leftActivity = sessions[left].lastEventAt
            let rightActivity = sessions[right].lastEventAt
            return leftActivity == rightActivity
                ? left > right
                : leftActivity > rightActivity
        }.prefix(terminalHistoryLimit))

        return sessions.enumerated().compactMap { index, session in
            !session.state.isOver || retained.contains(index) ? session : nil
        }
    }

    /// What one event does to a session.
    private struct Transition {
        enum Calls { case unchanged, opens, closes, clears }
        enum Prompt { case unchanged, appears, answered }

        let state: SessionState
        /// The states that `state` does not replace. One that is over, or new,
        /// always gives way.
        var spares: Set<SessionState> = []
        var calls: Calls = .unchanged
        /// `nil` when the event says nothing about background tasks.
        var backgroundTasks: Int?
        /// The new half of a change of session.
        var takesBackground = false
        /// It ends a turn whose own end was lost, and says nothing about one that
        /// ended before.
        var isReminder = false
        var prompt: Prompt = .unchanged
        var startsTurn = false
        var ending: AgentSession.TurnEnding?
        /// Whether a subagent can stand at its prompt still, after an event that clears the
        /// calls. Only `Stop` can say no: a subagent that reports back starts a turn that
        /// nobody typed. Esc ends them all.
        var agentsMayGoOn = false
    }

    /// `nil` for an event that drives nothing, so an agent release that adds one
    /// cannot mint a phantom session that holds the machine awake.
    ///
    /// The name is resolved against the vocabulary of the tool that sent it, not
    /// against one merged enum. Cursor spells its start event `sessionStart` and
    /// Claude Code spells it `SessionStart`; merging the two would need one of
    /// them bent into the other's spelling, and a raw-value collision would then
    /// be a silent mis-route rather than a compile error.
    private static func transition(for event: HookEvent, from tool: AgentTool) -> Transition? {
        switch tool {
        case .claudeCode, .codex, .activityBridge:
            // One vocabulary, deliberately. Codex sends the same event names as
            // Claude Code, which is exactly why the origin cannot be read off
            // the payload — see `AgentTool.declared(byEndpoint:)`.
            return event.kind.flatMap { transition(for: $0, of: event) }
        case .cursor:
            return CursorEventKind(rawValue: event.hookEventName).map(transition(for:))
        }
    }

    /// The table in the v0.4.0 design, Part 1. `preCompact` maps to nothing: it is
    /// housekeeping, and it deliberately does not even refresh `lastEventAt`.
    ///
    /// `stopFailure` and `interrupt` leave the background count alone, because
    /// neither payload lists the tasks. `advance` marks the count as a guess.
    private static func transition(for kind: HookEventKind, of event: HookEvent) -> Transition? {
        switch kind {
        case .sessionStart:
            // A compaction sends one too, in the middle of a turn or at an idle
            // prompt, and changes nothing. Every other start waits for its first
            // prompt. After `/clear` and `/resume` that is the process that was
            // there before, with its background work still running.
            return event.source == "compact"
                ? Transition(state: .working, spares: SessionState.underWay)
                : Transition(state: .starting, calls: .clears, backgroundTasks: 0,
                             takesBackground: event.sessionSwitch != nil)
        case .userPromptSubmit:
            return Transition(state: .working, calls: .clears, startsTurn: true, agentsMayGoOn: true)
        case .preToolUse:
            return Transition(state: .working, calls: .opens)
        case .postToolUse, .postToolUseFailure, .permissionDenied:
            return Transition(state: .working, calls: .closes)
        case .stop:
            return Transition(state: .awaitingInput, calls: .clears,
                              backgroundTasks: event.runningBackgroundTasks, ending: .finished,
                              agentsMayGoOn: event.runsSubagent)
        case .stopFailure:
            return Transition(state: .awaitingInput, calls: .clears, ending: .failed, agentsMayGoOn: true)
        case .interrupt:
            return Transition(state: .awaitingInput, calls: .clears, ending: .stopped)
        case .notification:
            switch event.notification {
            case .permissionPrompt, .elicitationDialog, .elicitationURLDialog:
                return Transition(state: .awaitingPermission, prompt: .appears)
            case .elicitationResponse:
                // It can arrive after the turn has ended: each hook is its own
                // process.
                return Transition(state: .working,
                                  spares: SessionState.underWay.subtracting([.awaitingPermission]),
                                  prompt: .answered)
            case .idlePrompt:
                return Transition(state: .awaitingInput, calls: .clears, isReminder: true, agentsMayGoOn: true)
            case nil:
                return nil
            }
        case .sessionEnd:
            // `nil` leaves the count for the session that follows.
            return Transition(state: .done, calls: .clears,
                              backgroundTasks: event.sessionSwitch == nil ? 0 : nil)
        case .preCompact:
            return nil
        }
    }

    /// Cursor work events and turn signals. Cursor stop ends the agent turn;
    /// beforeSubmitPrompt starts the next user turn. These two event names follow
    /// the documented Cursor hook contract and have synthetic tests, not local
    /// captured payloads. No Cursor payload carries a call id, so none opens a
    /// call.
    private static func transition(for kind: CursorEventKind) -> Transition {
        switch kind {
        // Each hook is its own process, so a start may arrive after the prompt.
        case .sessionStart: return Transition(state: .starting, spares: SessionState.underWay)
        case .beforeSubmitPrompt, .beforeShellExecution, .afterShellExecution,
             .beforeReadFile, .afterFileEdit: return Transition(state: .working)
        case .stop: return Transition(state: .awaitingInput, ending: .finished)
        case .sessionEnd: return Transition(state: .done)
        }
    }

    private static func make(_ event: HookEvent, from tool: AgentTool,
                             by transition: Transition, at moment: Moment) -> AgentSession {
        // Built in a state no transition leads to, then advanced, so a session
        // first seen in the middle of its work gets the same treatment as any
        // other.
        let unseen = AgentSession(
            tool: tool, sessionID: event.sessionID, cwd: nil, repoName: nil,
            state: .failed, stateEnteredAt: moment.date, lastEventAt: moment.date,
            lastEventAwake: moment.awake, attentionSince: nil, turnCount: 0)
        return advance(unseen, with: event, by: transition, at: moment)
    }

    private static func advance(_ before: AgentSession, with event: HookEvent,
                                by transition: Transition, at moment: Moment) -> AgentSession {
        let state = transition.spares.contains(before.state) ? before.state : transition.state
        let changed = before.state != state
        var session = before
        session.state = state
        session.lastEventAt = moment.date
        session.lastEventAwake = moment.awake
        let isCopy = isSecondStart(transition, of: before, at: moment)
        let startsAfresh = before.state.isOver || (state == .starting && !isCopy)
        if startsAfresh {
            // It came back, and maybe in another process.
            (session.process, session.otherProcess, session.processIsConfirmed) = (nil, nil, false)
            session.newestProcess = nil
        }
        if let process = event.process {
            session.note(process)
            // The end of a turn and an idle prompt come from a window that waits.
            if transition.state == .working { session.newestProcess = process }
        }

        // Every recorded payload carries `cwd`, but the decoder allows it to be
        // absent, and an event without one must not blank the repository name
        // out of the attention list.
        if let cwd = event.cwd {
            let url = URL(fileURLWithPath: cwd, isDirectory: true)
            session.cwd = url
            if session.startFolder == nil { session.startFolder = url }
            session.repoName = url.lastPathComponent
        }

        if changed {
            session.stateEnteredAt = moment.date
            // Set on entry only, so the "waiting since" the panel orders by is
            // when the wait began, not when the newest event landed.
            session.attentionSince = SessionState.attentionStates.contains(state)
                ? moment.date : nil
            if state == .awaitingInput { session.turnCount += 1 }
        }

        // What is open then belongs to a subagent, and the count was reported.
        let isLate = transition.isReminder && before.turnIsOver
        if startsAfresh || transition.startsTurn { session.turnIsOver = false }
        if transition.state == .awaitingInput { session.turnIsOver = true }
        // Cursor's prompt does not start a turn in the sense above, and neither does the
        // first call where the prompt has no hook. With work in the background the call can
        // be that of a subagent, which starts nothing.
        let wasAtRest = before.state.isOver || before.state == .starting
            || (before.state == .awaitingInput && before.backgroundTasks == 0)
        if transition.startsTurn || (state == .working && wasAtRest) {
            (session.turnBeganAt, session.turnEnding) = (moment.date, nil)
        } else if startsAfresh {
            (session.turnBeganAt, session.turnEnding) = (nil, nil)
        }
        if let ending = transition.ending { session.turnEnding = ending }

        switch isLate ? .unchanged : transition.calls {
        case .unchanged: break
        case .opens:
            if let id = event.toolUseID, session.openCalls.count < openCallLimit {
                session.openCalls.insert(id)
                if !runsSubagent(event) { session.askable[id] = event.agentID ?? "" }
            }
        case .closes:
            if let id = event.toolUseID {
                session.openCalls.remove(id)
                session.askable[id] = nil
            }
        case .clears: (session.openCalls, session.askable) = ([], [:])
        }
        if let running = transition.backgroundTasks, !isCopy {
            session.backgroundTasks = running
            session.backgroundIsGuess = false
        } else if changed, !isLate, state == .awaitingInput, session.backgroundTasks > 0 {
            // A turn ended and did not say what it left running.
            session.backgroundIsGuess = true
        }
        switch transition.prompt {
        case .appears: session.promptedAwake = moment.awake
        case .answered: session.promptedAwake = nil
        // With no call open there is nothing left for the prompt to be about.
        case .unchanged: if session.openCalls.isEmpty { session.promptedAwake = nil }
        }
        session.prompt = prompt(of: session, with: event, by: transition, isLate: isLate, at: moment)
        return session
    }

    /// Whether this is the call of a tool that runs a subagent. The second is its older name.
    private static func runsSubagent(_ event: HookEvent) -> Bool {
        event.toolName == "Agent" || event.toolName == "Task"
    }

    /// The prompt that a session stands at after an event, which `session` has had.
    ///
    /// Nothing reports an answer. What tells it is that the agent goes on. Beside other calls
    /// that is not enough, and `expiring` looks for input too.
    private static func prompt(of session: AgentSession, with event: HookEvent, by transition: Transition,
                               isLate: Bool, at moment: Moment) -> AgentSession.Prompt? {
        switch transition.prompt {
        case .answered:
            return nil
        case .appears:
            // Two can stand in line, and the first one still waits then.
            let first = session.prompt.flatMap { $0.maybeAnswered ? nil : $0 }
            var calls = session.askable
            for (id, agent) in first?.calls ?? [:] where calls.count < openCallLimit { calls[id] = agent }
            return AgentSession.Prompt(since: first?.since ?? moment.date, awake: moment.awake, calls: calls)
        case .unchanged:
            break
        }
        guard var prompt = session.prompt else { return nil }
        let before = prompt.calls
        switch isLate ? .unchanged : transition.calls {
        case .unchanged:
            break
        case .opens:
            // One agent makes its next call after the answer, also where the call before was
            // refused and so reports no end. Another agent of the session says nothing, and
            // neither does the same call again, which the activity bridge sends.
            if event.toolUseID.map({ before[$0] == nil }) ?? true {
                prompt.calls = before.filter { $0.value != event.agentID ?? "" }
            }
        case .closes:
            if let id = event.toolUseID { prompt.calls[id] = nil }
        case .clears:
            prompt.calls = transition.agentsMayGoOn ? before.filter { !$0.value.isEmpty } : [:]
        }
        if prompt.calls != before { prompt.hasMoved = true }
        // A form of a server can belong to no call. The state says whether that one is up.
        return prompt.calls.isEmpty ? nil : prompt
    }
}

extension SessionState {
    /// The two states where the agent is blocked on the human.
    public static let attentionStates: Set<SessionState> = [.awaitingPermission,
                                                            .awaitingInput]

    /// Every state that is not over.
    static let underWay = Set(allCases.filter { !$0.isOver })

    /// Whether only a new event can bring the session back.
    var isOver: Bool {
        switch self {
        case .done, .failed, .stale: return true
        case .starting, .working, .awaitingPermission, .awaitingInput: return false
        }
    }
}
