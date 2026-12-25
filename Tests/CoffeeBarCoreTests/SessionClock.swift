// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import CoffeeBarCore

// Shorthands for a test in which the Mac never sleeps, so one date gives both
// clocks. A test about sleep builds its `Moment` by hand.

extension Moment {
    init(_ date: Date) {
        self.init(date: date, awake: date.timeIntervalSince1970)
    }
}

extension SessionHub {
    static func apply(from tool: AgentTool, _ event: HookEvent,
                      to sessions: [AgentSession], now: Date) -> [AgentSession] {
        apply(from: tool, event, to: sessions, at: Moment(now))
    }
}

extension AgentSession {
    init(tool: AgentTool, sessionID: String, cwd: URL?, repoName: String?,
         pid: pid_t?, state: SessionState, stateEnteredAt: Date, lastEventAt: Date,
         attentionSince: Date?, turnCount: Int) {
        self.init(tool: tool, sessionID: sessionID, cwd: cwd, repoName: repoName,
                  pid: pid, state: state, stateEnteredAt: stateEnteredAt,
                  lastEventAt: lastEventAt,
                  lastEventAwake: lastEventAt.timeIntervalSince1970,
                  attentionSince: attentionSince, turnCount: turnCount)
    }
}
