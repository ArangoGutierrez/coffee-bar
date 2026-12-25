// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What the Mac is like at the moment a session is judged.
public struct HoldConditions: Equatable, Sendable {
    /// Now, on the clock that stops while the Mac sleeps. See `Moment`.
    public let awake: TimeInterval
    public let powerSource: PowerSource
    /// `nil` when nobody can tell, and then nobody is assumed to be there.
    public let secondsSinceInput: TimeInterval?
    /// The tools whose hooks would say that the user interrupted a call.
    public let interruptsReported: Set<AgentTool>
    public let limits: StalePolicy

    public init(awake: TimeInterval, powerSource: PowerSource,
                secondsSinceInput: TimeInterval?, interruptsReported: Set<AgentTool>,
                limits: StalePolicy = .standard) {
        self.awake = awake
        self.powerSource = powerSource
        self.secondsSinceInput = secondsSinceInput
        self.interruptsReported = interruptsReported
        self.limits = limits
    }
}

/// One session that keeps the Mac awake, why, and for how much longer.
///
/// The decision, the panel and the expiry all read this one value, so a session
/// cannot hold the Mac without being shown or be shown without holding it.
public struct SessionHold: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// The agent is producing events, or text.
        case working
        /// A tool call started and has not reported its end.
        case toolCall
        /// The turn ended and left work running.
        case backgroundWork
        /// A permission prompt nobody has answered yet.
        case permissionPrompt
    }

    public let session: AgentSession
    public let reason: Reason
    /// Seconds since the last event of the session.
    public let silentFor: TimeInterval
    /// Seconds of silence left before the hold ends.
    public let remaining: TimeInterval
}

extension SessionHub {

    /// The sessions that hold the Mac awake now, in the order given.
    public static func holds(_ sessions: [AgentSession],
                             under conditions: HoldConditions) -> [SessionHold] {
        sessions.compactMap { hold(of: $0, under: conditions) }
    }

    /// Retires every session that has been silent too long to be alive.
    ///
    /// This has to run on a TIMER, not only when the next event arrives: an agent
    /// that dies sends nothing, so nothing would ever notice.
    /// `ServingModel.refresh()` is that timer.
    ///
    /// Retiring is final until the next event, so it asks a wider question than
    /// `holds` does. A job that lost its hold on battery is judged as if the
    /// charger were there, because it may be back in a minute. A session that
    /// waits on a person keeps its place in the list for `blockedTimeout`.
    public static func expiring(_ sessions: [AgentSession], at moment: Moment,
                                under conditions: HoldConditions) -> [AgentSession] {
        let onMains = HoldConditions(
            awake: moment.awake, powerSource: .ac,
            secondsSinceInput: conditions.secondsSinceInput,
            interruptsReported: conditions.interruptsReported, limits: conditions.limits)
        let updated = sessions.map { session in
            switch session.state {
            case .done, .failed, .stale:
                // Holds nothing already. Rewriting it would move
                // `stateEnteredAt` on every tick.
                return session
            case .starting, .working, .awaitingPermission, .awaitingInput:
                break
            }
            let waits = SessionState.attentionStates.contains(session.state)
                || session.promptedAwake != nil
            let silentFor = moment.awake - session.lastEventAwake
            guard hold(of: session, under: onMains) == nil,
                  !waits || silentFor >= conditions.limits.blockedTimeout
            else { return session }

            var retired = session
            retired.state = .stale
            retired.stateEnteredAt = moment.date
            retired.attentionSince = nil
            retired.openCalls = []
            retired.backgroundTasks = 0
            retired.promptedAwake = nil
            return retired
        }
        return compacted(updated)
    }

    /// The one rule. Every reason that applies has a limit on silence, and the
    /// longest limit decides.
    private static func hold(of session: AgentSession,
                             under conditions: HoldConditions) -> SessionHold? {
        let limits = conditions.limits
        var reasons: [(reason: SessionHold.Reason, limit: TimeInterval)] = []

        switch session.state {
        case .done, .failed, .stale: return nil
        case .starting, .working: reasons.append((.working, limits.workingTimeout))
        case .awaitingPermission: reasons.append((.permissionPrompt, limits.workingTimeout))
        case .awaitingInput: break
        }
        if session.backgroundTasks > 0 {
            // A server left running looks the same as a build, so a battery is
            // not spent on the difference. An unknown source gets the same care.
            reasons.append((.backgroundWork, conditions.powerSource == .ac
                            ? limits.backgroundTimeout : limits.backgroundTimeoutOnBattery))
        }
        if !session.openCalls.isEmpty, callsAreRunning(in: session, under: conditions) {
            reasons.append((.toolCall, conditions.interruptsReported.contains(session.tool)
                            ? limits.callTimeout : limits.unwatchedCallTimeout))
        }

        // `>=`, so that of two equal limits the later entry is the one named.
        var longest: (reason: SessionHold.Reason, limit: TimeInterval)?
        for next in reasons where next.limit >= (longest?.limit ?? 0) { longest = next }

        let silentFor = conditions.awake - session.lastEventAwake
        guard let longest, silentFor < longest.limit else { return nil }
        return SessionHold(session: session, reason: longest.reason,
                           silentFor: silentFor, remaining: longest.limit - silentFor)
    }

    /// Whether an open call can be running rather than waiting at a prompt.
    ///
    /// Nothing reports that a prompt was answered. If nobody has touched this Mac
    /// since it appeared, nobody here answered it. If somebody has, they may
    /// have.
    private static func callsAreRunning(in session: AgentSession,
                                        under conditions: HoldConditions) -> Bool {
        guard let prompted = session.promptedAwake else { return true }
        guard let idle = conditions.secondsSinceInput else { return false }
        return conditions.awake - idle > prompted
    }
}
