// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import CoffeeBarPower
import Foundation
import Testing
@testable import CoffeeBarUI

private let off = "Off. The Mac sleeps when you close the lid."
private let sleepIsOff = "Sleep is switched off on this Mac. It stays awake with the lid closed."
private let unread = "coffee-bar cannot read whether sleep is switched off on this Mac."
private let probe = "/Applications/CoffeeBar.app/Contents/MacOS/coffee-bar-probe"
private let approval = """
    coffee-bar can install the privileged helper for you. macOS will not run it until you approve it in System \
    Settings yourself.
    """
private let command = """
    This build is not signed by coffee-bar's developer, so it cannot install a privileged helper. Lid-closed mode \
    still works the way it always has: run sudo /Library/PrivilegedHelperTools/coffee-bar-probe arm --ttl 7200 yourself.
    """

// MARK: - The table in section 4.1 of the windows design

@MainActor
@Test(arguments: [
    (Bool?.some(true), true, HelperAvailability.registrable,
     LidBlock(headline: sleepIsOff, explanation: nil, primary: nil, canEnd: true)),
    (true, false, .registrable,
     LidBlock(headline: sleepIsOff, explanation: "To turn sleep on again: sudo pmset -a disablesleep 0",
              primary: nil, canEnd: false)),
    (true, false, .unavailable,
     LidBlock(headline: sleepIsOff, explanation: "To turn sleep on again: sudo pmset -a disablesleep 0",
              primary: nil, canEnd: false)),
    (false, true, .registrable, LidBlock(headline: off, explanation: nil, primary: .arm, canEnd: false)),
    (false, false, .registrable, LidBlock(headline: off, explanation: approval, primary: .arm, canEnd: false)),
    (false, false, .unavailable,
     LidBlock(headline: off, explanation: command,
              primary: .copyCommand("sudo /Library/PrivilegedHelperTools/coffee-bar-probe arm --ttl 7200"),
              canEnd: false)),
    (nil, true, .registrable, LidBlock(headline: unread, explanation: nil, primary: .arm, canEnd: true)),
    (nil, false, .registrable, LidBlock(headline: unread, explanation: approval, primary: .arm, canEnd: false)),
    (nil, false, .unavailable,
     LidBlock(headline: unread, explanation: command,
              primary: .copyCommand("sudo /Library/PrivilegedHelperTools/coffee-bar-probe arm --ttl 7200"),
              canEnd: false)),
])
func theLidPageSaysHowItStandsAndOffersWhatWorks(isOff: Bool?, hasHelper: Bool, availability: HelperAvailability,
                                                 expected: LidBlock) {
    let bench = WindowBench()
    bench.mac.sleepIsOff = isOff
    bench.mac.hasHelper = hasHelper
    bench.model.lidClosedHoldSeconds = 7_200
    bench.model.refresh()
    bench.mac.helper = .current
    bench.model.refresh()
    #expect(bench.model.lidBlock(availability, probeAt: probe) == expected)
}

/// Named bug this catches: a Mac on a desk, with a display and the charger, was told that it
/// sleeps when the lid is closed. The lid does nothing there. The Mac may still sleep when
/// nobody uses it, so "stays awake" would be false too.
@MainActor
@Test func onADeskTheLidDoesNotPutTheMacToSleep() {
    let bench = WindowBench()
    bench.mac.lidSleeps = false
    bench.model.refresh()
    #expect(bench.model.lidBlock(.registrable, probeAt: probe).headline
            == "Off. With this display and power, closing the lid does not put the Mac to sleep.")
    // Unplugged.
    bench.mac.lidSleeps = true
    bench.model.refresh()
    #expect(bench.model.lidBlock(.registrable, probeAt: probe).headline == off)
    // The setting that nobody can read counts before it.
    bench.mac.lidSleeps = false
    bench.mac.sleepIsOff = nil
    bench.model.refresh()
    #expect(bench.model.lidBlock(.registrable, probeAt: probe).headline == unread)
}

/// Named bug this catches: the command that starts the mode was in sight, and the one that has
/// to run before it, once, was in the fold. So the first try ended with "command not found".
@MainActor
@Test func aBuildWithoutTheHelperNamesTheInstallationFirst() {
    let bench = WindowBench()
    bench.model.lidClosedHoldSeconds = 7_200
    bench.model.refresh()
    let install = "sudo install -o root -g wheel -m 755 /Applications/CoffeeBar.app/Contents/MacOS/coffee-bar-probe "
        + "/Library/PrivilegedHelperTools/coffee-bar-probe"
    let arm = "sudo /Library/PrivilegedHelperTools/coffee-bar-probe arm --ttl 7200"
    #expect(bench.model.lidBlock(.unavailable, probeAt: probe) == LidBlock(
        headline: off, explanation: """
            This build is not signed by coffee-bar's developer, so it cannot install a privileged helper. Lid-closed \
            mode still works with two commands that you run yourself.
            Once:
            \(install)
            Each time:
            \(arm)
            """,
        primary: .copyCommand("\(install) && \(arm)"), canEnd: false))
    // A signed build installs its own.
    #expect(bench.model.lidBlock(.registrable, probeAt: probe).explanation == approval)
    // Named bug this catches: beside the advice to replace an older copy, the button copied a
    // command that ran that copy as root.
    bench.mac.helper = .stale
    bench.model.refresh()
    #expect(bench.model.lidBlock(.unavailable, probeAt: probe).primary == .copyCommand("\(install) && \(arm)"))
    bench.mac.helper = .current
    bench.model.refresh()
    #expect(bench.model.lidBlock(.unavailable, probeAt: probe).explanation == command)
}

