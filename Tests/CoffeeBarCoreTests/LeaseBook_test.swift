// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarCore

private func request(_ id: String = "a", for seconds: Int = 600, by holder: String = "Claude Code",
                     because reason: String = "release build") throws -> LeaseRequest {
    try LeaseRequest(id: id, holder: holder, reason: reason, seconds: seconds)
}

private func conditions(_ standing: UserIntent = .auto, _ source: PowerSource = .battery,
                        percent: Int? = 60, floor: Int = 15) -> LeaseConditions {
    LeaseConditions(standing: standing, source: source, percent: percent, floor: floor)
}

private let here = ProcIdentity(pid: 77, startedAtSeconds: 1_000, startedAtMicroseconds: 5)
private let other = ProcIdentity(pid: 78, startedAtSeconds: 1_000, startedAtMicroseconds: 5)

// MARK: - Asking

@Test func aLeaseLastsAsLongAsItWasAskedFor() throws {
    var book = LeaseBook()
    #expect(book.hold(try request(for: 600), process: here, under: conditions(), at: 100) == nil)
    #expect(book.leases == [Lease(id: "a", holder: "Claude Code", reason: "release build",
                                  ends: 700, process: here)])

    book.expire(at: 699.9, isGone: { _ in false })
    #expect(book.leases.count == 1)
    book.expire(at: 700, isGone: { _ in false })
    #expect(book.leases.isEmpty)
}

@Test func askingAgainExtendsALeaseAndNeverShortensIt() throws {
    var book = LeaseBook()
    _ = book.hold(try request(for: 600), process: here, under: conditions(), at: 0)
    _ = book.hold(try request(for: 900, because: "tests"), process: here, under: conditions(), at: 100)
    #expect(book.leases == [Lease(id: "a", holder: "Claude Code", reason: "tests",
                                  ends: 1_000, process: here)])

    // Somebody who asks for less has been told a later time already.
    _ = book.hold(try request(for: 60), process: nil, under: conditions(), at: 200)
    #expect(book.leases.map(\.ends) == [1_000])
}

@Test func anExtensionKeepsTheProcessThatTheLeaseEndsWith() throws {
    // Whoever extends names the id and may leave out the rest. The build it was
    // for is still what it waits for, and not the agent that asks again.
    var book = LeaseBook()
    _ = book.hold(try request(), process: here, under: conditions(), at: 0)
    #expect(book.hold(try request(for: 900), process: nil, caller: other, under: conditions(), at: 1) == nil)
    #expect(book.leases.map(\.process) == [here])
    #expect(book.leases.map(\.ends) == [901])

    // One that ends by time alone goes on doing so.
    _ = book.hold(try request("free"), process: nil, under: conditions(), at: 0)
    _ = book.hold(try request("free"), process: nil, caller: other, under: conditions(), at: 1)
    #expect(book.leases.last?.process == nil)
}

@Test func anotherProcessCannotTakeALeaseOver() throws {
    // Two scripts picked the id "build". The second is done after a minute, and
    // the Mac must not go to sleep under the first.
    var book = LeaseBook()
    _ = book.hold(try request("build", for: 14_400), process: here, under: conditions(), at: 0)
    let before = book
    #expect(book.hold(try request("build", for: 60), process: other, under: conditions(), at: 1) == .taken)
    #expect(book == before)
    book.expire(at: 2, isGone: { $0 == other })
    #expect(book.leases.map(\.id) == ["build"])

    // Nor may one that was promised for a time be tied to a process.
    _ = book.hold(try request("free"), process: nil, under: conditions(), at: 0)
    #expect(book.hold(try request("free"), process: other, under: conditions(), at: 1) == .taken)
}

@Test func aNewLeaseEndsWithTheProcessItNamesOrElseWithTheOneThatAsks() throws {
    var book = LeaseBook()
    _ = book.hold(try request("both"), process: here, caller: other, under: conditions(), at: 0)
    _ = book.hold(try request("caller"), process: nil, caller: other, under: conditions(), at: 0)
    #expect(book.leases.map(\.process) == [here, other])
}

