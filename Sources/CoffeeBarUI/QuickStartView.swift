// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// The first run (issue #52): the agents, and what holds without a question.
///
/// Whoever updates sees it once too, so nothing here may change what they chose. The one
/// thing it does is what the Agents page does, through the same rows. It asked for the
/// screen and the battery floor as well until 0.3.1. Both have a value that suits most, and
/// the page says which and where.
public struct QuickStartView: View {
    /// Inside the settings window as it opens the first time.
    static let size = CGSize(width: 520, height: 460)

    let model: ServingModel

    public init(model: ServingModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(ServingModel.quickStartIntro)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.top, 20)

            SettingsForm {
                Section { YourAgents(model: model) }
                Section { Caption(model.floorSentence) }
            }

            Divider()

            // Two ways out that are not the same. "Ask me later" records nothing, so the page
            // is back at the next start. Below the page, in sight at every length of it.
            HStack {
                Button(ServingModel.quickStartDeferLabel) { model.deferQuickStart() }
                Spacer()
                Button(ServingModel.quickStartFinishLabel) { model.completeQuickStart() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}
