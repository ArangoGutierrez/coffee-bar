// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One open session in the list of the panel: whom it waits for, and since when.
///
/// Every open session has exactly one row. One that is over has none, and neither has one
/// that nobody has prompted yet, unless it took over work of the session before.
public struct SessionRow: Equatable, Identifiable, Sendable {
    /// In the order of the panel.
    public enum Group: CaseIterable, Sendable { case waiting, working, done }

    /// What the group does not say.
    public enum Note: Equatable, Sendable {
        /// At a permission prompt, or at a form of an MCP server.
        case permission
        /// The same, and somebody has used the Mac since. The call that it asked about can
        /// be running, and nothing reports that.
        case maybeAnswered
        /// The turn ended with an error.
        case failed
        /// The user ended the turn.
        case stopped
        /// The turn is over, and work that it started goes on.
        case background
        /// Its turn is not over, and it has said nothing for so long that it no longer keeps
        /// the Mac awake.
        case silent
    }

    public let session: AgentSession
    public let group: Group
    public let note: Note?
    /// When the wait or the turn began, or when the turn was over.
    public let since: Date
    /// Whether and why it keeps the Mac awake.
    public let hold: SessionHold?

    public var id: String { session.id }

    /// Those that wait first and those that are done last. The longest wait and the longest
    /// turn come first, and the turn that ended last.
    ///
    /// Hand in sessions that `SessionHub.expiring` has judged at the same moment. It notes
    /// that a prompt may have been answered, which no event says.
    public static func rows(of sessions: [AgentSession], holds: [SessionHold]) -> [SessionRow] {
        let holds = Dictionary(holds.map { ($0.session.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = sessions.compactMap { row(of: $0, hold: holds[$0.id]) }
        return Group.allCases.flatMap { group in
            rows.filter { $0.group == group }.sorted {
                if $0.since != $1.since { return group == .done ? $0.since > $1.since : $0.since < $1.since }
                return $0.id < $1.id
            }
        }
    }

    private static func row(of session: AgentSession, hold: SessionHold?) -> SessionRow? {
        func row(_ group: Group, _ note: Note?, since: Date?) -> SessionRow {
            SessionRow(session: session, group: group, note: note, since: since ?? session.stateEnteredAt, hold: hold)
        }
        // Before the state, which follows the newest event, and that can be the end of another
        // call. Before the hold too, which names the longest reason only: next to a server of
        // an earlier turn that is never the prompt.
        if let prompt = session.prompt {
            return row(.waiting, prompt.maybeAnswered ? .maybeAnswered : .permission, since: prompt.since)
        }
        switch session.state {
        case .done, .failed, .stale:
            return nil
        case .starting:
            // Nobody has prompted it. After `/clear` it can have work of the session before.
            return hold == nil ? nil : row(.working, .background, since: nil)
        case .working:
            return row(.working, hold == nil ? .silent : nil, since: session.turnBeganAt)
        case .awaitingPermission:
            return row(.waiting, .permission, since: session.attentionSince)
        case .awaitingInput:
            if session.turnEnding == .failed { return row(.waiting, .failed, since: session.attentionSince) }
            if hold != nil { return row(.working, .background, since: session.turnBeganAt) }
            return row(.done, session.turnEnding == .stopped ? .stopped : nil, since: session.attentionSince)
        }
    }
}