@Test func whatANewRequestWouldBeToldIsKnownBeforehand() throws {
    var book = LeaseBook()
    #expect(book.refusal(under: conditions(), at: 0) == nil)
    #expect(book.refusal(under: conditions(.stop), at: 0) == .off)
    #expect(book.refusal(under: conditions(percent: 15), at: 0) == .floor)
    #expect(book.refusal(under: conditions(.auto, .unknown), at: 0) == .unknownPower)
    for index in 0..<16 { _ = book.hold(try request("id\(index)"), process: nil, under: conditions(), at: 0) }
    #expect(book.refusal(under: conditions(), at: 0) == .limit)
    book.revoke("id3", at: 0)
    #expect(book.refusal(under: conditions(), at: 1) == .paused)
}

@Test func offRefusesAndNothingElseIsLookedAt() throws {
    var book = LeaseBook()
    _ = book.hold(try request("z"), process: nil, under: conditions(), at: 0)
    book.revoke("z", at: 0)
    #expect(book.hold(try request(), process: nil, under: conditions(.stop, .unknown, percent: nil), at: 1) == .off)
    #expect(book.leases.isEmpty)
}

@Test func theFloorRefusesAtTheFloorAndNotAboveIt() throws {
    var book = LeaseBook()
    #expect(book.hold(try request(), process: nil, under: conditions(percent: 15), at: 0) == .floor)
    #expect(book.hold(try request(), process: nil, under: conditions(percent: 16), at: 0) == nil)
    // A charger decides, whatever the charge is.
    #expect(book.hold(try request("b"), process: nil, under: conditions(.auto, .ac, percent: 3), at: 0) == nil)
}

@Test func unknownPowerRefuses() throws {
    var book = LeaseBook()
    #expect(book.hold(try request(), process: nil, under: conditions(.auto, .unknown), at: 0) == .unknownPower)
    #expect(book.hold(try request(), process: nil, under: conditions(percent: nil), at: 0) == .unknownPower)
    // A desktop has no charge to report.
    #expect(book.hold(try request(), process: nil, under: conditions(.auto, .ac, percent: nil), at: 0) == nil)
}

@Test func sixteenLeasesFitAndTheSeventeenthIsRefused() throws {
    var book = LeaseBook()
    for index in 0..<16 {
        #expect(book.hold(try request("id\(index)"), process: nil, under: conditions(), at: 0) == nil)
    }
    #expect(book.hold(try request("one-more"), process: nil, under: conditions(), at: 0) == .limit)
    #expect(book.hold(try request("id3", for: 900), process: nil, under: conditions(), at: 0) == nil,
            "a full book must still extend what it has")
    #expect(book.leases.count == 16)
    #expect(book.leases[3].ends == 900)
}

// MARK: - Ending

@Test func releaseEndsOneLeaseAndSaysWhetherItWasThere() throws {
    var book = LeaseBook()
    for id in ["a", "b"] { _ = book.hold(try request(id), process: nil, under: conditions(), at: 0) }
    let first = book.release("a")
    #expect(book.leases.map(\.id) == ["b"])
    let second = book.release("a")
    #expect([first, second] == [true, false])
}

@Test func aLeaseEndsWithItsProcess() throws {
    var book = LeaseBook()
    _ = book.hold(try request("bound"), process: here, under: conditions(), at: 0)
    _ = book.hold(try request("free"), process: nil, under: conditions(), at: 0)
    book.expire(at: 1, isGone: { $0 == here })
    #expect(book.leases.map(\.id) == ["free"])
}

@Test func revokeEndsOneAndPausesEverybodyForAnHour() throws {
    var book = LeaseBook()
    for id in ["a", "b"] { _ = book.hold(try request(id), process: nil, under: conditions(), at: 0) }
    book.revoke("a", at: 100)
    #expect(book.leases.map(\.id) == ["b"])
    #expect(book.pausedUntil == 3_700)

    // The caller picks its own names, so a new one must not get around it, and
    // neither must an extension of what is left.
    #expect(book.hold(try request("new", by: "Codex"), process: nil, under: conditions(), at: 3_699) == .paused)
    #expect(book.hold(try request("b", for: 900), process: nil, under: conditions(), at: 200) == .paused)
    #expect(book.leases.map(\.ends) == [600])

    book.expire(at: 3_700, isGone: { _ in false })
    #expect(book.pausedUntil == nil)
    #expect(book.hold(try request("new"), process: nil, under: conditions(), at: 3_700) == nil)
}

