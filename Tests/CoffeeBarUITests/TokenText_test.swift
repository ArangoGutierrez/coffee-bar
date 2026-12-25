// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import CoffeeBarCore
import Foundation
import Testing
@testable import CoffeeBarUI

// What the panel, the details and Preferences say about tokens. The views only
// draw these, so every number and every sentence can be checked without one.

private let day = Day(year: 2026, month: 12, day: 25)

private func summary(_ tokens: [(AgentTool, String?, Int)] = [], cached: Int = 0,
                     battery: KeyValuePairs<String?, Double> = [:]) -> TokenSummary {
    var ledger = TokenLedger()
    func add(_ tool: AgentTool, _ kind: TokenKind, _ count: Int, _ repository: String?) {
        ledger.add(TokenSample(tool: tool, model: "m", kind: kind, source: nil, sessionID: nil, count: count),
                   repository: repository, on: day)
    }
    for (tool, repository, count) in tokens { add(tool, .input, count, repository) }
    add(.claudeCode, .cacheRead, cached, "coffee-bar")
    for (name, percent) in battery {
        ledger.addBattery(percent, to: name.map { .repository($0) } ?? .shared, on: day)
    }
    return ledger.summary(of: day...day)
}

@Test func largeCountsAreShortened() {
    let expected: KeyValuePairs = [
        0: "0", 999: "999", 1_000: "1.0 K", 28_434: "28.4 K", 999_949: "999.9 K",
        999_950: "1.00 M", 1_534_000: "1.53 M", 999_994_999: "999.99 M", 999_995_000: "1.00 B",
        12_340_000_000: "12.34 B",
    ]
    for (count, text) in expected { #expect(TokenText.short(count) == text) }
}

@Test func aSmallShareIsNotCalledNothing() {
    let expected: KeyValuePairs = [0.0: "0%", 0.01: "<1%", 0.99: "<1%", 1.0: "1%", 14.4: "14%", 14.5: "15%", 100: "100%"]
    for (percent, text) in expected { #expect(TokenText.percent(percent) == text) }
}

@Test func theFirstLineSaysHowMuchAndHowMuchWasCached() {
    #expect(TokenText.headline(summary([(.claudeCode, "a", 230_100)], cached: 1_303_900), isCounting: true)
            == "1.53 M tokens · cache read 85%")
    #expect(TokenText.headline(summary([(.claudeCode, "a", 1)]), isCounting: true)
            == "1 token · cache read 0%")
    #expect(TokenText.headline(summary(), isCounting: true) == "No tokens counted yet.")
    #expect(TokenText.headline(summary(), isCounting: false)
            == "Nothing is being counted. Preferences says why.")
}

@Test func theBatteryLineSaysWhileAndNotFor() {
    // The gauge measures the whole Mac, so a number beside a repository is no
    // price.
    #expect(TokenText.batteryLine(summary([(.claudeCode, "a", 5)])) == nil)
    #expect(TokenText.batteryLine(summary(battery: [nil: 3, "a": 11.2])) == "Battery used while working: 14%")
}

@Test func thePanelNamesThreeRepositoriesAndCodexApart() {
    let busy = summary([(.claudeCode, "coffee-bar", 1_100_000), (.claudeCode, nil, 320_000),
                        (.claudeCode, "other", 90_000), (.claudeCode, "fourth", 10_000), (.codex, nil, 110_000)],
                       battery: ["coffee-bar": 9, "other": 3, "fourth": 1])
    #expect(TokenText.panelRows(busy) == [
        TokenRow(name: "coffee-bar", tokens: "1.10 M", battery: "9%"),
        TokenRow(name: "Unknown repository", tokens: "320.0 K", battery: ""),
        TokenRow(name: "other", tokens: "90.0 K", battery: "3%"),
        TokenRow(name: "Codex, all", tokens: "110.0 K", battery: ""),
    ])
    #expect(TokenText.panelRows(summary()) == [])
}

