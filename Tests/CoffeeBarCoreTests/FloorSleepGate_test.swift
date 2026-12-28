// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import CoffeeBarCore

// The battery floor may put the Mac to sleep, and it must never do that to a
// person who is using it. Every expectation below is a literal: 300 s without
// input, a 60 s warning, 10 s to put it off after input, a 900 s postponement.

/// Asks once a second, as the countdown's own timer does, with nobody at the
/// Mac since `idleSince`. Returns the last answer.
@discardableResult
private func tick(_ gate: inout FloorSleepGate, from start: Int, through end: Int,
                  idleSince: TimeInterval) -> FloorSleepGate.Answer {
    var answer = FloorSleepGate.Answer.wait
    for now in start...end {
        answer = gate.evaluate(now: TimeInterval(now), inputAge: TimeInterval(now) - idleSince)
    }
    return answer
}

@Test func nobodyIsSleptBeforeFiveIdleMinutes() {
    var gate = FloorSleepGate()
    #expect(gate.evaluate(now: 1_000, inputAge: 0) == .wait)
    #expect(gate.evaluate(now: 1_000, inputAge: 299) == .wait)
    #expect(gate.evaluate(now: 1_001, inputAge: 300) == .warn(remaining: 60))
}

@Test func theWarningRunsSixtySecondsThenSleeps() {
    var gate = FloorSleepGate()
    #expect(tick(&gate, from: 1_000, through: 1_000, idleSince: 700) == .warn(remaining: 60))
    #expect(tick(&gate, from: 1_001, through: 1_059, idleSince: 700) == .warn(remaining: 1))
    #expect(gate.evaluate(now: 1_060, inputAge: 360) == .sleep)
}

@Test func anyInputDuringTheWarningCancelsIt() {
    var gate = FloorSleepGate()
    #expect(tick(&gate, from: 1_000, through: 1_029, idleSince: 600) == .warn(remaining: 31))
    #expect(gate.evaluate(now: 1_030, inputAge: 0.5) == .cancelled(closesIn: 10))
    // Not resumed where it stopped: the next one is a whole warning.
    #expect(gate.evaluate(now: 1_329, inputAge: 299.5) == .wait)
    #expect(gate.evaluate(now: 1_330, inputAge: 300.5) == .warn(remaining: 60))
}

@Test func inputInTheLastSecondStillCancels() {
    var gate = FloorSleepGate()
    #expect(tick(&gate, from: 1_000, through: 1_059, idleSince: 600) == .warn(remaining: 1))
    #expect(gate.evaluate(now: 1_060, inputAge: 0.2) == .cancelled(closesIn: 10))
}

@Test func aCancelledWarningStaysTenSecondsSoThatItsButtonCanBeClicked() {
    // Seen on a Mac on 2026-12-28: moving the pointer towards the button is input,
    // so the window went before the click.
    var gate = FloorSleepGate()
    #expect(tick(&gate, from: 1_000, through: 1_010, idleSince: 600) == .warn(remaining: 50))
    #expect(gate.evaluate(now: 1_011, inputAge: 0) == .cancelled(closesIn: 10))
    // The pointer goes on moving, and that does not start the ten seconds again.
    #expect(gate.evaluate(now: 1_016, inputAge: 0) == .cancelled(closesIn: 5))
    #expect(gate.evaluate(now: 1_020, inputAge: 0) == .cancelled(closesIn: 1))
    #expect(gate.evaluate(now: 1_021, inputAge: 0) == .wait)
    #expect(gate.evaluate(now: 1_022, inputAge: 0) == .wait)
}

@Test func theButtonWorksAfterTheWarningIsCancelled() {
    var gate = FloorSleepGate()
    #expect(gate.evaluate(now: 1_000, inputAge: 400) == .warn(remaining: 60))
    #expect(gate.evaluate(now: 1_001, inputAge: 0) == .cancelled(closesIn: 10))
    gate.postpone(at: 1_004)
    #expect(gate.evaluate(now: 1_005, inputAge: 0) == .wait, "the window stays after its button")
    #expect(gate.evaluate(now: 1_903, inputAge: 5_000) == .wait)
    #expect(gate.evaluate(now: 1_904, inputAge: 5_000) == .warn(remaining: 60))
}

