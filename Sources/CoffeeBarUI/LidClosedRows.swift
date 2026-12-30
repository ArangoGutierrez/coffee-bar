// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

/// Lid-closed mode, on the page Power: the battery floor ends the mode, so whoever sets
/// the one needs to see the other.
struct LidClosedRows: View {
    let model: ServingModel
    let availability: HelperAvailability
    let probe: String

    var body: some View {
        status
        Picker(selection: Binding(get: { model.holdInForce }, set: { model.lidClosedHoldSeconds = $0 })) {
            ForEach(model.holdChoices, id: \.self) { Text(ServingModel.holdLabel(for: $0)).tag($0) }
        } label: {
            Text(SettingText.holdLength)
            Text(SettingText.holdLengthNote(availability))
        }
        if model.registeredHelperIsActive {
            SettingRow(name: SettingText.helper, note: SettingText.helperNote) {
                Button(ServingModel.removeHelperLabel) {
                    Task { await model.askHelper { await model.removeRegisteredHelper().statusLine } }
                }
                .disabled(model.helperIsBusy)
            }
        }
    }

    private var status: some View {
        let block = model.lidBlock(availability, probeAt: probe)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(block.headline).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if model.helperIsBusy { ProgressView().controlSize(.small) }
            }
            if let left = model.lidHoldLeft { LidHoldBar(left: left) }
            // Before the click: macOS shows no question for a daemon, so whoever waits for
            // one waits for nothing.
            if let explanation = block.explanation { Caption(explanation).textSelection(.enabled) }
            if block.primary != nil || block.canEnd {
                HStack(spacing: 8) {
                    if let primary = block.primary { button(primary) }
                    if block.canEnd {
                        Button("End") { Task { await model.askHelper { await model.endLidHold() } } }
                            .accessibilityLabel(ServingModel.endLidHoldLabel)
                    }
                }
                .disabled(model.helperIsBusy)
            }
            if let line = model.helperLine ?? model.lidHoldEnded { Caption(line).textSelection(.enabled) }
            if let advisory = model.staleHelperAdvisory(probeAt: probe, availability: availability) {
                // It has a command in it.
                AdvisoryRow(line: advisory).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func button(_ primary: LidBlock.Button) -> some View {
        switch primary {
        case .restart:
            Button(model.restartLidHoldLabel) {
                Task {
                    await model.askHelper {
                        await model.restartLidHold { await PrivilegedHelperClient().arm(seconds: model.holdInForce) }
                    }
                }
            }
        case .arm:
            Button(availability.buttonTitle) {
                Task {
                    await model.askHelper {
                        await model.startLidHold { await PrivilegedHelperClient().arm(seconds: model.holdInForce) }
                    }
                }
            }
        case .copyCommand(let command):
            Button(availability.buttonTitle) {
                CopyLines.copy(command, to: .general)
                Task { await model.askHelper { ServingModel.copiedNote(command) } }
            }
        }
    }
}