@Test func theDetailsNameEveryRepositoryAndWhatIsShared() {
    let rows = TokenText.repositoryRows(summary([(.claudeCode, "a", 4), (.claudeCode, "b", 1)],
                                                battery: ["b": 0.2, "c": 7, nil: 2.6]))
    #expect(rows == [
        TokenRow(name: "a", tokens: "4", battery: ""),
        TokenRow(name: "b", tokens: "1", battery: "<1%"),
        TokenRow(name: "c", tokens: "", battery: "7%"),
        // Also one session whose folder nobody named.
        TokenRow(name: "Several, or unknown", tokens: "", battery: "3%"),
    ])
}

@Test func aRowIsReadOutWithWhatItsNumbersMean() {
    #expect(TokenRow(name: "a", tokens: "4", battery: "<1%").spoken == "a, 4 tokens, <1% of the battery")
    #expect(TokenRow(name: "a", tokens: "4", battery: "").spoken == "a, 4 tokens")
    #expect(TokenRow(name: "a", tokens: "", battery: "7%").spoken == "a, 7% of the battery")
    let tools = TokenText.toolRows(summary([(.claudeCode, nil, 7)]), claudeIsCounted: true, codexIsCounted: false)
    #expect(tools.map(\.spoken) == ["Claude Code, 7 tokens", "Codex, not counted", "Cursor, not reported locally"])
}

@Test func moreThanOneFullChargeIsExplained() {
    #expect(TokenText.batteryNote.contains("100% is one full charge"))
}

@Test func aToolThatReportsNothingIsNotShownAsZero() {
    let some = summary([(.claudeCode, "a", 1_534_201)])
    let english = Locale(identifier: "en_US")
    let rows = TokenText.toolRows(some, claudeIsCounted: true, codexIsCounted: true, locale: english)
    #expect(rows.map(\.name) == ["Claude Code", "Codex", "Cursor"])
    #expect(rows.map(\.tokens) == ["1,534,201", "none yet", "not reported locally"])
    #expect(rows.map(\.battery) == ["", "", ""])
    let off = TokenText.toolRows(summary([(.codex, nil, 7)]), claudeIsCounted: false, codexIsCounted: false, locale: english)
    #expect(off.map(\.tokens) == ["not counted", "7", "not reported locally"])
}

@Test func thePeriodsAreNamed() {
    #expect(TokenPeriod.allCases.map(\.title) == ["Today", "7 days", "90 days"])
}

// MARK: - Preferences

@Test func everyStateOfClaudeCodeIsExplained() {
    func say(_ wiring: TapWiring, last: String? = nil) -> String {
        TokenText.claudeState(wiring, lastCounted: last)
    }
    #expect(say(.notWired).contains("~/.claude/settings.json"))
    // The usual file has hooks in it and no env block.
    #expect(say(.notWired).contains("inside the braces that are there"))
    #expect(say(.wired).contains("No count has arrived since coffee-bar started"))
    #expect(say(.wired, last: "at 14:32").hasSuffix("The last count came at 14:32."))
    for (wiring, name) in [(TapWiring.incomplete(["OTEL_A", "OTEL_B"]), "OTEL_A, OTEL_B"),
                           (.foreign(["OTEL_A", "OTEL_B"]), "OTEL_A, OTEL_B"),
                           (.managed(["OTEL_A", "OTEL_B"]), "OTEL_A, OTEL_B"),
                           (.unreadable("managed-settings.json"), "managed-settings.json")] {
        #expect(say(wiring).contains(name), "\(wiring)")
        #expect(say(wiring).contains("not counted"), "\(wiring)")
    }
    #expect(say(.managed([])).contains("organisation"))
    #expect(say(.foreign([])).contains("one place"))
    #expect(say(.unreadable("")).hasPrefix("A settings file could not be read"))
    #expect(say(.ownUnreadable).hasPrefix("~/.claude/settings.json could not be read"))
    #expect(say(.ownUnreadable).contains("braces"), "a paste is what breaks it most often")
}

