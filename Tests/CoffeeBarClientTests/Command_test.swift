// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import CoffeeBarCore
@testable import CoffeeBarClient

// MARK: - A length of time

@Test(arguments: [("90m", 5_400), ("1h30m", 5_400), ("2h", 7_200), ("4h", 14_400), ("300s", 300), ("1m", 60),
                  ("1h1m1s", 3_661)])
func aTimeIsReadAsItIsWritten(_ text: String, _ seconds: Int) throws {
    #expect(try HoldTime.seconds(text) == seconds)
}

@Test(arguments: ["2", "", "5h", "-1h", "59s", "4h1s", "m", "30m1h", "1h 30m", "1.5h", "2H", "2h30", "999999999999999999h", "٢h"])
func aTimeThatIsNoneSaysWhatIsAllowed(_ text: String) {
    #expect(throws: UsageProblem(words: "\"\(text)\" is no time to hold for. Write 90m, 2h or 1h30m, from 1m to 4h.")) {
        try HoldTime.seconds(text)
    }
}

@Test func whatIsLeftIsRoundedUp() {
    #expect([14_400, 4_801, 4_800, 3_600, 3_599, 61, 60, 1, 0].map(HoldTime.text) == [
        "4 h", "1 h 21 min", "1 h 20 min", "1 h", "1 h", "2 min", "1 min", "1 min", "1 min",
    ])
}

// MARK: - What was typed

private func parsed(_ line: String...) throws -> Command {
    try Command.parse(line, newID: { "made-up" }).0
}

@Test func aHoldIsReadInBothSpellings() throws {
    let full = Command.hold(try LeaseRequest(id: "b1", holder: "Claude Code", reason: "release build",
                                             seconds: 7_200, pid: 41))
    #expect(try parsed("hold", "--for", "2h", "--reason", "release build", "--id", "b1", "--pid", "41",
                       "--as", "Claude Code") == full)
    #expect(try parsed("hold", "--for=2h", "--reason=release build", "--id=b1", "--pid=41",
                       "--as=Claude Code") == full)
    #expect(try parsed("hold", "--for=1m", "--reason=a=b")
            == .hold(try LeaseRequest(id: "made-up", holder: "Command line", reason: "a=b", seconds: 60)))
}

@Test func theOtherCommandsAreReadToo() throws {
    #expect(try parsed("release", "b1") == .release(id: "b1"))
    #expect(try parsed("status") == .status(json: false))
    #expect(try parsed("status", "--json") == .status(json: true))
    #expect(try parsed("mcp") == .mcp)
    for help in [["help"], ["--help"], ["-h"], ["hold", "--help"], ["release", "-h"]] {
        #expect(try Command.parse(help).0 == .help)
    }
    #expect(try Command.parse(["status", "--socket", "/tmp/s"]).socket == "/tmp/s")
    #expect(try Command.parse(["status"]).socket == nil)
}

@Test func twoRequestsWithoutAnIDAreTwoRequests() throws {
    let ids = try (0..<2).map { _ in
        guard case .hold(let request) = try Command.parse(["hold", "--for=1m", "--reason=x"]).0 else { return "" }
        return request.id
    }
    #expect(ids[0] != ids[1] && ids[0].count == 8)
}

@Test(arguments: [
    ([], "say what to do."),
    (["keep"], "there is no command \"keep\"."),
    (["hold", "--reason=x"], "hold needs --for with a time."),
    (["hold", "--for=1h"], "hold needs --reason. The user sees it in the menu."),
    (["hold", "--for=1h", "--reason="], "The reason must say what the Mac has to stay awake for."),
    (["hold", "--for"], "--for needs a value."),
    (["hold", "--for=1h", "--reason=x", "--pid=0"], "\"0\" is no process number."),
    (["hold", "--for=1h", "--reason=x", "--pid=me"], "\"me\" is no process number."),
    (["hold", "--for=1h", "--reason=x", "--json"], "there is no option \"--json\" here."),
    (["hold", "2h"], "\"2h\" is one word too many."),
    (["release"], "release needs the id of a request."),
    (["release", "a", "b"], "\"b\" is one word too many."),
    (["status", "--json=yes"], "there is no option \"--json=yes\" here."),
] as [([String], String)])
func aMistakeIsNamed(_ line: [String], _ words: String) {
    #expect(throws: UsageProblem(words: words)) { try Command.parse(line) }
}

// MARK: - The words

private let now = Date(timeIntervalSince1970: 1_000_000)
/// A clock that shows the seconds since `now`.
private func seconds(_ date: Date) -> String { "+\(Int(date.timeIntervalSince(now)))" }

