// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

struct GeneralPage: View {
    @Bindable var model: ServingModel

    var body: some View {
        SettingsForm(more: [ServingModel.launchAtLoginNote, UpdateCheck.intervalNote]) {
            Section {
                // The one switch here that leaves something on the disk, so it says so, and
                // it does nothing before somebody asks. `LoginItemInstaller` refuses unless
                // the stored answer is yes.
                Toggle(isOn: $model.launchAtLogin) {
                    Text(SettingText.login)
                    Text(SettingText.loginNote)
                }
                LabeledContent {
                    // The press is the question, so it does not wait for the interval.
                    Button("Check now") { Task { await model.checkForUpdates() } }
                } label: {
                    Text(SettingText.updates)
                    // Always here, also before the first check: a check that fails in silence
                    // leaves nothing else behind.
                    Text("\(model.updateStatusLine) \(model.lastUpdateCheckLine)\n\(SettingText.updatesNote)")
                }
                SettingRow(name: PanelView.versionLine(from: Bundle.main.infoDictionary), note: SettingText.licence) {
                    Link("Terms", destination: PanelView.legalURL()).buttonStyle(.bordered)
                }
            }
        }
    }
}