@Test func aPauseThatIsOverRefusesNothingEvenBeforeTheNextTick() throws {
    var book = LeaseBook()
    _ = book.hold(try request("a"), process: nil, under: conditions(), at: 0)
    book.revoke("a", at: 0)
    #expect(book.hold(try request("b"), process: nil, under: conditions(), at: 3_600) == nil)
}

@Test func allowEndsThePause() throws {
    var book = LeaseBook()
    _ = book.hold(try request("a"), process: nil, under: conditions(), at: 0)
    book.revoke("a", at: 0)
    book.allow()
    #expect(book.hold(try request("a"), process: nil, under: conditions(), at: 1) == nil)
}

@Test func revokingWhatIsNotThereChangesNothing() throws {
    // The row can go away between the draw and the click. A pause nobody asked
    // for would then have no visible cause.
    var book = LeaseBook()
    _ = book.hold(try request("a"), process: nil, under: conditions(), at: 0)
    let before = book
    book.revoke("gone", at: 5)
    #expect(book == before)
}

@Test func endAllLeavesThePauseAlone() throws {
    var book = LeaseBook()
    for id in ["a", "b"] { _ = book.hold(try request(id), process: nil, under: conditions(), at: 0) }
    book.revoke("a", at: 0)
    book.endAll()
    #expect(book.leases.isEmpty)
    #expect(book.pausedUntil == 3_600)
}

// MARK: - What a request may say

@Test(arguments: [(59, false), (60, true), (14_400, true), (14_401, false), (-1, false)])
func aRequestIsForOneMinuteToFourHours(_ seconds: Int, _ fits: Bool) {
    #expect(((try? request(for: seconds)) != nil) == fits)
}

@Test func aReasonBecomesOnePrintableLine() throws {
    let dirty = "build\n\tthe \u{202E}release\u{0007}  now"
    #expect(try request(because: dirty).reason == "build the release now")
    let long = try request(because: String(repeating: "x", count: 200)).reason
    #expect(long == String(repeating: "x", count: 140))
}

@Test func aRequestWithoutAReasonAHolderOrAnIDIsRefused() {
    #expect(throws: LeaseProblem.self) { try request(because: " \n\u{200B} ") }
    #expect(throws: LeaseProblem.self) { try request(by: "") }
    #expect(throws: LeaseProblem.self) { try request("") }
    // Cutting an ID would answer about another lease than the one named.
    #expect(throws: LeaseProblem.self) { try request(String(repeating: "i", count: 65)) }
    // It stands in a line that other agents read, so it is a word and no text.
    for id in ["a\nb", "a b", "a\"b", "caf\u{E9}", "\u{65E5}", "b\u{301}"] {
        #expect(throws: LeaseProblem.self, "\(id)") { try request(id) }
    }
    #expect((try? request("Nightly_build-2.1")) != nil)
    #expect((try? request(String(repeating: "i", count: 64))) != nil)
}

@Test func aRequestFromTheWireGoesThroughTheSameCheck() throws {
    func decode(_ json: String) throws -> LeaseRequest {
        try JSONDecoder().decode(LeaseRequest.self, from: Data(json.utf8))
    }
    let good = try decode(#"{"id":"a","holder":"Codex","reason":"tests\nnow","seconds":60,"pid":9,"caller":8}"#)
    #expect(good == (try LeaseRequest(id: "a", holder: "Codex", reason: "tests now", seconds: 60, pid: 9, caller: 8)))
    #expect(throws: LeaseProblem.self) {
        try decode(#"{"id":"a","holder":"Codex","reason":"tests","seconds":60,"caller":0}"#)
    }
    #expect(throws: LeaseProblem.self) {
        try decode(#"{"id":"a","holder":"Codex","reason":"tests","seconds":20000}"#)
    }
    #expect(throws: LeaseProblem.self) {
        try decode(#"{"id":"a","holder":"Codex","reason":"tests","seconds":60,"pid":0}"#)
    }
}
