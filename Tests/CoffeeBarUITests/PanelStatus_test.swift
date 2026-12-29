// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import CoffeeBarPower
import Testing
@testable import CoffeeBarUI

private let held = "Keeping the Mac awake"
private let free = "The Mac may sleep"

@MainActor
private func says(_ bench: WindowBench, _ headline: String, _ why: String,
                  _ place: SourceLocation = #_sourceLocation) {
    bench.model.refresh()
    #expect(bench.model.panelStatus == PanelStatus(headline: headline, why: why), sourceLocation: place)
}

// MARK: - The table in section 5 of the windows design

@MainActor
@Test func thePanelSaysForWhomTheMacIsKeptAwake() {
    let bench = WindowBench()
    says(bench, free, "No agent is working")

    bench.hear("UserPromptSubmit", "a")
    says(bench, held, "1 agent is working")
    bench.hear("UserPromptSubmit", "b")
    says(bench, held, "2 agents are working")

    bench.hear("Stop", "a")
    bench.hear("Stop", "b")
    says(bench, free, "No agent is working")

    bench.ask("c")
    says(bench, held, "An agent asked for your permission")

    bench.model.intent = .serve
    says(bench, held, "You switched it on")
    bench.model.intent = .stop
    says(bench, free, "Switched off")
}

@MainActor
@Test func workThatAFailedTurnLeftIsNoPrompt() {
    let bench = WindowBench()
    bench.hear("UserPromptSubmit")
    bench.hear("Stop", "s", in: "/Users/x/src/coffee-bar", #","background_tasks":[{"type":"local_bash","status":"running"}]"#)
    says(bench, held, "1 agent is working")
    bench.hear("UserPromptSubmit")
    bench.hear("StopFailure")
    says(bench, held, "An agent left work running")
    bench.ask("c")
    says(bench, held, "An agent asked for your permission")
    // The prompt no longer holds after 15 minutes, and what was left does.
    bench.pass(900)
    says(bench, held, "An agent left work running")
}

@MainActor
@Test func aPromptBesideAServerIsTheReasonForAsLongAsAPromptHolds() {
    let bench = WindowBench()
    bench.hear("UserPromptSubmit")
    bench.hear("Stop", in: "/Users/x/src/coffee-bar", #","background_tasks":[{"type":"local_bash","status":"running"}]"#)
    bench.hear("UserPromptSubmit")
    bench.ask("s")
    bench.pass(899)
    says(bench, held, "An agent asked for your permission")
    bench.pass(1)
    says(bench, held, "An agent left work running")
}

@MainActor
@Test func aRequestIsTheReasonOnlyWhereNoSessionWorks() throws {
    let bench = WindowBench()
    bench.model.refresh()
    let request = try LeaseRequest(id: "r", holder: "codex", reason: "nightly run", seconds: 600)
    _ = bench.model.answer(.hold(request))
    try #require(bench.model.leaseRows.count == 1, "the request was not granted, so nothing below is about one")
    says(bench, held, "An agent asked for it")
    bench.hear("UserPromptSubmit")
    says(bench, held, "1 agent is working")
}

@MainActor
@Test func aHoldWithATimeSaysHowMuchOfItIsLeft() {
    let bench = WindowBench()
    bench.model.startManualHold(for: 1_800)
    says(bench, held, "For 30 more minutes")
    // 21 min 10 s. Rounded up, as on the button that ends it.
    bench.pass(530)
    says(bench, held, "For 22 more minutes")
    bench.pass(1_230)
    says(bench, held, "For 1 more minute")
    bench.pass(41)
    says(bench, free, "No agent is working")
}

@MainActor
@Test func thePanelSaysWhenTheScreenStaysOnToo() {
    let bench = WindowBench()
    bench.model.holdDisplayAwake = true
    says(bench, free, "No agent is working")
    bench.hear("UserPromptSubmit")
    says(bench, held, "1 agent is working, screen on")
}

@MainActor
@Test func thePanelNeverSaysMaySleepWhileSleepIsSwitchedOff() async {
    // Named bug this catches: the lid closed for the night, and a panel that says that
    // the Mac may sleep while it burns the battery.
    let bench = WindowBench()
    await bench.arm(for: 3_600)
    says(bench, held, "Lid-closed mode is on")

    // Whoever switched sleep off elsewhere: no end that this app knows.
    let other = WindowBench()
    other.mac.sleepIsOff = true
    says(other, "The Mac stays awake", "Sleep is switched off on this Mac")
    other.model.intent = .stop
    says(other, "The Mac stays awake", "Sleep is switched off on this Mac")
    other.mac.power = PowerReading(source: .battery, percent: 5)
    says(other, "The Mac stays awake", "Sleep is switched off on this Mac")

    // A hold of its own is the better reason.
    other.mac.power = PowerReading(source: .ac, percent: 80)
    other.model.intent = .serve
    says(other, held, "You switched it on")

    // What nobody could read is no news, here as in `coffeebar status`.
    other.model.intent = .stop
    other.mac.sleepIsOff = nil
    says(other, free, "Switched off")
}

@MainActor
@Test func theStatusChangesWithTheAnswerOfTheHelperAndNotAtTheNextTick() async {
    let bench = WindowBench()
    bench.mac.hasHelper = true
    bench.model.refresh()
    await bench.model.askHelper { [model = bench.model, mac = bench.mac] in
        await model.startLidHold {
            mac.sleepIsOff = true
            return .armed(seconds: 3_600)
        }
    }
    #expect(bench.model.panelStatus == PanelStatus(headline: held, why: "Lid-closed mode is on"))
    await bench.model.askHelper { [model = bench.model] in await model.endLidHold() }
    #expect(bench.model.panelStatus == PanelStatus(headline: free, why: "No agent is working"))
}

@MainActor
@Test func thePanelNamesWhatStopsAHold() {
    let bench = WindowBench()
    bench.model.batteryFloorPercent = 20
    bench.hear("UserPromptSubmit")
    bench.mac.power = PowerReading(source: .battery, percent: 18)
    // The floor and not the charge: the foot of the panel has the charge.
    says(bench, free, "Battery at its floor, 20%")

    bench.mac.power = PowerReading(source: .unknown, percent: nil)
    says(bench, free, "The battery cannot be read")

    bench.mac.power = PowerReading(source: .ac, percent: 80)
    bench.mac.takesHolds = false
    says(bench, free, "macOS did not take the hold")
}

@MainActor
@Test func aRefusedOnLeavesTheFloorAsTheReason() {
    // The control is back on Auto and nobody works, so without this the panel would say
    // that no agent is working, to somebody who has just clicked On.
    let bench = WindowBench()
    bench.mac.power = PowerReading(source: .battery, percent: 12)
    bench.model.refresh()
    bench.model.intent = .serve
    #expect(bench.model.intent == .auto)
    says(bench, free, "Battery at its floor, 15%")
    // Off is what the user chose, whatever the battery says.
    bench.model.intent = .stop
    says(bench, free, "Switched off")
}

/// Named bug this catches: in lid-closed mode with no agent at work, the panel had the full cup
/// and the menu bar above it the empty one.
@MainActor
@Test func theCupInTheMenuBarIsFullWheneverTheMacStaysAwake() {
    let bench = WindowBench()
    bench.model.refresh()
    #expect(!bench.model.isAwake)
    bench.mac.sleepIsOff = true
    bench.model.refresh()
    #expect(bench.model.isAwake && !bench.model.isServing)
    bench.mac.sleepIsOff = false
    bench.hear("UserPromptSubmit")
    bench.model.refresh()
    #expect(bench.model.isAwake && bench.model.isServing)
}
