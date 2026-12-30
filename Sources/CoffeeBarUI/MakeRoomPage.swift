// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

struct MakeRoomPage: View {
    @Bindable var model: ServingModel

    var body: some View {
        SettingsForm {
            Section {
                Toggle(isOn: $model.quietEverythingElse) {
                    Text(ServingModel.quietOthersLabel)
                    Text(ServingModel.quietOthersCaption)
                }
            }
            if let room = model.room { Section { ListedAppsView(room: room) } }
        }
    }
}