@Test func aGrantSaysUntilWhenAndWhatEndsItSooner() {
    let said = { (lid: Bool?) in
        Words.of(.granted(id: "b1", seconds: 600, lidCausesSleep: lid), at: now, clock: seconds)
    }
    let held = "The Mac is held awake until +600, unless the user or the battery floor ends that sooner. The id is b1."
    #expect(said(nil) == held)
    #expect(said(false) == held)
    #expect(said(true) == held + " Closing the lid still puts it to sleep.")
}

@Test func everyRefusalSaysWhatTheCallerCanDo() {
    func said(_ because: LeaseRefusal) -> String {
        switch because {
        case .paused: return Words.of(.refused(.paused, seconds: 1_200), at: now, clock: seconds)
        case .floor: return Words.of(.refused(.floor, charge: 12, floor: 15), at: now, clock: seconds)
        default: return Words.of(.refused(because), at: now, clock: seconds)
        }
    }
    #expect(LeaseRefusal.allCases.map(said) == [
        "Refused: the user has set coffee-bar to Off. Only the user can change that, in its menu.",
        "Refused: the user revoked a request, and new ones are refused until +1200. Do not ask again before then.",
        "Refused: coffee-bar cannot read the battery right now. Try again in a minute.",
        "Refused: the battery is at 12%, and coffee-bar lets go at 15%. Save the work now, or ask the user to connect power.",
        "Refused: there are as many requests as there can be. Release one that is no longer needed.",
        "Refused: macOS did not take the hold, so the Mac may sleep.",
    ])
}

@Test func theOtherAnswersHaveWordsToo() {
    #expect(Words.of(.released, at: now) == "Released.")
    #expect(Words.of(.unknown, at: now) == "There is no request with that id. It may have ended by itself.")
    #expect(Words.of(.invalid("The id is too long."), at: now) == "The id is too long.")
}

@Test func noTwoReasonsForSilenceReadAlike() {
    let said = Silence.allCases.map { Words.of($0) }
    #expect(Set(said).count == 4)
    #expect(Words.of(Silence.blocked).contains("sandbox"))
    #expect(Words.of(Silence.notRunning).contains("not running"))
    #expect(Words.of(Silence.otherVersion).contains("another version"))
}

private func status(holding: Bool = true, because: IngestStatus.Cause = .sessions, working: Int = 2,
                    power: IngestStatus.Power = .init(source: .battery, charge: 64, floor: 15),
                    work: HeavyWork = HeavyWork(memory: .normal, loadPerCore: 0.41, heat: .nominal),
                    lid: Bool? = true, leases: [IngestStatus.Request] = [], paused: Int? = nil) -> IngestStatus {
    IngestStatus(version: "t", intent: .auto, standing: .auto, holding: holding, because: because, working: working,
                 attention: 1, power: power, memoryPressure: .normal, heavyWork: work, lidCausesSleep: lid,
                 leases: leases, requestsPausedFor: paused, hookHealth: .wired, hooks: [:], listening: true)
}

@Test func theStatusReadsLikeThis() {
    let lease = IngestStatus.Request(id: "b1", holder: "Codex", reason: "release build", secondsLeft: 4_800)
    #expect(Words.of(status(leases: [lease])) == """
        The Mac is held awake: agents are working.
        Closing the lid puts it to sleep.
        Power: battery 64%. coffee-bar lets go at 15%.
        Room for heavy work: yes (load 0.41 per core).
        Agents: 2 working, 1 waiting for the user.
        Request b1 by Codex: release build, 1 h 20 min left.
        """)
    #expect(Words.of(status(holding: false, because: .nothingToDo, working: 0,
                            power: .init(source: .ac, charge: nil, floor: 15),
                            work: HeavyWork(memory: .critical, loadPerCore: 4, heat: .serious),
                            lid: nil, paused: 1_800)) == """
        The Mac may sleep when idle: no agent is working and none has asked.
        Power: mains.
        Room for heavy work: no, memory is short and every processor is busy and the Mac is hot and slows down \
        (load 4.00 per core).
        Agents: 0 working, 1 waiting for the user.
        The user revoked a request. New ones are refused for 30 min.
        """)
}

@Test func everyCauseHasItsOwnWords() {
    let said = IngestStatus.Cause.allCases.map { cause in
        Words.of(status(because: cause)).split(separator: "\n")[0]
    }
    #expect(Set(said).count == 8)
    #expect(Words.of(status(working: 1)).hasPrefix("The Mac is held awake: an agent is working.\n"))
    #expect(Words.of(status(lid: false)).contains("\nClosing the lid does not put it to sleep.\n"))
    #expect(Words.of(status(power: .init(source: .ac, charge: 80, floor: 15))).contains("\nPower: mains, battery 80%.\n"))
}
