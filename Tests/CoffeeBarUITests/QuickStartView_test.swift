// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import CoffeeBarCore
import CoffeeBarPower
import CoffeeBarTestSupport
@testable import CoffeeBarUI

/// The first-run quick start (issue #52): what it asks, what it writes, and —
/// the sharp half — what it must never write.
///
/// It is ALSO AN UPGRADE EXPERIENCE. It is shown once to everyone rather than
/// only to a user with no settings, and it arrives with the answers that user
/// already has pre-filled. That decision is what makes the fourth acceptance
/// bullet the dangerous one: pre-filling means READING the current values and
/// showing them, and a wizard that seeds its defaults on the way in turns a
/// deliberate 40% battery floor into 15% for a user who did nothing but click
/// through. `theQuickStartWritesNothingWhateverOnTheWayIn` is the guard for
/// exactly that, and it is mutation-checked in the task report.
///
/// What the page draws is in the tables of `ViewWiring_test.swift`. The checks here
/// drive the model, which is where every sentence and every decision lives.

// MARK: - Test doubles

/// A settings store that remembers WHAT WAS WRITTEN, not only what it holds.
///
/// **The write log is the whole point of this double** and is why the suite's
/// existing `FakeSettings` is not reused. A value assertion cannot see a store
/// rewritten with the value it already had, and that is precisely the shape of
/// the defect this file guards: a wizard that "pre-fills" by writing the
/// current values back has changed nothing observable in the store and has
/// still destroyed the one distinction issue #51 built —
/// `SettingsKey.agentTools` absent is a user who was never asked, and the same
/// key written as `[]` is a user who asked for silence.
private final class RecordingSettings: SettingsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    private var writeLog: [String] = []

    init(_ initial: [String: Any] = [:]) { values = initial }

    /// Every key written THROUGH this store, in order, seeded state excluded.
    var writes: [String] {
        lock.lock(); defer { lock.unlock() }
        return writeLog
    }

    /// Every key the store holds, sorted.
    var storedKeys: [String] {
        lock.lock(); defer { lock.unlock() }
        return values.keys.sorted()
    }

    func bool(forKey key: String) -> Bool? {
        lock.lock(); defer { lock.unlock() }
        return values[key] as? Bool
    }

    func setBool(_ value: Bool, forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        values[key] = value
        writeLog.append(key)
    }

    func integer(forKey key: String) -> Int? {
        lock.lock(); defer { lock.unlock() }
        return values[key] as? Int
    }

    func setInteger(_ value: Int, forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        values[key] = value
        writeLog.append(key)
    }

    func stringArray(forKey key: String) -> [String]? {
        lock.lock(); defer { lock.unlock() }
        return values[key] as? [String]
    }

    func setStringArray(_ value: [String], forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        values[key] = value
        writeLog.append(key)
    }
}

/// A power reader that answers the same reading every time.
///
/// Declared here rather than shared: the doubles in `ServingModel_test.swift`
/// are `private`, which Swift scopes to that file. Four lines duplicated is
/// better than widening another file's internals.
private struct StillReader: PowerReadingProviding {
    func read() -> PowerReading { PowerReading(source: .ac, percent: 80) }
}

/// An assertion holder that records nothing and refuses nothing.
///
/// `acquire` answers `true` so `isServing` follows the model's own logic rather
/// than a refusal injected here. Nothing in this file reads the hold state; the
/// double exists so the SHIPPING default — real IOKit — is never reached.
private struct NullHolder: AssertionHolding {
    @discardableResult func acquire(displaySleep: Bool) -> Bool { true }
    func release() {}
}

/// A hook-health reader pointed at a committed fixture.
///
/// Every model built here is handed one, for the reason `ServingModel_test.swift`
/// gives: the shipping default reads the machine's own `~/.claude/settings.json`,
/// so a check that took it would report differently on every laptop.
private func fixtureHealth(_ name: String = "wired.json") -> HookHealthReader {
    HookHealthReader(settingsURL: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()    // …/Tests/CoffeeBarUITests
        .deletingLastPathComponent()    // …/Tests
        .appending(path: "Fixtures/claude-settings/\(name)"))
}