/// Named bug this catches: a Mac mini was told that it sleeps when you close the lid.
@MainActor
@Test func aMacWithoutALidIsNotToldThatItsLidPutsItToSleep() {
    let bench = WindowBench()
    bench.mac.lidSleeps = nil
    bench.model.refresh()
    #expect(bench.model.lidBlock(.registrable, probeAt: probe).headline == "Off. coffee-bar finds no lid on this Mac.")
    bench.mac.sleepIsOff = true
    bench.model.refresh()
    #expect(bench.model.lidBlock(.registrable, probeAt: probe).headline == "Sleep is switched off on this Mac.")
}

/// Named bug this catches: "On. The Mac stays awake", from a clock that runs, while macOS says
/// that sleep is on or says nothing.
@MainActor
@Test(arguments: [nil, false])
func aHoldThatMacOSDoesNotConfirmPromisesNothing(isOff: Bool?) async {
    let bench = WindowBench()
    await bench.arm(for: 3_600)
    bench.mac.sleepIsOff = isOff
    // Before the model has worked out whether it is over.
    bench.model.refresh()
    #expect(bench.model.lidHoldLeft != nil)
    #expect(bench.model.lidBlock(.registrable, probeAt: probe) == LidBlock(
        headline: "Lid-closed mode was started, and macOS does not confirm that it is on.", explanation: nil,
        primary: .restart, canEnd: true))
}

@MainActor
@Test func aHoldWithAKnownEndCanStartAgainAndEnd() async {
    let bench = WindowBench()
    await bench.arm(for: 10_080)
    #expect(bench.model.lidBlock(.registrable, probeAt: probe)
            == LidBlock(headline: "On. The Mac stays awake when you close the lid.", explanation: nil, primary: .restart, canEnd: true))
    bench.mac.lidSleeps = nil
    bench.model.refresh()
    #expect(bench.model.lidBlock(.registrable, probeAt: probe).headline == "On. Sleep is switched off on this Mac.")
    // Beside "Lid closed" in the sidebar.
    #expect(bench.model.lidHoldLeft?.short == "2 h 48 min")
}

// MARK: - The command of a build without the helper

@Test func theCopiedCommandHoldsForTheChosenTime() {
    // Named bug this catches: "How long" says 2 hours and the command that is copied has
    // no time in it, so the helper takes its own 8.
    #expect(HelperAvailability.unavailable.buttonAction(holdingFor: 7_200)
            == .copyCommand("sudo /Library/PrivilegedHelperTools/coffee-bar-probe arm --ttl 7200"))
    #expect(HelperAvailability.registrable.buttonAction(holdingFor: 7_200) == .arm)
    #expect(ServingModel.copiedNote("sudo /Library/PrivilegedHelperTools/coffee-bar-probe arm --ttl 7200") == """
        sudo /Library/PrivilegedHelperTools/coffee-bar-probe arm --ttl 7200 is on the clipboard. Paste it into \
        Terminal and run it there: coffee-bar never elevates its own privilege.
        """)
}

// MARK: - How long

@MainActor
@Test(arguments: [(14_400, [1_800, 3_600, 7_200, 14_400, 28_800, 43_200, 86_400]),
                  (16_200, [1_800, 3_600, 7_200, 14_400, 16_200, 28_800, 43_200, 86_400]),
                  // Out of the range, so what is in force is its end.
                  (400_000, [1_800, 3_600, 7_200, 14_400, 28_800, 43_200, 86_400])])
func theMenuOffersTheUsualTimesAndTheOneThatIsStored(stored: Int, offered: [Int]) {
    let settings = TokenMemorySettings()
    settings.setInteger(stored, forKey: SettingsKey.lidClosedHoldSeconds)
    let bench = WindowBench(settings: settings)
    #expect(bench.model.holdChoices == offered)
    #expect(offered.contains(bench.model.holdInForce))
    #expect(settings.integer(forKey: SettingsKey.lidClosedHoldSeconds) == stored, "looking changed the setting")
}
