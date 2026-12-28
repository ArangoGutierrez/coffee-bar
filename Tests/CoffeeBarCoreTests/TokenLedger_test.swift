// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarCore

// What is kept about tokens, for how long, and how it is added up.

private let day = Day(year: 2026, month: 12, day: 25)

private func sample(_ kind: TokenKind = .output, _ count: Int = 10, model: String = "haiku",
                    tool: AgentTool = .claudeCode, source: String? = "main") -> TokenSample {
    TokenSample(tool: tool, model: model, kind: kind, source: source,
                sessionID: "SESSION-ID", count: count)
}

private func ledger(_ fill: (inout TokenLedger) -> Void) -> TokenLedger {
    var ledger = TokenLedger()
    fill(&ledger)
    return ledger
}

// MARK: - Days

@Test func aDayIsTheOneOnTheWallOfTheUser() throws {
    // 23:30 UTC on the 25th is already the 26th in Berlin and still the 25th in
    // New York.
    let late = try #require(ISO8601DateFormatter().date(from: "2026-12-25T23:30:00Z"))
    let zone = { try #require(TimeZone(identifier: $0)) }
    #expect(Day(late, in: try zone("Europe/Berlin")).text == "2026-12-26")
    #expect(Day(late, in: try zone("America/New_York")).text == "2026-12-25")
}

@Test func daysCountAcrossMonthsAndYears() {
    #expect(day.adding(-90).text == "2026-09-26")
    #expect(day.adding(7).text == "2027-01-01")
    #expect(Day(year: 2028, month: 2, day: 28).adding(1).text == "2028-02-29")
    #expect(Day(year: 2026, month: 9, day: 30) < Day(year: 2026, month: 10, day: 1))
}

// MARK: - Adding up

@Test func countsOfOneRowAddUpAndTheRestStaysApart() {
    let out = ledger {
        $0.add(sample(.output, 10), repository: "a", on: day)
        $0.add(sample(.output, 5), repository: "a", on: day)
        $0.add(sample(.input, 1), repository: "a", on: day)
        $0.add(sample(.output, 100), repository: "b", on: day)
        $0.add(sample(.output, 1_000, model: "opus"), repository: "a", on: day)
        $0.add(sample(.output, 10_000), repository: "a", on: day.adding(1))
        $0.add(sample(.output, 100_000, tool: .codex), repository: "b", on: day)
    }
    #expect(out.rows.count == 6)
    let today = out.summary(of: day...day)
    #expect(today.total == 101_116)
    #expect(today.repositories == [
        .init(name: "b", tokens: 100_100, batteryPercent: 0),
        .init(name: "a", tokens: 1_016, batteryPercent: 0),
    ])
    #expect(today.tokens[.codex] == 100_000)
    #expect(today.tokens[.claudeCode] == 1_116)
    #expect(today.tokens[.cursor] == nil, "nothing reported is not the same as 0")
    #expect(out.summary(of: day...day.adding(1)).total == 111_116)
}

@Test func workWithoutAKnownRepositoryIsStillCounted() {
    let out = ledger { $0.add(sample(.output, 7), repository: nil, on: day) }.summary(of: day...day)
    #expect(out.total == 7)
    #expect(out.repositories == [.init(name: nil, tokens: 7, batteryPercent: 0)])
}

@Test func theCacheShareIsOfEverythingTheModelRead() throws {
    let out = ledger {
        $0.add(sample(.input, 50), repository: "a", on: day)
        $0.add(sample(.cacheWrite, 100), repository: "a", on: day)
        $0.add(sample(.cacheRead, 850), repository: "a", on: day)
        $0.add(sample(.output, 9_999), repository: "a", on: day)
    }.summary(of: day...day)
    #expect(try #require(out.cacheReadShare) == 0.85)
    let silent = ledger { $0.add(sample(.output, 3), repository: "a", on: day) }
    #expect(silent.summary(of: day...day).cacheReadShare == nil)
}

@Test func batteryIsKeptPerRepositoryAndForTheRest() {
    let out = ledger {
        $0.addBattery(1.5, to: .repository("a"), on: day)
        $0.addBattery(0.5, to: .repository("a"), on: day)
        $0.addBattery(4, to: .shared, on: day)
        $0.add(sample(.output, 3), repository: "b", on: day)
    }.summary(of: day...day)
    #expect(out.batteryPercent == 6)
    #expect(out.sharedBatteryPercent == 4)
    // The one with tokens first, and the one that only used battery is there.
    #expect(out.repositories == [.init(name: "b", tokens: 3, batteryPercent: 0),
                                 .init(name: "a", tokens: 0, batteryPercent: 2)])
}

@Test(arguments: [-1, 0, .nan, .infinity])
func aBatteryAmountThatCannotBeRightIsDropped(_ percent: Double) {
    #expect(ledger { $0.addBattery(percent, to: .shared, on: day) } == TokenLedger())
}

// MARK: - Limits

@Test func ninetyDaysAreKept() {
    var out = ledger {
        for back in [0, 89, 90, 400] {
            $0.add(sample(.output, 1), repository: "a", on: day.adding(-back))
            $0.addBattery(1, to: .shared, on: day.adding(-back))
        }
    }
    out.prune(today: day)
    #expect(out.rows.map(\.day) == [day.adding(-89), day])
    #expect(out.battery.map(\.day) == [day.adding(-89), day])
}