@MainActor
private func freshModel(over store: RecordingSettings) -> ServingModel {
    ServingModel(holder: NullHolder(), reader: StillReader(),
                 health: fixtureHealth(), settings: store)
}

/// The preferences an EXISTING user has already configured, deliberately unlike
/// every default the product ships.
///
/// 40 is not `BatteryFloor.default` (15), `true` is not the display default
/// (`false`), and `["codex"]` is neither `nil` nor
/// `ServingModel.assumedAgentTools` (`[.claudeCode]`). Each one differs from
/// what a wizard would seed, so a wizard that seeds is visible in the value and
/// not only in the write log.
///
/// A function rather than a `let`, because `[String: Any]` is not `Sendable` and
/// a global one is shared mutable state the compiler refuses under Swift 6.
private func configuredUser() -> [String: Any] {
    [
        SettingsKey.batteryFloorPercent: 40,
        SettingsKey.holdDisplayAwake: true,
        SettingsKey.agentTools: [AgentTool.codex.rawValue],
    ]
}

// MARK: - Whom the wizard is for

@MainActor
@Test func theQuickStartIsPendingForAUserWhoHasNeverSeenIt() {
    // Named bug this catches: a wizard nobody is ever shown, because the record
    // it reads defaults the wrong way. An unset key must mean "not yet shown"
    // — the same direction every other key in this package reads, and the only
    // one that survives a user clearing their preferences.
    #expect(freshModel(over: RecordingSettings()).quickStartPending)
}

@MainActor
@Test func theQuickStartIsShownToAnUpgradingUserAndNotOnlyToAnEmptyOne() {
    // Named bug this catches, and it is a DESIGN decision rather than an
    // oversight: gating the wizard on "this user has no settings" so that
    // everybody who ever opened Settings is skipped. Carlos closed the
    // issue's open question the other way — the quick start is an UPGRADE
    // experience, shown once to everyone, with existing answers pre-filled.
    //
    // This is the discriminating fixture for that: `configuredUser` has three
    // settings and no completion record, which is exactly the state a
    // has-settings gate would read as "already sorted".
    #expect(freshModel(over: RecordingSettings(configuredUser())).quickStartPending)
}

@MainActor
@Test func theQuickStartIsShownOnce() {
    // Named bug this catches: a completion that lives only in the object, so
    // the wizard returns at every launch. `ServingModel` is built afresh each
    // time the process starts, so the SECOND model here is what a relaunch is.
    let store = RecordingSettings()
    let first = freshModel(over: store)
    first.completeQuickStart()
    #expect(first.quickStartPending == false)

    // The relaunch. A completion held in memory passes the line above and fails
    // this one.
    #expect(freshModel(over: store).quickStartPending == false)
}

// MARK: - The sharp one: an existing user's preferences are never overwritten

