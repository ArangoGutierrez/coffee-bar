// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

struct PowerPage: View {
    @Bindable var model: ServingModel

    var body: some View {
        SettingsForm(more: [ServingModel.floorSleepNote, ServingModel.powerScopeNote]) {
            Section {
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
