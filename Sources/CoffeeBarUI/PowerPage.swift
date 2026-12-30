// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

struct PowerPage: View {
    @Bindable var model: ServingModel
    let availability: HelperAvailability
    private let probe = ServingModel.probePath(besideExecutable: Bundle.main.executableURL)

    var body: some View {
        SettingsForm(more: [model.lidClosedSummary(probeAt: probe, holdingFor: model.holdInForce,
                                                   availability: availability),
                            ServingModel.floorSleepNote, ServingModel.powerScopeNote].compactMap { $0 }) {
            // First, because it is the one with something to do and with a time that runs out.
            Section(SettingText.lidClosed) {
                LidClosedRows(model: model, availability: availability, probe: probe)
            }
            Section(SettingText.batteryAndScreen) {
                Picker(selection: $model.holdDisplayAwake) {
                    Text(ServingModel.displayLabel(for: false)).tag(false)
                    Text(ServingModel.displayLabel(for: true)).tag(true)
                } label: {
                    Text(SettingText.screen)
                    Text(SettingText.screenNote)
                }
                SettingRow(name: SettingText.floor, note: SettingText.floorNote) {
                    FloorSlider(model: model).frame(width: 190)
                }
                Toggle(isOn: $model.sleepsAtFloor) {
                    Text(SettingText.floorSleep)
                    Text(SettingText.floorSleepNote)
                }
            }
        }
    }
}
