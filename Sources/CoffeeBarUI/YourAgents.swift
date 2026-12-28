// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import CoffeeBarCore
import SwiftUI

/// The words around the rows. `AgentRow` has those inside.
enum AgentText {
    /// Never folded: whoever runs the command lets this happen.
    static let whatTheCommandDoes = """
        The command installs a plugin. At each event of a session it starts a short program that tells this app. \
        coffee-bar writes to no settings file.
        """
    static let intro = """
        For Claude Code and Codex, one command installs the coffee-bar plugin. coffee-bar then keeps the Mac awake \
        while the agent works, counts its tokens, and lets it ask for the Mac by itself. You run the command: \
        coffee-bar writes to no settings file.
        """
    static let whatThePluginIs = """
        The plugin comes from github.com/ArangoGutierrez/coffee-bar. At each event of a session it starts a short \
        program that tells this app. In Claude Code a small part of it runs inside Claude Code itself, and hands \
        over what each request cost. To trust its hooks in Codex is to let Codex start that program.
        """
    static let byHand = "Set up by hand"
}

/// What the plugin does, every agent with how coffee-bar stands with it, and the one thing
/// to do next. On the Agents page and in the first run, as rows of the form it is put in.
struct YourAgents: View {
    let model: ServingModel
    /// The folder of the running app's programs.
    var folder = Bundle.main.executableURL?.deletingLastPathComponent().path
    var home = FileManager.default.homeDirectoryForCurrentUser.path
    /// Nil where there is no way to the counts, as in the first run.
    var openCounts: (() -> Void)?
    /// Whose lines are on the clipboard, as far as this window knows.
    @State private var copied: AgentTool?

    var body: some View {
        // On the one view that is always there. The rows below it are rows of the form, and
        // each would do it once more.
        Caption(AgentText.whatTheCommandDoes)
            // It says what was just done, and the clipboard may hold something else soon.
            .task(id: copied) {
                guard copied != nil, (try? await Task.sleep(for: .seconds(3))) != nil else { return }
                copied = nil
            }
            .onAppear { model.refresh() }
            // Back from the terminal in which the command ran.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.refresh()
            }
        ForEach(model.agentRows(folder: folder, home: home), id: \.tool) { row in
            AgentRowView(row: row, openCounts: openCounts, copied: $copied)
        }
    }
}

struct AgentRowView: View {
    let row: AgentRow
    let openCounts: (() -> Void)?
    @Binding var copied: AgentTool?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: row.mark.symbol).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                // The button beside the name alone, so that a command has the
                // whole width.
                HStack(alignment: .firstTextBaseline) {
                    Text(TokenText.name(of: row.tool))
                        .accessibilityLabel(row.spokenName)
                    Spacer(minLength: 8)
                    button
                }
                Caption(row.line)
                if case .run(let command) = row.action {
                    Text(verbatim: command)
                        .font(.caption)
                        .monospaced()
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var button: some View {
        if row.action != .details || openCounts != nil, let title = row.buttonTitle(isCopied: copied == row.tool) {
            Button(title.shown) { act() }.accessibilityLabel(title.spoken)
        }
    }

    private func act() {
        switch row.action {
        case .run(let command): copy(command)
        case .copyHooks: HookSnippet.json(for: row.tool).map(copy)
        case .details: openCounts?()
        case nil: break
        }
    }

    private func copy(_ text: String) {
        CopyLines.copy(text, to: .general)
        copied = row.tool
    }
}

/// The lines with which Claude Code reports every request, its own too.
struct ClaudeTelemetry: View {
    let tap: TokenTap

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Caption(TokenText.claudeState(
                tap.wiring, last: tap.lastTelemetry.map { TokenText.time(of: $0, now: Date(), zone: .autoupdatingCurrent) },
                isOn: tap.isOn, pluginCounts: tap.countsClaudeRequests))
            if TokenText.offersClaudeLines(tap.wiring) {
                CopyLines(text: TapSnippet.claudeCode(socketPath: tap.socketPath), label: "Copy lines for Claude Code")
            }
        }
    }
}

/// A sentence below a heading or a control.
struct Caption: View {
    private let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