@MainActor
@Test func theQuickStartWritesNothingWhateverOnTheWayIn() {
    // THE ACCEPTANCE BULLET MOST LIKELY TO BE GOT WRONG, and the one this file
    // exists for. Named bug this catches: a wizard that "pre-fills" by seeding
    // its controls into the store when it opens. A user who clicks through
    // without touching anything then finds their deliberate 40% floor is 15%,
    // their display hold off, and — worst, because it is not recoverable — the
    // never-asked `agentTools` key written as an answer.
    //
    // THE WRITE LOG, not the values, is what makes this discriminate. A seed
    // that happens to write the value already there changes nothing a value
    // assertion can see, and has still destroyed the absent/empty distinction
    // `SettingsKey.agentTools` is built on.
    //
    // The mutation is run in the task report: making the model seed defaults in
    // `init` turns this red.
    let store = RecordingSettings(configuredUser())
    let model = freshModel(over: store)

    // Everything the wizard reads to draw itself. If any of these is the write,
    // the log below reports it.
    _ = model.quickStartPending
    _ = model.holdDisplayAwake
    _ = model.batteryFloorPercent
    for tool in AgentTool.allCases { _ = model.advises(tool) }

    #expect(store.writes.isEmpty, """
        opening the quick start wrote \(store.writes) to the preferences. \
        Pre-filling is READING the user's values and showing them. A wizard \
        that writes on the way in has answered two questions on behalf of a \
        user who has not been asked them yet, and for agentTools that is not \
        recoverable: absent means never asked, and any written value means \
        asked and answered.
        """)

    // The store is untouched by value as well as by count, so a write logged
    // somewhere this double cannot see would still be caught here.
    #expect(store.storedKeys == configuredUser().keys.sorted())
}

// MARK: - What an answer writes

@MainActor
@Test func finishingTheQuickStartRecordsOnlyThatItWasShown() {
    // Named bug this catches: a Done button that "applies" the pre-filled
    // answers by writing all of them. For a user who touched nothing that is
    // the overwrite this whole file guards against, arriving through the exit
    // rather than through the entrance — and it is the likelier of the two,
    // because writing on Done reads as obviously correct.
    let store = RecordingSettings(configuredUser())
    let model = freshModel(over: store)

    model.completeQuickStart()

    #expect(store.writes == [SettingsKey.quickStartCompleted], """
        finishing the quick start wrote \(store.writes). A user who answered \
        nothing has answered nothing: the only thing there is to record is that \
        they were asked.
        """)
    #expect(store.integer(forKey: SettingsKey.batteryFloorPercent) == 40)
    #expect(store.stringArray(forKey: SettingsKey.agentTools) == [AgentTool.codex.rawValue])
}

// MARK: - Dismissal, and getting back

@MainActor
@Test func dismissingTheQuickStartWritesNothingAndBringsItBackNextLaunch() {
    // Named bug this catches: "Not now" spelled as "never". Recording the
    // completion on a deferral is one line and reads as harmless, and it leaves
    // a user who wanted to answer later with no route back short of clearing
    // their preferences.
    //
    // Per issue #51 a dismissal leaves nothing broken: the three keys stay
    // unset, an unset `agentTools` is a user who has not been asked, and the
    // app behaves exactly as it did before the wizard existed.
    let store = RecordingSettings()
    let model = freshModel(over: store)

    model.deferQuickStart()

    #expect(model.quickStartPending == false, "the deferral did not put the page away")
    #expect(store.writes.isEmpty, """
        dismissing the quick start wrote \(store.writes). A deferral records \
        nothing — not the answers, and not the fact it was shown.
        """)

    // The relaunch. This is the half that separates "not now" from "never".
    #expect(freshModel(over: store).quickStartPending, """
        the quick start did not come back after a deferral, so "not now" is \
        "never" and the user has no route back to it.
        """)
}

@MainActor
@Test func clearingThePreferencesBringsTheQuickStartBack() {
    // Named bug this catches: the completion recorded OUTSIDE the preferences
    // — a marker file under Application Support, say. That reads as tidy and it
    // strands the user: clearing preferences resets all three answers and the
    // wizard that would ask them again never appears, with nothing anywhere
    // saying why.
    let store = RecordingSettings()
    freshModel(over: store).completeQuickStart()
    #expect(freshModel(over: store).quickStartPending == false)

    // What `defaults delete` leaves behind. An empty store is the whole of a
    // cleared preferences domain, so a record kept anywhere else survives it.
    #expect(freshModel(over: RecordingSettings()).quickStartPending, """
        the quick start stayed away over an empty preferences domain, so \
        whatever records "already shown" outlives the user's own reset.
        """)
}

// MARK: - What the page says

@MainActor
@Test func theFirstRunSaysWhatItIsForAndHowToLeaveIt() {
    #expect(ServingModel.quickStartIntro
            == "Connect the agents you use, and coffee-bar keeps the Mac awake while they work.")
    #expect([ServingModel.quickStartDeferLabel, ServingModel.quickStartFinishLabel] == ["Ask me later", "Done"])
}