@Test func aFloodOfNewNamesStaysBoundedAndTheTotalRight() {
    // Any process of this user can write to the socket and invent names.
    let out = ledger {
        for index in 0..<5_000 {
            $0.add(sample(.output, 1, model: "m\(index)"), repository: "r\(index)", on: day)
            $0.addBattery(0.001, to: .repository("r\(index)"), on: day)
        }
        $0.add(sample(.output, 1, model: "m0"), repository: "r0", on: day)
    }
    #expect(out.rows.count <= 420)
    #expect(out.battery.count <= 101)
    #expect(out.rows.contains { $0.model == "other" && $0.repository == nil })
    let today = out.summary(of: day...day)
    #expect(today.total == 5_001)
    #expect(abs(today.batteryPercent - 5) < 0.0001)
}

@Test func theLimitOfADayHoldsAfterItIsReadBackAndPruned() throws {
    // The rows of a day are counted beside the rows, so the two must not part.
    var full = ledger {
        for index in 0..<TokenLedger.mostRows {
            $0.add(sample(.output, 1, model: "m\(index)"), repository: "a", on: day)
            $0.add(sample(.output, 1, model: "m\(index)"), repository: "a", on: day.adding(-89))
        }
    }
    #expect(full.rows.count == 2 * TokenLedger.mostRows)
    full.prune(today: day.adding(1))
    var back = try JSONDecoder().decode(TokenLedger.self, from: JSONEncoder().encode(full))
    #expect(back == full)
    back.add(sample(.output, 1, model: "new"), repository: "a", on: day)
    #expect(back.rows.count == TokenLedger.mostRows + 1)
    #expect(back.rows.contains { $0.model == "other" && $0.repository == nil })
    // The day that was forgotten starts from nothing.
    back.add(sample(.output, 1, model: "new"), repository: "a", on: day.adding(-89))
    #expect(back.rows.contains { $0.model == "new" && $0.repository == "a" })
}

@Test func anInventedNameCostsNoLookAtEveryRow() {
    // Named bug this catches: each new name past the limit of the day counted all
    // the rows of 90 days again, on the main thread, which also enforces the
    // battery floor. 20,000 names took 5.4 s that way and take 0.06 s now.
    var out = ledger {
        for back in 0..<90 {
            for index in 0..<(back == 0 ? TokenLedger.mostRows : 100) {
                $0.add(sample(.output, 1, model: "m\(index)"), repository: "a", on: day.adding(-back))
            }
        }
    }
    let took = ContinuousClock().measure {
        for index in 0..<20_000 { out.add(sample(.output, 1, model: "x\(index)"), repository: "a", on: day) }
    }
    #expect(took < .seconds(2), "\(took)")
    #expect(out.rows.count == TokenLedger.mostRows + 89 * 100 + 1)
}

@Test func aFullCounterStaysFull() {
    let out = ledger {
        $0.add(sample(.output, .max), repository: "a", on: day)
        $0.add(sample(.output, 1), repository: "a", on: day)
        $0.add(sample(.input, 1), repository: "a", on: day)
    }
    #expect(out.summary(of: day...day).total == .max)
}

// MARK: - On disk

@Test func theFileCarriesNoSession() throws {
    let out = ledger {
        $0.add(sample(), repository: "a", on: day)
        $0.addBattery(1, to: .repository("a"), on: day)
    }
    let json = String(decoding: try JSONEncoder().encode(out), as: UTF8.self)
    #expect(!json.contains("SESSION-ID"))
    #expect(json.contains(#""2026-12-25""#))
    #expect(try JSONDecoder().decode(TokenLedger.self, from: Data(json.utf8)) == out)
}

@Test(arguments: [
    #"{"version":2,"rows":[],"battery":[]}"#,
    #"{"rows":[],"battery":[]}"#,
    #"{"version":1,"rows":[{"day":"2026-13-40","tool":"codex","model":"m","kind":"input","tokens":1}],"battery":[]}"#,
    #"{"version":1,"rows":[{"day":"2026-12-25","tool":"codex","model":"m","kind":"input","tokens":-1}],"battery":[]}"#,
    #"{"version":1,"rows":[],"battery":[{"day":"2026-12-25","percent":-3}]}"#,
])
func aFileThisVersionCannotTrustIsRefused(_ json: String) {
    #expect(throws: (any Error).self) {
        try JSONDecoder().decode(TokenLedger.self, from: Data(json.utf8))
    }
}

@Test func theTableOpensInASpreadsheetAsText() {
    let out = ledger {
        $0.add(sample(.cacheRead, 12), repository: "coffee-bar", on: day)
        $0.add(sample(.output, 3, model: "a,\"b\""), repository: "=HYPERLINK(1)", on: day)
        $0.add(sample(.input, 4, model: "gpt", tool: .codex, source: nil), repository: nil, on: day.adding(-1))
        $0.addBattery(1.25, to: .repository("coffee-bar"), on: day)
        $0.addBattery(2, to: .shared, on: day)
    }
    // A cell that starts like a formula is run by a spreadsheet, so it gets a
    // leading quote mark.
    #expect(out.csv == """
        day,tool,repository,model,source,type,tokens,battery_percent
        2026-12-24,codex,,gpt,,input,4,
        2026-12-25,claudeCode,'=HYPERLINK(1),"a,""b""\",main,output,3,
        2026-12-25,claudeCode,coffee-bar,haiku,main,cacheRead,12,
        2026-12-25,,coffee-bar,,,,,1.25
        2026-12-25,,(several or unknown),,,,,2.00

        """)
}
