// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import CoffeeBarCore

/// The position of the slider while somebody drags it.
///
/// The floor acts the moment it is stored: it releases holds. A drag passes
/// over every value on the way, so only the one it stops at is stored.
struct FloorDraft {
    /// The position to show, `nil` when the stored floor is the one to show.
    private(set) var shown: Int?
    private var isEditing = false

    /// SwiftUI says when an interaction begins and when it ends. Returns the
    /// value to store now, if there is one.
    mutating func editing(_ began: Bool) -> Int? {
        isEditing = began
        guard !began else { return nil }
        defer { shown = nil }
        return shown
    }

    /// Returns the value to store now, if there is one.
    mutating func move(to value: Double) -> Int? {
        guard isEditing else { return Int(value) }
        shown = Int(value)
        return nil
    }
}

/// The battery floor's one control, shared by Preferences and the quick start.
struct FloorSlider: View {
    let model: ServingModel
    /// Lives as long as one drag. The stored floor belongs to the model.
    @State private var draft = FloorDraft()

    var body: some View {
        // Built OVER `BatteryFloor.permitted`, so this view holds no bound of
        // its own. It does not call `BatteryFloor.bounded` and must not:
        // bounding lives at `PowerInputs.init` and in `WatchdogDecision`, and a
        // third site is one value corrected in two places by rules that can
        // disagree. Constructing the control over the range makes an
        // out-of-range position unreachable rather than corrected.
        HStack {
            Slider(
                value: Binding(
                    get: { Double(draft.shown ?? model.batteryFloorPercent) },
                    set: { store(draft.move(to: $0)) }
                ),
                in: Double(BatteryFloor.permitted.lowerBound)
                    ... Double(BatteryFloor.permitted.upperBound),
                step: Double(BatteryFloor.step),
                onEditingChanged: { store(draft.editing($0)) }
            )
            .accessibilityLabel("Battery floor")
            // `floorReadout` and not the stored setting. The stored value is
            // unbounded, so a readout built from it stated a floor the product
            // does not enforce (issue #68). A position under the pointer comes
            // from the permitted range, so it can be shown as it is.
            Text(draft.shown.map(ServingModel.floorLabel(for:)) ?? model.floorReadout)
                .monospacedDigit()
        }
    }

    private func store(_ value: Int?) {
        if let value { model.batteryFloorPercent = value }
    }
}