@Test func theTimeOfACountHasItsDayWhenThatIsNotToday() throws {
    // Named bug this catches: "The last count came at 14:32", said on Thursday
    // about Monday.
    let zone = try #require(TimeZone(identifier: "GMT")), locale = Locale(identifier: "en_GB")
    let noon = Date(timeIntervalSince1970: 1_798_200_000)   // 25 December 2026, 12:00
    func said(_ hoursAgo: Double) -> String {
        TokenText.time(of: noon - hoursAgo * 3_600, now: noon, zone: zone, locale: locale)
    }
    #expect(said(0.5) == "at 11:30")
    #expect(said(12) == "at 0:00")
    #expect(said(12.5) == "on 24 Dec at 23:30")
    #expect(said(24) == "on 24 Dec at 12:00")
}

@Test func theLinesAreOfferedOnlyWhereTheyWouldWork() {
    #expect(TokenText.offersClaudeLines(.notWired))
    #expect(TokenText.offersClaudeLines(.incomplete(["A"])))
    #expect(TokenText.offersClaudeLines(.ownUnreadable), "somebody who repairs a file needs what belongs in it")
    for other in [TapWiring.wired, .foreign(["A"]), .managed(["A"]), .unreadable("a")] {
        #expect(!TokenText.offersClaudeLines(other), "\(other)")
    }
}

@Test func theCodexSwitchSaysWhereItsNumbersGoOtherwise() {
    #expect(TokenText.codexNote.contains("OpenAI"))
    #expect(TokenText.codexNote.contains("instead"))
    #expect(TokenText.codexOffNote.contains("~/.codex/config.toml"))
}

@Test func everyStateOfTheCodexPortIsExplained() {
    #expect(TokenText.codexState(.opening, port: 8_788, lastCounted: nil) == "Opening port 8788.")
    let open = TokenText.codexState(.open, port: 9_000, lastCounted: nil)
    #expect(open?.contains("9000") == true)
    // Pasted above the user's own keys, the table swallows them. Pasted twice,
    // or beside a table that is there, Codex does not start.
    #expect(open?.contains("at the end of ~/.codex/config.toml") == true)
    #expect(open?.contains("change only its metrics_exporter line") == true)
    #expect(open?.contains("since coffee-bar started") == true)
    #expect(TokenText.portTaken(9_000).contains("replace the metrics_exporter line"))
    #expect(TokenText.codexState(.open, port: 9_000, lastCounted: "at 14:32")?.hasSuffix("came at 14:32.") == true)
    // The advisory above it says what happened, and once is enough.
    #expect(TokenText.codexState(.failed(.portTaken), port: 9_000, lastCounted: nil) == nil)
    #expect(TokenText.codexState(.closed, port: 9_000, lastCounted: nil) == nil)
}

@Test func whatIsKeptNamesTheBatteryToo() {
    // Turning on Codex alone also keeps where the other agents worked.
    #expect(TokenText.whatIsKept.contains("battery"))
    #expect(TokenText.whatIsKept.contains("every agent"))
}

@MainActor
@Test func theSecretIsMarkedForClipboardManagers() {
    let board = NSPasteboard(name: .init("cb-test-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    TokenPreferences.copy("lines", isSecret: true, to: board)
    #expect(board.string(forType: .string) == "lines")
    #expect(board.types?.contains(concealed) == true)
    TokenPreferences.copy("more", isSecret: false, to: board)
    #expect(board.string(forType: .string) == "more")
    #expect(board.types?.contains(concealed) == false)
}

@Test func theQuestionBeforeDeletingSaysWhatGoes() {
    #expect(TokenText.deleteQuestion(isCounting: true).contains("90 days"))
    #expect(TokenText.deleteQuestion(isCounting: true).contains("cannot be undone"))
    #expect(TokenText.deleteQuestion(isCounting: true).hasSuffix("Counting goes on."))
    #expect(TokenText.deleteQuestion(isCounting: false).hasSuffix("It cannot be undone."))
}
