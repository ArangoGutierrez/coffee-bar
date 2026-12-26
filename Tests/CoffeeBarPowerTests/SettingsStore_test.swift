// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import CoffeeBarCore

@testable import CoffeeBarPower

/// The settings seam, tested against a THROWAWAY suite.
///
/// Never `UserDefaults.standard`. A check that wrote there would edit the
/// preferences of whoever ran the suite, and would then read whatever the
/// previous run left behind — so it would pass on a machine where the feature
/// was broken and the key happened to be set by hand.
///
/// Each check owns a suite in a fresh folder and removes the folder on the way
/// out, so no two runs and no two checks can see each other.
@Suite(.serialized)
struct SettingsStoreTests {

    /// A store over a private suite, plus the domain name so the check can
    /// build a SECOND store over the same storage.
    private struct ThrowawaySuite {
        let name: String
        let defaults: UserDefaults

        func remove() {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: URL(filePath: name).deletingLastPathComponent())
        }
    }

    /// A path as the name keeps the file of the suite out of the preferences of
    /// whoever runs this. macOS never deletes one there, not even an empty one.
    private func throwawaySuite() throws -> ThrowawaySuite {
        let id = "coffee-bar-settings-test-\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appending(path: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = folder.appending(path: id).path
        let defaults = try #require(UserDefaults(suiteName: name),
                                    "UserDefaults refused the suite \(name)")
        return ThrowawaySuite(name: name, defaults: defaults)
    }

    @Test func aThrowawaySuiteLeavesNothingInThePreferencesFolder() throws {
        let suite = try throwawaySuite()
        suite.defaults.set(true, forKey: "written")
        _ = suite.defaults.synchronize()
        let own = URL(filePath: suite.name)
        #expect(FileManager.default.fileExists(atPath: suite.name + ".plist"), "nothing was written")
        suite.remove()

        // An empty domain still has a file, and a run of this suite makes dozens.
        let preferences = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Preferences")
        let left = try FileManager.default.contentsOfDirectory(atPath: preferences.path)
        #expect(left.filter { $0.contains(own.lastPathComponent) } == [])
        #expect(!FileManager.default.fileExists(atPath: own.deletingLastPathComponent().path))
    }

    // MARK: - Unset is not false

    @Test func anUnreadKeyAnswersNilRatherThanFalse() throws {
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        // Named bug this catches, and it is the reason these return optionals:
        // `UserDefaults.bool(forKey:)` answers `false` for a key nobody ever
        // wrote, and `integer(forKey:)` answers 0. A caller cannot then tell
        // "the user turned it off" from "the user has never been asked", and
        // issue #11's battery floor would read a 0% floor as a real setting —
        // a floor that never suppresses, silently.
        #expect(store.bool(forKey: "neverWritten") == nil)
        #expect(store.integer(forKey: "neverWrittenEither") == nil)
    }

    @Test func anExplicitFalseIsNotTheSameAsUnset() throws {
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        #expect(store.bool(forKey: SettingsKey.holdDisplayAwake) == nil)

        store.setBool(false, forKey: SettingsKey.holdDisplayAwake)

        // `false`, not `nil`. A store that wrote nothing for `false` would pass
        // the check above for ever and could never record a deliberate opt-out.
        #expect(store.bool(forKey: SettingsKey.holdDisplayAwake) == false)
    }

    // MARK: - Round trip

    @Test func aBoolReadsBackAsItWasWritten() throws {
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        store.setBool(true, forKey: SettingsKey.holdDisplayAwake)
        #expect(store.bool(forKey: SettingsKey.holdDisplayAwake) == true)

        store.setBool(false, forKey: SettingsKey.holdDisplayAwake)
        #expect(store.bool(forKey: SettingsKey.holdDisplayAwake) == false)
    }

    @Test func anIntegerReadsBackAsItWasWritten() throws {
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        // The store is a KEY-VALUE store and not a display-only flag, because
        // issue #11 puts a configurable battery floor through this same seam.
        // An Int half nothing exercises is an Int half nobody has run.
        store.setInteger(35, forKey: "batteryFloorPercent")
        #expect(store.integer(forKey: "batteryFloorPercent") == 35)
    }

    @Test func twoKeysDoNotOverwriteEachOther() throws {
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        store.setBool(true, forKey: SettingsKey.holdDisplayAwake)
        store.setInteger(35, forKey: "batteryFloorPercent")

        #expect(store.bool(forKey: SettingsKey.holdDisplayAwake) == true)
        #expect(store.integer(forKey: "batteryFloorPercent") == 35)
    }

    // MARK: - Surviving a restart

    @Test func aSettingWrittenByOneStoreIsReadByTheNextOne() throws {
        let suite = try throwawaySuite()
        defer { suite.remove() }

        UserDefaultsSettingsStore(defaults: suite.defaults)
            .setBool(true, forKey: SettingsKey.holdDisplayAwake)

        // A SECOND store, built the way the NEXT launch builds one: from the
        // suite name and nothing else. A store that kept the value in a
        // property of the instance that wrote it passes every check above and
        // fails this one.
        let relaunched = UserDefaultsSettingsStore(
            defaults: try #require(UserDefaults(suiteName: suite.name)))

        #expect(relaunched.bool(forKey: SettingsKey.holdDisplayAwake) == true)
    }

    @Test func theSettingLandsInThePersistentDomainAndNotInAVolatileOne() throws {
        let suite = try throwawaySuite()
        defer { suite.remove() }

        UserDefaultsSettingsStore(defaults: suite.defaults)
            .setBool(true, forKey: SettingsKey.holdDisplayAwake)

        // This is the half a second in-process store CANNOT prove, and the
        // limit is stated rather than hidden: the check above builds a fresh
        // store, but `UserDefaults` caches a suite for the life of the process,
        // so a value held only in memory would still satisfy it.
        //
        // The PERSISTENT domain is the one written to disk and re-read at the
        // next launch. `setVolatileDomain` — the obvious way to get a setting
        // that works all session and is gone tomorrow — never appears here.
        let persisted = suite.defaults.persistentDomain(forName: suite.name)
        #expect(persisted?[SettingsKey.holdDisplayAwake] as? Bool == true,
                "the setting is not in the persistent domain: \(persisted ?? [:])")
    }

    // MARK: - The key is a stored format, not an implementation detail

    @Test func theDisplayHoldKeyStringNeverChanges() {
        // The key is written to the user's preferences on ONE launch and read
        // back on the NEXT, so it is a stored format and not a name that may be
        // tidied. Renaming the constant silently discards the setting of every
        // user who already opted in: the next launch reads a key nobody wrote,
        // gets `nil`, and falls back to the default with no error anywhere.
        //
        // Every round-trip check above stays green through such a rename,
        // because each one writes and reads through the SAME constant. Only a
        // literal can hold this line.
        #expect(SettingsKey.holdDisplayAwake == "holdDisplayAwake")
    }

    @Test func theBatteryFloorKeyStringNeverChanges() {
        // Issue #11's key, held for the reason above: renaming the constant
        // discards the floor of every user who already chose one, and the next
        // launch falls back to the default with nothing to report.
        //
        // The round-trip checks in this file write the literal directly, so a
        // rename leaves every one of them green. Only this line holds the name.
        #expect(SettingsKey.batteryFloorPercent == "batteryFloorPercent")
    }

    @Test func theTwoKeysAreDifferentStrings() {
        // One key for two settings is the failure the `SettingsKey` doc comment
        // describes: the display opt-in and the battery floor would overwrite
        // each other, and the type mismatch on the read would then answer `nil`
        // for both. `twoKeysDoNotOverwriteEachOther` above proves the STORE
        // keeps two keys apart; this proves the app asks it for two.
        #expect(SettingsKey.holdDisplayAwake != SettingsKey.batteryFloorPercent)
    }

    // MARK: - The demotable set (issue #14)

    @Test func theDemotableKeyStringNeverChangesAndCollidesWithNothing() {
        // Held for the reason the other two keys are: a rename discards the
        // demotable set of every user who chose one, silently, and the next
        // launch demotes nothing with nothing to report.
        #expect(SettingsKey.demotableProcessNames == "demotableProcessNames")
        #expect(SettingsKey.demotableProcessNames != SettingsKey.holdDisplayAwake)
        #expect(SettingsKey.demotableProcessNames != SettingsKey.batteryFloorPercent)
    }

    // MARK: - The second opt-in (issue #14)

    @Test func theQuietOthersKeyStringNeverChanges() {
        // Held for the reason the other three keys are: a rename discards the
        // switch of every user who turned it on, silently, and the next launch
        // falls back to the default with nothing to report.
        //
        // Collision with all three existing keys is asserted here rather than in
        // a separate check, because one key serving two settings is the exact
        // failure `SettingsKey`'s doc comment describes — and this key holds a
        // `Bool` where `demotableProcessNames` holds a list, so a collision
        // would make BOTH reads answer `nil` and disable the feature in a way no
        // error reports.
        #expect(SettingsKey.quietEverythingElse == "quietEverythingElse")
        #expect(SettingsKey.quietEverythingElse != SettingsKey.holdDisplayAwake)
        #expect(SettingsKey.quietEverythingElse != SettingsKey.batteryFloorPercent)
        #expect(SettingsKey.quietEverythingElse != SettingsKey.demotableProcessNames)
    }

    // MARK: - The lid-closed hold (issue #74)

    @Test func theLidClosedHoldKeyStringNeverChangesAndCollidesWithNothing() {
        // Held for the reason every other key is: a rename discards the hold of
        // every user who chose one, silently, and the next launch falls back to
        // `ProbeVerb.defaultTTLSeconds` with nothing to report.
        //
        // It collides with `batteryFloorPercent` most dangerously of the five,
        // because BOTH are `Int`. Every other pair in this file is caught by the
        // type mismatch on the read answering `nil`; these two would read each
        // other's value cleanly and the window would show a battery floor of
        // 28 800 percent beside a hold of fifteen seconds.
        #expect(SettingsKey.lidClosedHoldSeconds == "lidClosedHoldSeconds")
        #expect(SettingsKey.lidClosedHoldSeconds != SettingsKey.holdDisplayAwake)
        #expect(SettingsKey.lidClosedHoldSeconds != SettingsKey.batteryFloorPercent)
        #expect(SettingsKey.lidClosedHoldSeconds != SettingsKey.demotableProcessNames)
        #expect(SettingsKey.lidClosedHoldSeconds != SettingsKey.quietEverythingElse)
        #expect(SettingsKey.lidClosedHoldSeconds != SettingsKey.agentTools)
    }

    @Test func anUnsetHoldReadsAsAbsentRatherThanAsZeroSeconds() throws {
        // The `Int?` on `integer(forKey:)` earning its keep for a second setting,
        // and this one is worse than the floor if it is got wrong. `UserDefaults`
        // built-in `integer(forKey:)` answers 0 for a key nobody wrote, and a
        // hold of 0 seconds printed into `--ttl` arms a mode that expires before
        // the watchdog's first tick — lid-closed mode would appear to do nothing
        // at all for every user who never opened Preferences.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        #expect(store.integer(forKey: SettingsKey.lidClosedHoldSeconds) == nil)

        // And a written one round-trips, so the check above is about absence
        // rather than about a key this store cannot hold.
        store.setInteger(3_600, forKey: SettingsKey.lidClosedHoldSeconds)
        #expect(store.integer(forKey: SettingsKey.lidClosedHoldSeconds) == 3_600)
    }

    @Test(arguments: [("NO", false), ("YES", true), ("0", false), ("1", true), ("maybe", false)])
    func aSwitchWrittenAsTextIsStillASwitch(text: String, isOn: Bool) throws {
        // Named bug this catches: `defaults write … sleepsAtFloor NO` without `-bool`
        // stores text. That read as "never set", and never set is ON for this one.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)
        suite.defaults.set(text, forKey: SettingsKey.sleepsAtFloor)
        #expect(store.bool(forKey: SettingsKey.sleepsAtFloor) == isOn)
        suite.defaults.set(["YES"], forKey: SettingsKey.sleepsAtFloor)
        #expect(store.bool(forKey: SettingsKey.sleepsAtFloor) == false)
    }

    @Test func anUnsetQuietOthersSwitchIsOffAndNotOn() throws {
        // The bug this catches is `UserDefaults.bool(forKey:)` reaching this
        // setting, which answers `false` for a key nobody wrote — the same
        // answer as a deliberate opt-out. That happens to be harmless for THIS
        // key and is asserted anyway, because the direction is what matters: a
        // read that ever resolved an absent key to `true` would demote processes
        // for a user who never asked, which is the failure both opt-ins exist to
        // prevent.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        #expect(store.bool(forKey: SettingsKey.quietEverythingElse) == nil)
    }

    @Test func theQuietOthersSwitchSurvivesARestart() throws {
        // A STORED FORMAT: written on one launch and read on the next. A second
        // store over the same storage is what a restart looks like, and an
        // in-memory-only setting would pass a same-store read-back.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        UserDefaultsSettingsStore(defaults: suite.defaults)
            .setBool(true, forKey: SettingsKey.quietEverythingElse)

        let nextLaunch = UserDefaultsSettingsStore(defaults: suite.defaults)
        #expect(nextLaunch.bool(forKey: SettingsKey.quietEverythingElse) == true)
    }

    @Test func anUnsetDemotableSetIsEmptyAndNotEverything() throws {
        // Handoff §2.3: "Default `demotable` to empty. Opt-in only." THE bug
        // this catches is an unset list read as "no restriction", which is how
        // an allow list becomes a deny list by accident — every same-uid process
        // on the machine would become eligible for throttling, with no user
        // having asked for any of it.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        #expect(store.stringArray(forKey: SettingsKey.demotableProcessNames) == nil)
        #expect(store.demotableProcessNames().isEmpty)
    }

    @Test func aDemotableSetSurvivesARestart() throws {
        // The setting is a STORED FORMAT: written on one launch and read on the
        // next. A second store over the same storage is what a restart looks
        // like, and an in-memory-only setting would pass a same-store read-back.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        store.setStringArray(["Xcode", "node"], forKey: SettingsKey.demotableProcessNames)

        let nextLaunch = UserDefaultsSettingsStore(defaults: suite.defaults)
        #expect(nextLaunch.demotableProcessNames() == ["Xcode", "node"])
    }

    @Test func aValueOfTheWrongTypeReadsAsEmptyRatherThanCrashing() throws {
        // `UserDefaults` holds whatever anybody writes, and a plist a user or an
        // older build edited by hand can carry a string where a list belongs.
        // The bug this catches is a force-cast: the app would trap at launch on
        // a preference file it does not control. Empty is the safe answer,
        // because empty demotes nothing.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        suite.defaults.set("Xcode", forKey: SettingsKey.demotableProcessNames)
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        #expect(store.stringArray(forKey: SettingsKey.demotableProcessNames) == nil)
        #expect(store.demotableProcessNames().isEmpty)
    }

    @Test func aDuplicatedEntryIsOneMemberOfTheSet() throws {
        // A list is what a user edits; a set is what the policy needs. The bug
        // this catches is a policy fed an array, where a duplicate would make
        // `contains` do the same work twice and, worse, would let the count of
        // the demotable set disagree with the number of processes it names.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        store.setStringArray(["node", "node", "Xcode"], forKey: SettingsKey.demotableProcessNames)

        #expect(store.demotableProcessNames() == ["node", "Xcode"])
    }

    // MARK: - Which agent tools the user runs (issue #51)

    @Test func theAgentToolsKeyStringNeverChangesAndCollidesWithNothing() {
        // Held for the reason the other four keys are: a rename discards the
        // selection of every user who made one. Here that is worse than losing a
        // switch — the app falls back to ASSUMING, and the assumption is the
        // behaviour issue #51 exists to replace, so the regression is silent and
        // looks exactly like the old build.
        #expect(SettingsKey.agentTools == "agentTools")
        #expect(SettingsKey.agentTools != SettingsKey.holdDisplayAwake)
        #expect(SettingsKey.agentTools != SettingsKey.batteryFloorPercent)
        #expect(SettingsKey.agentTools != SettingsKey.demotableProcessNames)
        #expect(SettingsKey.agentTools != SettingsKey.quietEverythingElse)
    }

    @Test func anUnsetSelectionIsNilAndNotAnEmptyChoice() throws {
        // **THE SHARP EDGE of issue #51, in one check.** Three states have to
        // stay tellable apart and only two of them are sets:
        //
        //   - NEVER CHOSEN — `nil`. coffee-bar assumes, as it always has.
        //   - CHOSE NOTHING — `[]`. The user asked for silence and gets it.
        //   - CHOSE SOMETHING — a set.
        //
        // Named bug this catches: `?? []` on the read. That folds the first two
        // together, so an existing user who has never opened Preferences is
        // treated as one who ticked every box off, and the panel goes quiet for
        // the first-run user the advisory exists for. Issue #52's wizard has to
        // tell the same two apart to know whom to show itself to.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        #expect(store.stringArray(forKey: SettingsKey.agentTools) == nil)
        #expect(store.selectedAgentTools() == nil,
                "an unset key answered \(String(describing: store.selectedAgentTools()))")

        // The discriminating half. Without it, a `selectedAgentTools()` that
        // returned `nil` for everything would pass the line above.
        store.setSelectedAgentTools([])
        #expect(store.selectedAgentTools() == [],
                "choosing no tool at all read back as never having chosen")
    }

    @Test func aSelectionSurvivesARestart() throws {
        // A STORED FORMAT: written on one launch and read on the next. A second
        // store over the same storage is what a restart looks like, and an
        // in-memory-only selection would pass a same-store read-back — after
        // which every relaunch would silently assume again.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        UserDefaultsSettingsStore(defaults: suite.defaults)
            .setSelectedAgentTools([.cursor, .codex])

        let nextLaunch = UserDefaultsSettingsStore(defaults: suite.defaults)
        #expect(nextLaunch.selectedAgentTools() == [.codex, .cursor])
    }

    @Test func aSelectionIsStoredInAFixedOrderWhateverOrderItArrivesIn() throws {
        // A `Set` has no order and a plist entry does. Named bug this catches: a
        // selection whose stored order reshuffles on every write, so a user
        // watching their preferences file — or a `defaults read` in a bug report
        // — sees a change where nothing changed.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        store.setSelectedAgentTools([.cursor, .claudeCode, .codex])
        #expect(store.stringArray(forKey: SettingsKey.agentTools)
                == ["claudeCode", "codex", "cursor"])
    }

    @Test func aToolNameThisBuildDoesNotKnowIsDroppedAndTheRestSurvive() throws {
        // `UserDefaults` holds whatever anybody writes, and this key can also be
        // written by a NEWER build that knows a fourth tool. Named bug this
        // catches: a force-unwrapped `AgentTool(rawValue:)`, which traps at
        // launch on a preferences file this app does not own.
        //
        // The rest surviving is the half that matters: dropping the whole
        // selection would silently re-enable the assumption for a user who HAD
        // chosen.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        suite.defaults.set(["codex", "windsurf"], forKey: SettingsKey.agentTools)
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        #expect(store.selectedAgentTools() == [.codex])
    }

    @Test func aValueOfTheWrongTypeReadsAsNeverHavingChosen() throws {
        // A plist carrying a bare string where a list belongs. `nil` is the
        // right answer here and `[]` is the wrong one, for the reason
        // `anUnsetSelectionIsNilAndNotAnEmptyChoice` gives: `[]` is a user
        // asking for silence, and nothing about a malformed value says that.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        suite.defaults.set("codex", forKey: SettingsKey.agentTools)
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        #expect(store.selectedAgentTools() == nil)
    }

    // MARK: - The quick start (issue #52)

    @Test func theQuickStartCompletionKeyStringNeverChangesAndCollidesWithNothing() {
        // Held for the reason every other key is, pointed the opposite way. A
        // rename here does not lose an answer — it loses the RECORD that the
        // questions were asked, so every existing user meets the first-run page
        // again on the launch after the rename, with their settings intact and
        // no explanation for the interruption.
        //
        // A collision is worse than for any other key in this enum, because this
        // one is the only `Bool` that GATES a page rather than configuring
        // behaviour. Sharing a string with `holdDisplayAwake` would mean a user
        // who asks coffee-bar to hold the display has thereby dismissed the
        // quick start, and a user who dismisses it has thereby asked for the
        // display hold — two settings, one storage slot, and both silently
        // wrong.
        #expect(SettingsKey.quickStartCompleted == "quickStartCompleted")
        #expect(SettingsKey.quickStartCompleted != SettingsKey.holdDisplayAwake)
        #expect(SettingsKey.quickStartCompleted != SettingsKey.batteryFloorPercent)
        #expect(SettingsKey.quickStartCompleted != SettingsKey.demotableProcessNames)
        #expect(SettingsKey.quickStartCompleted != SettingsKey.quietEverythingElse)
        #expect(SettingsKey.quickStartCompleted != SettingsKey.agentTools)
        #expect(SettingsKey.quickStartCompleted != SettingsKey.lidClosedHoldSeconds)
    }

    @Test func anUnshownQuickStartReadsAsAbsentRatherThanAsAlreadyShown() throws {
        // THE DIRECTION IS THE WHOLE KEY. `UserDefaults.bool(forKey:)` answers
        // `false` for a key nobody wrote, and this store answers `nil` — but
        // both of those have to mean NOT YET SHOWN, and a reader that treated
        // absent as "already shown" would ship a wizard no user ever sees, with
        // every check about what it asks still green.
        //
        // It is also the recovery path, and the only one. A user who clears
        // their preferences resets the three answers; this key going with them
        // is what brings back the page that asks for them again.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        #expect(store.bool(forKey: SettingsKey.quickStartCompleted) == nil)

        // The discriminating half. Without it a store that answered `nil` for
        // everything would pass the line above.
        store.setBool(true, forKey: SettingsKey.quickStartCompleted)
        #expect(store.bool(forKey: SettingsKey.quickStartCompleted) == true)
    }

    // MARK: - The documented way to set it

    @Test func theDocumentedDefaultsCommandNamesTheRealDomainAndTheRealKey() throws {
        // Acceptance line 1 of issue #14 says the demotable set is
        // "configurable and documented". The type was configurable and nothing
        // could configure it: no panel control writes the key, and until this
        // check no document gave a command that does.
        //
        // Both halves of that command are literals no compiler sees. The DOMAIN
        // is the app's bundle identifier, and a `defaults write` against the
        // wrong domain succeeds, prints nothing and is read by nobody. The KEY
        // is `SettingsKey.demotableProcessNames`, and a key is a STORED FORMAT —
        // the file header says so — so a document that drifts from it tells the
        // user to write a preference the app never reads.
        //
        // Both are therefore read back out of the tree rather than written here.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // …/Tests/CoffeeBarPowerTests
            .deletingLastPathComponent()      // …/Tests
            .deletingLastPathComponent()      // package root

        // The bundle identifier as `scripts/build-app.sh` sets it. That script
        // assembles the bundle, so it is the only place that decides which
        // preference domain the shipped app reads.
        let buildScript = try String(
            contentsOf: root.appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)
        let bundleIDLine = try #require(
            buildScript.split(separator: "\n").first { $0.hasPrefix("BUNDLE_ID=") },
            "scripts/build-app.sh no longer sets BUNDLE_ID; this guard cannot run")
        let bundleID = bundleIDLine
            .replacingOccurrences(of: "BUNDLE_ID=", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        #expect(bundleID.contains("."), "BUNDLE_ID read back as \"\(bundleID)\", which is not a domain")

        let handoff = try String(
            contentsOf: root.appendingPathComponent("docs/coffee-bar-HANDOFF.md"), encoding: .utf8)
        let commands = handoff.split(separator: "\n")
            .map(String.init)
            .filter { $0.contains("defaults write") && $0.contains("demotable") }

        #expect(!commands.isEmpty,
                "docs/coffee-bar-HANDOFF.md gives no `defaults write` line for the demotable set, so no user can configure it")

        for command in commands {
            #expect(command.contains(bundleID),
                    """
                    the handoff writes to a domain that is not \(bundleID), which is \
                    what scripts/build-app.sh gives the bundle. That command writes a \
                    preference the app never reads: "\(command)"
                    """)
            #expect(command.contains(SettingsKey.demotableProcessNames),
                    """
                    the handoff writes a key that is not \
                    "\(SettingsKey.demotableProcessNames)": "\(command)"
                    """)
        }
    }

    // MARK: - When the update check last ran (issue #29)

    @Test func theLastUpdateCheckKeyStringNeverChangesAndCollidesWithNothing() {
        // Held for the reason every other key is, and this one has a
        // consequence the others do not: it is the ONLY thing that stops the
        // update check running again. A rename reads as "never checked" on the
        // next launch, so coffee-bar posts a request off the machine at every
        // start — the "at most once a day" the Preferences window states would
        // be false, silently, and nothing anywhere would report it.
        //
        // It collides most dangerously with `batteryFloorPercent` and
        // `lidClosedHoldSeconds`, because all three are `Int` and a collision
        // between two `Int` keys is the one case the type mismatch does not
        // catch: they read each other's value cleanly. A floor of 15 read as a
        // last-check stamp is 1970, which makes every launch due; a stamp read
        // as a floor is a number no slider position can express.
        #expect(SettingsKey.lastUpdateCheck == "lastUpdateCheck")
        #expect(SettingsKey.lastUpdateCheck != SettingsKey.holdDisplayAwake)
        #expect(SettingsKey.lastUpdateCheck != SettingsKey.batteryFloorPercent)
        #expect(SettingsKey.lastUpdateCheck != SettingsKey.demotableProcessNames)
        #expect(SettingsKey.lastUpdateCheck != SettingsKey.quietEverythingElse)
        #expect(SettingsKey.lastUpdateCheck != SettingsKey.agentTools)
        #expect(SettingsKey.lastUpdateCheck != SettingsKey.lidClosedHoldSeconds)
        #expect(SettingsKey.lastUpdateCheck != SettingsKey.quickStartCompleted)
    }

    @Test func theLastUpdateVerdictKeyStringNeverChangesAndCollidesWithNothing() {
        // Held for the reason every other key is, and issue #147 is what this
        // one costs when it goes missing rather than when it is renamed. The
        // stamp beside it already survived a quit; the verdict did not, so a
        // relaunch printed "coffee-bar has not looked for a newer version yet."
        // directly above a real "Last checked" time. A rename puts the window
        // straight back in that state, with nothing anywhere reporting it.
        //
        // Its dangerous neighbours are the two other `[String]` keys, not the
        // `Int` ones: a crossed read against `demotableProcessNames` or
        // `agentTools` answers a value cleanly rather than `nil`.
        #expect(SettingsKey.lastUpdateVerdict == "lastUpdateVerdict")
        #expect(SettingsKey.lastUpdateVerdict != SettingsKey.lastUpdateCheck)
        #expect(SettingsKey.lastUpdateVerdict != SettingsKey.demotableProcessNames)
        #expect(SettingsKey.lastUpdateVerdict != SettingsKey.agentTools)
        #expect(SettingsKey.lastUpdateVerdict != SettingsKey.holdDisplayAwake)
        #expect(SettingsKey.lastUpdateVerdict != SettingsKey.batteryFloorPercent)
        #expect(SettingsKey.lastUpdateVerdict != SettingsKey.quietEverythingElse)
        #expect(SettingsKey.lastUpdateVerdict != SettingsKey.lidClosedHoldSeconds)
        #expect(SettingsKey.lastUpdateVerdict != SettingsKey.quickStartCompleted)
        #expect(SettingsKey.lastUpdateVerdict != SettingsKey.launchAtLogin)

        // A prefix is not a match, and this is the pair that makes that worth
        // asserting: `lastUpdateCheck` is a prefix of nothing, but a store keyed
        // on `hasPrefix` would read the two of them as one setting and the
        // window would restore a verdict as a timestamp.
        #expect(!SettingsKey.lastUpdateVerdict.hasPrefix(SettingsKey.lastUpdateCheck))
    }

    @Test func anUnrunUpdateCheckReadsAsAbsentRatherThanAsTheEpoch() throws {
        // The `Int?` on `integer(forKey:)` earning its keep for a third setting.
        // `UserDefaults.integer(forKey:)` answers 0 for a key nobody wrote, and
        // 0 here is 1 January 1970 — a last check the best part of sixty years
        // ago, which is due, which is the right answer by accident. It stops
        // being right the moment anybody asks the other question this stamp
        // answers: the window would tell a user who has never checked that
        // coffee-bar last checked in 1970.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        #expect(store.integer(forKey: SettingsKey.lastUpdateCheck) == nil)

        store.setInteger(1_786_000_000, forKey: SettingsKey.lastUpdateCheck)
        #expect(store.integer(forKey: SettingsKey.lastUpdateCheck) == 1_786_000_000)
    }

    // MARK: - Whether to come back after a reboot (issue #48)

    @Test func theLaunchAtLoginKeyStringNeverChangesAndCollidesWithNothing() {
        // Held for the reason every other key is, and this one leaves an
        // ARTIFACT ON DISK that the rename does not clean up. A renamed key
        // reads as `nil` on the next launch, so the window shows the switch off
        // — while `~/Library/LaunchAgents/com.coffeebar.loginitem.plist` is
        // still there and launchd still honours it at every boot. The user then
        // has a login item the product tells them they do not have, and the one
        // control that would remove it now believes there is nothing to remove.
        //
        // Collision with all seven existing keys is asserted here rather than in
        // a separate check, matching the four keys above. It shares a type with
        // `holdDisplayAwake`, `quietEverythingElse` and `quickStartCompleted`,
        // which is the dangerous kind: a `Bool`/`Bool` collision reads cleanly
        // in both directions, so turning the display hold on would install a
        // launch agent and nothing anywhere would report it.
        #expect(SettingsKey.launchAtLogin == "launchAtLogin")
        #expect(SettingsKey.launchAtLogin != SettingsKey.holdDisplayAwake)
        #expect(SettingsKey.launchAtLogin != SettingsKey.batteryFloorPercent)
        #expect(SettingsKey.launchAtLogin != SettingsKey.demotableProcessNames)
        #expect(SettingsKey.launchAtLogin != SettingsKey.quietEverythingElse)
        #expect(SettingsKey.launchAtLogin != SettingsKey.agentTools)
        #expect(SettingsKey.launchAtLogin != SettingsKey.lidClosedHoldSeconds)
        #expect(SettingsKey.launchAtLogin != SettingsKey.quickStartCompleted)
        #expect(SettingsKey.launchAtLogin != SettingsKey.lastUpdateCheck)
    }

    @Test func theStandingPositionKeyStringNeverChangesAndCollidesWithNothing() {
        // A renamed key puts a user who chose Off back on Auto. The neighbours
        // that matter are the other lists of strings: a crossed read of those is
        // a list and not `nil`.
        #expect(SettingsKey.standingPosition == "standingPosition")
        #expect(Set([SettingsKey.standingPosition, SettingsKey.demotableProcessNames,
                     SettingsKey.agentTools, SettingsKey.lastUpdateVerdict]).count == 4)
    }

    @Test func aStandingPositionReadsBackFromTheRealStore() throws {
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        #expect(store.standingPosition() == .auto)
        store.setStandingPosition(.stop)
        #expect(store.standingPosition() == .stop)

        // A bare string, as `defaults write` leaves it.
        suite.defaults.set("stop", forKey: SettingsKey.standingPosition)
        #expect(store.standingPosition() == .auto)
    }

    @Test func anUnsetLaunchAtLoginReadsAsAbsentRatherThanAsAskedFor() throws {
        // The direction the whole of issue #48 rests on. `UserDefaults.bool(forKey:)`
        // answers `false` for a key nobody wrote, which happens to be the right
        // default here — but the seam answers `nil`, and the installer's guard
        // is written against `== true` so that BOTH readings refuse. A `?? true`
        // anywhere on this path installs a launch agent for every user who has
        // never opened Preferences, which is the one thing design §6 forbids
        // outright.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)

        #expect(store.bool(forKey: SettingsKey.launchAtLogin) == nil)

        // And a choice, once made, is a choice both ways: `false` is a written
        // key and is told apart from never having been asked.
        store.setBool(false, forKey: SettingsKey.launchAtLogin)
        #expect(store.bool(forKey: SettingsKey.launchAtLogin) == false)

        store.setBool(true, forKey: SettingsKey.launchAtLogin)
        #expect(store.bool(forKey: SettingsKey.launchAtLogin) == true)
    }

    @Test func theLoginItemChoiceSurvivesARestart() throws {
        // A key is a STORED FORMAT, and this is the check that reads it back
        // through a SECOND store over the same domain — the same shape as
        // `theQuietOthersSwitchSurvivesARestart`. It is the closest a unit check
        // gets to the acceptance criterion: the setting has to outlive the
        // process, because the artifact it governs is read at the next boot.
        let suite = try throwawaySuite()
        defer { suite.remove() }

        UserDefaultsSettingsStore(defaults: suite.defaults)
            .setBool(true, forKey: SettingsKey.launchAtLogin)

        let next = UserDefaultsSettingsStore(defaults: suite.defaults)
        #expect(next.bool(forKey: SettingsKey.launchAtLogin) == true)
    }

    // MARK: - Counting Codex tokens

    @Test func theCodexKeysNeverChangeAndCollideWithNothing() {
        #expect(SettingsKey.codexPort == "codexPort")
        #expect(SettingsKey.codexSecret == "codexSecret")
        // The numbers and the lists they could be read as.
        #expect(Set([SettingsKey.codexPort, SettingsKey.batteryFloorPercent,
                     SettingsKey.lidClosedHoldSeconds, SettingsKey.lastUpdateCheck]).count == 4)
        #expect(Set([SettingsKey.codexSecret, SettingsKey.standingPosition,
                     SettingsKey.demotableProcessNames, SettingsKey.agentTools,
                     SettingsKey.lastUpdateVerdict]).count == 5)
    }

    @Test func codexIsNotCountedUntilItIsAskedFor() throws {
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)
        #expect(store.codexTap() == nil)

        let on = store.turnCodexTapOn()
        #expect(on.port == 8788)
        // 128 bits, and the store says the same after a restart.
        #expect(on.token.count == 32)
        #expect(on.token.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(UserDefaultsSettingsStore(defaults: suite.defaults).codexTap() == on)
        // On again is not a new token: the lines in the user's file still hold.
        #expect(store.turnCodexTapOn() == on)
    }

    @Test func turningCodexOffDiscardsTheToken() throws {
        // Named bug this catches: a token that leaked still working after the
        // user turned the port off and on to be rid of it.
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)
        let first = store.turnCodexTapOn()
        store.turnCodexTapOff()
        #expect(store.codexTap() == nil)
        #expect(!String(describing: suite.defaults.dictionaryRepresentation()).contains(first.token))
        #expect(store.turnCodexTapOn().token != first.token)
    }

    @Test func aPortThatCannotBeUsedIsNotStored() throws {
        let suite = try throwawaySuite()
        defer { suite.remove() }
        let store = UserDefaultsSettingsStore(defaults: suite.defaults)
        let token = store.turnCodexTapOn().token
        #expect(store.setCodexPort(9000))
        #expect(store.codexTap() == CodexTap(port: 9000, token: token))
        for port in [-1, 0, 80, 1023, 65_536, 9_000_000] {
            #expect(!store.setCodexPort(port), "\(port)")
            #expect(store.codexTap()?.port == 9000, "\(port)")
        }
        #expect(store.setCodexPort(1024) && store.setCodexPort(65_535))
        // What somebody else wrote there.
        store.setInteger(80, forKey: SettingsKey.codexPort)
        #expect(store.codexTap()?.port == 8788)
        for bad in [[], ["short"], [token, token], [String(repeating: "x", count: 32)]] {
            store.setStringArray(bad, forKey: SettingsKey.codexSecret)
            #expect(store.codexTap() == nil, "\(bad)")
        }
    }
}
