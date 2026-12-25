// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarCore

// The list answers "what is waiting on me". What is keeping this Mac awake is
// `SessionHub.holds`, in `SessionHold_test`.
//
// Every expectation below is a literal. Asserting against
// `SessionState.attentionStates` would be asserting the implementation against
// itself: it is what the implementation filters on.

private let t0 = Date(timeIntervalSince1970: 1_000_000)

private func session(_ state: SessionState,
                     id: String,
                     attentionSince: Date? = nil) -> AgentSession {
    AgentSession(tool: .claudeCode, sessionID: id, cwd: nil, repoName: nil,
                 pid: nil, state: state, stateEnteredAt: t0, lastEventAt: t0,
                 attentionSince: attentionSince, turnCount: 0)
}

/// One session per state, so a filter that lets an extra state through is
/// visible rather than merely unexercised.
private let oneOfEveryState = SessionState.allCases.map {
    session($0, id: $0.rawValue, attentionSince: t0)
}

// MARK: - What is waiting on the user

@Test func onlyTheAttentionStatesAppear() {
    // Named bug this catches: a list that shows every session it is handed.
    // `.done`, `.failed` and `.stale` are finished, and `.working` is not
    // blocked on anybody — putting any of them under "waiting on you" sends
    // the user to a terminal where nothing is waiting.
    let rows = AttentionList.rows(from: oneOfEveryState)

    #expect(rows.map(\.state).sorted { $0.rawValue < $1.rawValue }
            == [SessionState.awaitingInput, SessionState.awaitingPermission])
    #expect(rows.count == 2)
}

@Test func theLongestWaitComesFirst() {
    // The list exists to answer "what is waiting on me". The thing waiting
    // longest is the answer, so it goes at the top.
    let rows = AttentionList.rows(from: [
        session(.awaitingInput, id: "recent", attentionSince: t0.addingTimeInterval(500)),
        session(.awaitingPermission, id: "old", attentionSince: t0),
        session(.awaitingInput, id: "middle", attentionSince: t0.addingTimeInterval(100)),
    ])

    #expect(rows.map(\.sessionID) == ["old", "middle", "recent"])
}

@Test func theOrderIsTotalSoTiesDoNotShuffle() {
    // Named bug this catches: a sort with no tie-break. Two sessions blocked in
    // the same instant would then swap places between refreshes, under the
    // user's cursor, while every other check in this file stayed green.
    let rows = AttentionList.rows(from: [
        session(.awaitingInput, id: "zeta", attentionSince: t0),
        session(.awaitingInput, id: "alpha", attentionSince: t0),
    ])
    #expect(rows.map(\.sessionID) == ["alpha", "zeta"])

    let reversed = AttentionList.rows(from: [
        session(.awaitingInput, id: "alpha", attentionSince: t0),
        session(.awaitingInput, id: "zeta", attentionSince: t0),
    ])
    #expect(rows.map(\.sessionID) == reversed.map(\.sessionID),
            "input order changed the output order")
}

@Test func aSessionWithNoAttentionStampSortsLast() {
    // `attentionSince` is nil only for a session built before it entered an
    // attention state. It must not sort to the top as "waiting since forever".
    //
    // BOTH input orders, and that is not padding. The comparator has a separate
    // branch per side of the nil, and a two-element sort consults exactly one
    // of them — whichever the input order happens to ask about. Measured: with
    // the unstamped session first, breaking `case (nil, _?)` left this check
    // GREEN, because the sort never asked that question.
    let unstampedFirst = AttentionList.rows(from: [
        session(.awaitingInput, id: "unstamped", attentionSince: nil),
        session(.awaitingInput, id: "stamped", attentionSince: t0),
    ])
    #expect(unstampedFirst.map(\.sessionID) == ["stamped", "unstamped"])

    let stampedFirst = AttentionList.rows(from: [
        session(.awaitingInput, id: "stamped", attentionSince: t0),
        session(.awaitingInput, id: "unstamped", attentionSince: nil),
    ])
    #expect(stampedFirst.map(\.sessionID) == ["stamped", "unstamped"])
}

@Test func twoUnstampedSessionsStillHaveATotalOrder() {
    // The nil/nil pair is its own branch of the comparator, and the branch that
    // sorts nil last does not reach it. Named bug this catches: a `default`
    // that returns a constant, which leaves two unstamped sessions swapping
    // places on every refresh while `theOrderIsTotalSoTiesDoNotShuffle` — whose
    // sessions are both stamped — stays green.
    let rows = AttentionList.rows(from: [
        session(.awaitingInput, id: "zeta", attentionSince: nil),
        session(.awaitingInput, id: "alpha", attentionSince: nil),
    ])

    #expect(rows.map(\.sessionID) == ["alpha", "zeta"])
}

@Test func anEmptyInputGivesAnEmptyList() {
    #expect(AttentionList.rows(from: []).isEmpty)
}