@Test func whateverEndsAWarningEndsACancelledOne() {
    let endings: [(String, (inout FloorSleepGate) -> Void)] = [
        ("the floor no longer applies", { $0.end() }),
        ("the Mac woke", { $0.didWake(at: 1_002) }),
        ("the input cannot be read", { _ = $0.evaluate(now: 1_002, inputAge: nil) }),
    ]
    for (what, end) in endings {
        var gate = FloorSleepGate()
        #expect(gate.evaluate(now: 1_000, inputAge: 400) == .warn(remaining: 60))
        #expect(gate.evaluate(now: 1_001, inputAge: 0) == .cancelled(closesIn: 10))
        end(&gate)
        #expect(gate.evaluate(now: 1_003, inputAge: 0) == .wait, "the window stays although \(what)")
    }
}

@Test func anUnreadableInputAgeNeverSleeps() {
    for unreadable: TimeInterval? in [nil, .nan, -1, .infinity] {
        var gate = FloorSleepGate()
        #expect(gate.evaluate(now: 1_000, inputAge: unreadable) == .wait)
        #expect(tick(&gate, from: 1_001, through: 1_060, idleSince: 600) == .warn(remaining: 1))
        #expect(gate.evaluate(now: 1_061, inputAge: unreadable) == .wait,
                "slept on an input age of \(String(describing: unreadable))")
    }
}

@Test func aWakeStartsTheFiveMinutesAgain() {
    // The last input was before the Mac slept, hours ago. Named bug this
    // catches: the wake is read as idle time, so opening the lid of a Mac at
    // the floor puts it straight back to sleep.
    var gate = FloorSleepGate()
    gate.didWake(at: 1_000)
    #expect(gate.evaluate(now: 1_000, inputAge: 9_999) == .wait)
    #expect(gate.evaluate(now: 1_299, inputAge: 9_999) == .wait)
    #expect(gate.evaluate(now: 1_300, inputAge: 9_999) == .warn(remaining: 60))
}

@Test func aWakeDuringTheWarningDropsIt() {
    var gate = FloorSleepGate()
    #expect(gate.evaluate(now: 1_000, inputAge: 400) == .warn(remaining: 60))
    gate.didWake(at: 5_000)
    #expect(gate.evaluate(now: 5_000, inputAge: 4_400) == .wait)
}

@Test func aSleepDuringTheWarningIsNotCountedAsSilence() {
    // The lid closes at 30 s and opens two hours later. The countdown's timer
    // can fire before macOS reports the wake. Named bug this catches: two hours
    // read as an unanswered warning, so the Mac sleeps in the face of the
    // person who opened it.
    var gate = FloorSleepGate()
    #expect(tick(&gate, from: 1_000, through: 1_030, idleSince: 600) == .warn(remaining: 30))
    #expect(gate.evaluate(now: 8_230, inputAge: 7_630) == .wait)
    #expect(gate.evaluate(now: 8_529, inputAge: 7_929) == .wait)
    #expect(gate.evaluate(now: 8_530, inputAge: 7_930) == .warn(remaining: 60))
}

@Test func postponingHoldsForFifteenMinutes() {
    var gate = FloorSleepGate()
    #expect(gate.evaluate(now: 1_000, inputAge: 400) == .warn(remaining: 60))
    gate.postpone(at: 1_010)
    // An input age that never moves, so only the postponement can answer.
    #expect(gate.evaluate(now: 1_010, inputAge: 5_000) == .wait)
    #expect(gate.evaluate(now: 1_909, inputAge: 5_000) == .wait)
    #expect(gate.evaluate(now: 1_910, inputAge: 5_000) == .warn(remaining: 60))
}

@Test func aPostponementSurvivesTheChargeFlickering() {
    // The charge moves 15, 16, 15 around the floor. Named bug this catches: the
    // flicker ends the episode, and the user who asked for fifteen minutes is
    // warned again after one.
    var gate = FloorSleepGate()
    gate.postpone(at: 1_000)
    gate.end()
    #expect(gate.evaluate(now: 1_100, inputAge: 5_000) == .wait)
}

@Test func leavingTheFloorDropsTheWarning() {
    var gate = FloorSleepGate()
    #expect(gate.evaluate(now: 1_000, inputAge: 400) == .warn(remaining: 60))
    gate.end()
    #expect(gate.evaluate(now: 1_070, inputAge: 470) == .warn(remaining: 60),
            "a warning from before the charger was connected finished without being seen")
}

@Test func sleepIsAnsweredOnce() {
    // macOS can refuse the request. The next attempt is announced again.
    var gate = FloorSleepGate()
    #expect(tick(&gate, from: 1_000, through: 1_060, idleSince: 600) == .sleep)
    #expect(gate.evaluate(now: 1_061, inputAge: 461) == .warn(remaining: 60))
}
