// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import SwiftUI

/// Preferences for the requests of agents: what they are, and the lines that
/// give an agent the tool.
struct AgentSetup: View {
    struct Row: Equatable {
        let place: String
        let lines: String
    }

    static let what = """
        An agent can ask coffee-bar to keep the Mac awake, for up to \
        \(LeaseRequest.seconds.upperBound / 3_600) hours at a time, and can read how much battery is left and \
        whether the Mac is busy. You see each request in the panel, with its reason, and can revoke it. Off and \
        the battery floor always win.
        """
    static let plugin = """
        Claude Code: run this in a terminal. The plugin brings the tools and also wires the hooks, so there is \
        nothing to paste into its settings. Needs Claude Code \(HookHealth.interruptNeedsVersion) or later.
        """
    static let moveFirst = """
        macOS runs this copy of coffee-bar from a temporary path. Move it to Applications and open it from there \
        to get the lines for your agents.
        """

    /// The folder of the running app's programs.
    var folder = Bundle.main.executableURL?.deletingLastPathComponent().path
    var home = FileManager.default.homeDirectoryForCurrentUser.path

    /// Nothing when the lines would name a path that does not last.
    static func rows(folder: String?, home: String) -> [Row] {
        guard let path = folder.flatMap(ControlSnippet.lastingPath(ofCommandIn:)) else { return [] }
        let first = ControlSnippet.pluginLine(command: path, home: home).map { [Row(place: plugin, lines: $0)] } ?? []
        return first + AgentTool.hookTools.compactMap { tool in
            guard let place = ControlSnippet.place(for: tool),
                  let lines = ControlSnippet.lines(for: tool, command: path) else { return nil }
            return Row(place: place, lines: lines)
        }
    }

    var body: some View {
        let rows = Self.rows(folder: folder, home: home)
        VStack(alignment: .leading, spacing: 18) {
            Text("Requests from agents").font(.headline)
            note(Self.what)
            ForEach(rows, id: \.place) { row in
                note(row.place)
                CopyLines(text: row.lines, label: "Copy lines")
            }
            if rows.isEmpty { AdvisoryRow(line: Self.moveFirst) }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
