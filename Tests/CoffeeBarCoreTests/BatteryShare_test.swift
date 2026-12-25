// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarCore

// Whose day the battery that was just lost belongs to. The gauge measures the
// whole Mac, so this can say what the battery lost while a repository worked,
// and not what the repository used.

private func fall(from first: Int, to second: Int, full: (Int, Int) = (7_500, 7_500),
                  source: (PowerSource, PowerSource) = (.battery, .battery),
                  working: ([String?], [String?]) = (["a"], ["a"]),
                  apart seconds: TimeInterval = 30) -> BatteryShare.Loss? {
    var share = BatteryShare()
    let start = share.sample(charge: BatteryCharge(raw: first, full: full.0), source: source.0,
                             working: working.0, at: 1_000)
    #expect(start == nil, "one reading says nothing")
    return share.sample(charge: BatteryCharge(raw: second, full: full.1), source: source.1,
                        working: working.1, at: 1_000 + seconds)
}

@Test func aFallBelongsToTheOneRepositoryThatWorked() {
    #expect(fall(from: 3_140, to: 3_065) == .init(percent: 1, owner: .repository("a")))
    // Two sessions of one repository are one repository.
    #expect(fall(from: 3_140, to: 3_065, working: (["a", "a"], ["a"]))
            == .init(percent: 1, owner: .repository("a")))
}

@Test func aFallNobodyCanBeNamedForIsShared() {
    #expect(fall(from: 3_140, to: 3_065, working: (["a", "b"], ["a"]))?.owner == .shared)
    #expect(fall(from: 3_140, to: 3_065, working: (["a", nil], ["a"]))?.owner == .shared)
    #expect(fall(from: 3_140, to: 3_065, working: ([nil], [nil]))?.owner == .shared)
}

@Test func theOneWhoWorkedBeforeTheReadingIsTheOneItIsAbout() {
    #expect(fall(from: 3_140, to: 3_065, working: (["a"], ["b"]))?.owner == .repository("a"))
    #expect(fall(from: 3_140, to: 3_065, working: ([], ["b"])) == nil)
}

@Test func whatIsNotAFallWhileWorkingOnBatteryIsNotCounted() {
    #expect(fall(from: 3_140, to: 3_140) == nil)
    #expect(fall(from: 3_140, to: 3_200) == nil)
    #expect(fall(from: 3_140, to: 3_065, source: (.ac, .ac)) == nil)
    #expect(fall(from: 3_140, to: 3_065, source: (.ac, .battery)) == nil)
    #expect(fall(from: 3_140, to: 3_065, source: (.battery, .ac)) == nil)
    #expect(fall(from: 3_140, to: 3_065, source: (.battery, .unknown)) == nil)
}

@Test func theGaugeMayCorrectItsFullCharge() {
    // It moves by a few mAh on its own. Measured on 2026-12-25: 7,552, then
    // 7,549 nineteen minutes later.
    #expect(fall(from: 3_140, to: 3_065, full: (7_503, 7_500))
            == .init(percent: 1, owner: .repository("a")))
}

@Test func aNightInBetweenIsNotWork() {
    // The clock counts sleep, and the ticks are 30 s apart.
    #expect(fall(from: 3_140, to: 3_065, apart: 300) != nil)
    #expect(fall(from: 3_140, to: 3_065, apart: 301) == nil)
}

@Test func aReadingThatCannotBeRightIsDropped() {
    #expect(fall(from: 3_140, to: 100) == nil, "40 percent in 30 seconds")
    #expect(fall(from: 3_140, to: 3_065, full: (7_500, 0)) == nil)
    var share = BatteryShare()
    #expect(share.sample(charge: nil, source: .battery, working: ["a"], at: 0) == nil)
    #expect(share.sample(charge: BatteryCharge(raw: 3_000, full: 7_500), source: .battery,
                         working: ["a"], at: 30) == nil)
}

@Test func everyFallIsCountedOnce() {
    var share = BatteryShare(), total = 0.0
    for (index, raw) in [3_000, 3_000, 2_925, 2_925, 2_850].enumerated() {
        total += share.sample(charge: BatteryCharge(raw: raw, full: 7_500), source: .battery,
                              working: ["a"], at: Double(index) * 30)?.percent ?? 0
    }
    #expect(total == 2)
}

@Test func aWorktreeIsItsRepository() {
    func name(_ path: String) -> String? {
        SessionLabel.repository(for: URL(fileURLWithPath: path, isDirectory: true), home: "/Users/u")
    }
    #expect(name("/Users/u/src/coffee-bar") == "coffee-bar")
    #expect(name("/Users/u/src/coffee-bar/.worktrees/token-tap") == "coffee-bar")
    #expect(name("/Users/u/src/coffee-bar/.claude/worktrees/x") == "coffee-bar")
    #expect(name("/") == nil)
}

@Test func theHomeFolderIsNoRepository() {
    // Named bug this catches: the account name of the user as a repository, in a
    // file they hand to somebody else.
    for home in ["/Users/jane.doe", "/Users/jane.doe/"] {
        func name(_ path: String) -> String? {
            SessionLabel.repository(for: URL(fileURLWithPath: path, isDirectory: true), home: home)
        }
        for path in ["/Users/jane.doe", "/Users/jane.doe/", "/Users", "/",
                     "/Users/jane.doe/.claude/worktrees/w1"] {
            #expect(name(path) == nil, "\(path)")
        }
        #expect(name("/Users/jane.doe/notes") == "notes")
        // Not this user's home, and only the start of its name is the same.
        #expect(name("/Users/jane") == "jane")
        #expect(name("/Users/jane.doe2") == "jane.doe2")
    }
}
