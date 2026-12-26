// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarCore

// A directory name, a session id and a model name are all strings somebody else
// chose, and they end up on one line of a 260 pt panel.

@Test func aNameIsCutToWhatALineCanShow() {
    #expect(PrintableName.cut("coffee-bar [release-v020]") == "coffee-bar [release-v020]")
    #expect(PrintableName.cut("caf\u{E9} \u{1F1E8}\u{1F1F4} \u{65E5}\u{672C}") == "caf\u{E9} \u{1F1E8}\u{1F1F4} \u{65E5}\u{672C}")
    #expect(PrintableName.cut(String(repeating: "a", count: 65)) == String(repeating: "a", count: 64))
}

@Test func aNameKeepsNoCharacterThatMovesTheRest() {
    // A line break makes one row look like two, and a direction override makes
    // the time at the end of the row read backwards.
    #expect(PrintableName.cut("a\nb\tc\u{202E}d\u{2028}e\u{0}f") == "abcdef")
    for nothing in ["", "  ", "\n\t", "\u{200B}\u{202E}"] {
        #expect(PrintableName.cut(nothing) == nil)
    }
}

@Test func aNameOfManyMarksIsCutToo() throws {
    // A letter and every mark on it count as one character, so the limit alone
    // let through a line of a megabyte that looks like one letter.
    for mark in ["\u{301}", "\u{FE0F}", "\u{E0100}"] {
        let long = "b" + String(repeating: mark, count: 100_000)
        let kept = try #require(PrintableName.cut(long))
        #expect(kept.unicodeScalars.count == 256, "\(mark.unicodeScalars.map(\.value))")
        #expect(PrintableName.line("a " + long, longest: 140)?.unicodeScalars.count == 560)
    }
    // Sixty-four flags or letters with their accents apart are no such name.
    let accents = String(repeating: "e\u{301}", count: 64)
    #expect(PrintableName.cut(accents)?.unicodeScalars.count == 128)
}

@Test func aRowNameIsCutWhereverItComesFrom() throws {
    let long = String(repeating: "d", count: 300)
    func name(cwd: String?, id: String) -> String {
        SessionLabel.rowName(for: AgentSession(
            tool: .claudeCode, sessionID: id, cwd: cwd.map { URL(fileURLWithPath: $0) },
            repoName: nil, state: .working, stateEnteredAt: .distantPast,
            lastEventAt: .distantPast, attentionSince: nil, turnCount: 0))
    }
    let sixtyFour = String(repeating: "d", count: 64)
    #expect(name(cwd: "/Users/example/src/\(long)", id: "s1") == "claude \u{B7} \(sixtyFour)")
    #expect(name(cwd: nil, id: long) == "claude \u{B7} \(sixtyFour)")
    // A directory whose name shows nothing still leaves a row to act on.
    #expect(name(cwd: "/Users/example/\u{200B}", id: "s1") == "claude \u{B7} s1")
}
