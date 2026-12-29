// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import CoffeeBarCore
import SwiftUI

struct AgentsPage: View {
    let model: ServingModel

    var body: some View {
        SettingsForm(more: more) {
            Section { YourAgents(model: model, openCounts: { model.settingsPage = .tokens }) }
            Section {
                Button { model.settingsPage = .byHand } label: {
                    SettingRow(name: AgentText.byHand, note: SettingText.byHandNote) {
                        Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var more: [String] {
        [AgentText.intro, AgentText.whatThePluginIs]
            + (model.tokens?.missesOwnRequests == true ? [TokenText.ownRequests] : [])
    }
}

/// The same without the plugin, for whoever wants to see each line first, or runs
/// a tool that has none.
struct AgentsByHandPage: View {
    let model: ServingModel

    var body: some View {
        SettingsForm {
            Section("Hooks") {
                Caption(ServingModel.agentToolsLabel)
                // The whole of what the panel says in short.
                if let advisory = model.hookAdvisory { Caption(advisory) }
                if let advice = model.interruptAdvice { Caption(advice) }

                // Built over the list that the advisory is built over, so that no
                // tool gets advice without the lines that answer it.
                ForEach(AgentTool.hookTools, id: \.self) { tool in
                    HStack {
                        // The user's own answer to which tools they run. The panel
                        // speaks about no other.
                        Toggle(isOn: Binding(get: { model.advises(tool) },
                                             set: { model.setAdvises($0, for: tool) })) {
                            Text("~/" + (HookHealth.settingsPath(for: tool) ?? ""))
                                .font(.caption)
                                .monospaced()
                        }
                        .toggleStyle(.checkbox)

                        Spacer()

                        Button("Copy hook snippet") {
                            guard let snippet = HookSnippet.json(for: tool) else { return }
                            CopyLines.copy(snippet, to: .general)
                        }
                        // A list of buttons, read aloud, has no rows.
                        .accessibilityLabel("Copy the hook snippet for \(TokenText.name(of: tool))")

                        // In Finder and not in an editor. What the user merges goes
                        // into a file that has their own settings.
                        Button("Reveal") {
                            if let url = HookHealthReader.defaultURL(for: tool) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                        .accessibilityLabel("Reveal the hooks file of \(TokenText.name(of: tool))")
                    }
                }
            }
            Section("Requests from agents") { AgentSetup() }
            if let tokens = model.tokens {
                Section("All requests of Claude Code") { ClaudeTelemetry(tap: tokens) }
            }
        }
    }
}
