// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI
import Testing
import CoffeeBarCore
import CoffeeBarPower
import CoffeeBarTestSupport
@testable import CoffeeBarUI

// The floor used to apply at every notch the slider passed. Dragging from 15 to
// 20 on a Mac at 40% is harmless; dragging through 45 on the way to 30 dropped
// the hold, and with it the agent's awake time.

@Test func draggingStoresNothingUntilRelease() {
    var draft = FloorDraft()
    #expect(draft.editing(true) == nil)
    #expect(draft.move(to: 20) == nil)
    #expect(draft.shown == 20)
    #expect(draft.move(to: 35) == nil)
    #expect(draft.shown == 35, "the number beside the slider has to follow the pointer")
    #expect(draft.editing(false) == 35)
    #expect(draft.shown == nil)
    #expect(draft.editing(false) == nil, "a second release stored the value again")
}

@Test func aMoveNobodyAnnouncedStoresAtOnce() {
    // SwiftUI announces every interaction measured so far: pointer, arrow key
    // and VoiceOver. A move that arrives without one has no release to wait for,
    // so holding on to it would lose it.
    var draft = FloorDraft()
    #expect(draft.move(to: 25) == 25)
    #expect(draft.shown == nil)
}

@Test func pressingWithoutMovingStoresNothing() {
    // Named bug this catches: a click on the knob writing the bounded value over
    // a stored one the user never touched.
    var draft = FloorDraft()
    #expect(draft.editing(true) == nil)
    #expect(draft.editing(false) == nil)
}

// MARK: - The control itself

private final class CountingSettings: SettingsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var writes: [Int] = []
    var floors: [Int] { lock.lock(); defer { lock.unlock() }; return writes }
    func bool(forKey key: String) -> Bool? { nil }
    func setBool(_ value: Bool, forKey key: String) {}
    func integer(forKey key: String) -> Int? { nil }
    func setInteger(_ value: Int, forKey key: String) {
        guard key == SettingsKey.batteryFloorPercent else { return }
        lock.lock(); writes.append(value); lock.unlock()
    }
    func stringArray(forKey key: String) -> [String]? { nil }
    func setStringArray(_ value: [String], forKey key: String) {}
}

private struct OnPower: PowerReadingProviding {
    func read() -> PowerReading { PowerReading(source: .ac, percent: 80) }
}

@MainActor
private func firstSlider(in view: NSView) -> NSSlider? {
    if let slider = view as? NSSlider { return slider }
    return view.subviews.lazy.compactMap { firstSlider(in: $0) }.first
}

@MainActor
@Test func anArrowKeyOnTheRealSliderStoresOneValue() async throws {
    // Drives the wiring between AppKit, SwiftUI and `FloorDraft`.
    //
    // An arrow key and not a mouse drag, for two reasons that were measured.
    // AppKit tracks a drag by the physical button, so a posted one never moves
    // the knob. And its tracking loop ends this process with exit code 0, which
    // skips every test after it and still reads as a pass.
    _ = NSApplication.shared
    let settings = CountingSettings()
    let model = ServingModel(reader: OnPower(), settings: settings)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 60),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.contentView = NSHostingView(rootView: FloorSlider(model: model).frame(width: 380))
    window.orderFrontRegardless()
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(200))

    let content = try #require(window.contentView)
    let slider = try #require(firstSlider(in: content), "SwiftUI no longer draws a Slider with NSSlider")
    let rightArrow = "\u{F703}"
    let key = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: rightArrow,
        charactersIgnoringModifiers: rightArrow, isARepeat: false, keyCode: 124))
    window.makeFirstResponder(slider)
    slider.keyDown(with: key)
    try await Task.sleep(for: .milliseconds(100))

    #expect(settings.floors == [BatteryFloor.default + BatteryFloor.step])
    #expect(model.batteryFloorPercent == BatteryFloor.default + BatteryFloor.step)
}

// MARK: - Where it is used

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func uiCode(_ name: String) throws -> String {
    swiftCodeWithoutComments(try String(
        contentsOf: packageRoot.appending(path: "Sources/CoffeeBarUI/\(name)"), encoding: .utf8))
}

@Test func bothSurfacesUseTheOneFloorSlider() throws {
    for name in ["PreferencesView.swift", "QuickStartView.swift"] {
        let code = try uiCode(name)
        #expect(code.contains("FloorSlider(model: model)"), "\(name) has no floor slider")
        // A second slider over the floor is a second rule for when it applies.
        #expect(!code.contains("batteryFloorPercent"), "\(name) binds the floor itself")
        #expect(!code.contains("BatteryFloor."), "\(name) builds its own floor control")
    }
}

@MainActor
@Test func bothSurfacesSayWhenTheFloorSleepsTheMac() throws {
    // The user who sets the floor is the one it will put to sleep.
    let idle = "\(Int(FloorSleepGate.requiredIdle / 60)) minutes"
    let warning = "\(Int(FloorSleepGate.warningLength)) seconds"
    for sentence in [ServingModel.floorSleepNote, ServingModel.quickStartFloorQuestion] {
        #expect(sentence.contains(idle) && sentence.contains(warning), "\(sentence)")
        #expect(sentence.contains("In Auto and On") && sentence.contains("another app"), "\(sentence)")
    }

    // Beside the controls it is about, and under both, for the reason
    // `powerScopeNote` gives: a paragraph above a slider reads as that slider's.
    let prefs = try uiCode("PreferencesView.swift")
    #expect(braceDepth(atFirst: "ServingModel.floorSleepNote", in: prefs)
            == braceDepth(atFirst: "Text(\"Power\")", in: prefs))
    let hold = try #require(prefs.range(of: "LidClosedHold.permitted"))
    let note = try #require(prefs.range(of: "ServingModel.floorSleepNote"))
    #expect(hold.upperBound < note.lowerBound)

    // The switch sits on the sentence that says what it switches.
    let toggle = "Toggle(ServingModel.floorSleepLabel, isOn: $model.sleepsAtFloor)"
    #expect(braceDepth(atFirst: toggle, in: prefs) == braceDepth(atFirst: "Text(\"Power\")", in: prefs))
    let control = try #require(prefs.range(of: toggle))
    #expect(hold.upperBound < control.lowerBound && control.upperBound < note.lowerBound)
}

@Test func theFloorSliderIsDrawnUnconditionally() throws {
    // `everyMovedControlIsRenderedAsUnconditionallyAsTheHeadingsAboveIt` holds
    // the use of this view. This holds its inside: the `struct`, `body` and the
    // `HStack` are the three braces, and nothing else may enclose the control.
    let code = try uiCode("FloorSlider.swift")
    #expect(braceDepth(atFirst: "Slider(", in: code) == 3)
    #expect(braceDepth(atFirst: "Text(", in: code) == 3)
}

@Test func theFloorSliderTellsItsDraftWhenADragBeginsAndEnds() throws {
    // The one line no test above can miss for us: without it every move is one
    // that nobody announced, and the floor applies at each notch again.
    let code = try uiCode("FloorSlider.swift")
    #expect(code.contains("onEditingChanged: { store(draft.editing($0)) }"))
    #expect(code.contains("set: { store(draft.move(to: $0)) }"))
}
