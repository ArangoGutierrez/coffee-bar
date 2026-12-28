// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// What is left of lid-closed mode, as the panel and the window draw it.
public struct LidHoldLeft: Equatable, Sendable {
    /// 1 at the start, 0 at the end.
    let share: Double
    let text: String
    /// Without the end, for a place with no room.
    let short: String
}

/// The time left as a bar that empties, with the same in words under it.
struct LidHoldBar: View {
    let left: LidHoldLeft

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: left.share)
                .progressViewStyle(.linear)
                .tint(BrandPalette.color(.state, scheme: colorScheme, contrast: contrast))
                .accessibilityHidden(true)
            Text(verbatim: left.text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Lid-closed mode in the panel, only while it is on: the time left, and what can be
/// done about it. Setting it up stays in the settings window (issue #56).
struct LidHoldSection: View {
    let model: ServingModel
    let left: LidHoldLeft
    /// A button here was clicked, so the panel shows the answer. It does that itself,
    /// because this section is gone once the mode is.
    let clicked: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(SettingsPage.lidClosed.title).font(.caption).bold()
                Spacer()
                if model.helperIsBusy { ProgressView().controlSize(.mini) }
            }
            LidHoldBar(left: left)
            HStack(spacing: 8) {
                Button(model.restartLidHoldLabel) {
                    clicked()
                    Task {
                        await model.askHelper {
                            await model.restartLidHold {
                                await PrivilegedHelperClient().arm(seconds: model.holdInForce)
                            }
                        }
                    }
                }
                Button("End") {
                    clicked()
                    Task { await model.askHelper { await model.endLidHold() } }
                }
                .accessibilityLabel(ServingModel.endLidHoldLabel)
            }
            .controlSize(.small)
            .disabled(model.helperIsBusy)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}
