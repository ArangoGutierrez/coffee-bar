// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What is waiting on the user.
///
/// It lives here rather than in the view, so it tests with no SwiftUI and no Mac.
/// What is keeping the Mac awake is the other question the panel asks, and
/// `SessionHub.holds(_:under:)` answers that one.
///
/// Design §10.3 leaves the contents and the ordering of the attention list
/// OPEN. This is the provisional answer: the two attention states only,
/// longest wait first.
public enum AttentionList {

    /// The sessions blocked on the human, longest wait first.
    public static func rows(from sessions: [AgentSession]) -> [AgentSession] {
        sessions
            .filter { SessionState.attentionStates.contains($0.state) }
            .sorted { left, right in
                // A TOTAL order. `sorted` is not documented as stable in Swift,
                // so without the `id` tie-break two sessions blocked in the same
                // instant may swap places on every refresh, under the user's
                // cursor.
                //
                // `nil` sorts LAST: an unstamped session is not "waiting since
                // the beginning of time". The final branch carries both the
                // equal-date pair and the nil/nil pair, so neither escapes the
                // tie-break.
                switch (left.attentionSince, right.attentionSince) {
                case let (l?, r?) where l != r: return l < r
                case (nil, _?): return false
                case (_?, nil): return true
                default: return left.id < right.id
                }
            }
    }
}
