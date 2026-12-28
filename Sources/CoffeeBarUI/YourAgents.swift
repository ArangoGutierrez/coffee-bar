// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import CoffeeBarCore
import SwiftUI

/// The words around the rows. `AgentRow` has those inside.
enum AgentText {
    static let intro = """
        For Claude Code and Codex, one command installs the coffee-bar plugin. coffee-bar then keeps the Mac awake \
        while the agent works, counts its tokens, and lets it ask for the Mac by itself. You run the command: \
        coffee-bar writes to no settings file.
        """
    /// Said where the command is, because whoever runs it lets this happen.
    static let whatThePluginIs = """
        The plugin comes from github.com/ArangoGutierrez/coffee-bar. At each event of a session it starts a short \
        program that tells this app. In Claude Code a small part of it runs inside Claude Code itself, and hands \
        over what each request cost. To trust its hooks in Codex is to let Codex start that program.
        """
    static let byHand = "Set up by hand"
}

/// Every agent, how coffee-bar stands with it, and the one thing to do next. In
/// Settings and in the first-run sheet.
struct YourAgents: View {
    let model: ServingModel
    /// The folder of the running app's programs.
    var folder = Bundle.main.executableURL?.deletingLastPathComponent().path
    var home = FileManager.default.homeDirectoryForCurrentUser.path
    /// Whose lines are on the clipboard, as far as this window knows.
    @State private var copied: AgentTool?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your agents").font(.headline)
            Caption(AgentText.intro)
            ForEach(model.agentRows(folder: folder, home: home), id: \.tool) { row in
                AgentRowView(row: row, tap: model.tokens, copied: $copied)
            }
            Caption(AgentText.whatThePluginIs)
            if let tokens = model.tokens, tokens.missesOwnRequests { Caption(TokenText.ownRequests) }
        }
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
    }
}

struct AgentRowView: View {
    let row: AgentRow
    let tap: TokenTap?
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
        if let title = row.buttonTitle(isCopied: copied == row.tool) {
            Button(title.shown) { act() }.accessibilityLabel(title.spoken)
        }
    }

    private func act() {
        switch row.action {
        case .run(let command): copy(command)
        case .copyHooks: HookSnippet.json(for: row.tool).map(copy)
        case .details: if let tap { TokenDetailsWindow.shared.show(tap) }
        case nil: break
        }
    }

    private func copy(_ text: String) {
        CopyLines.copy(text, to: .general)
        copied = row.tool
    }
}

/// The same without the plugin, for whoever wants to see each line first, or runs
/// a tool that has none.
struct AgentsByHand: View {
    let model: ServingModel

    var body: some View {
        DisclosureGroup(AgentText.byHand) {
            VStack(alignment: .leading, spacing: 18) {
                Text("Hooks").font(.headline)
                Caption(ServingModel.agentToolsLabel)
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

                        Spacer()

                        Button("Copy hook snippet") {
                            guard let snippet = HookSnippet.json(for: tool) else { return }
                            CopyLines.copy(snippet, to: .general)
                        }

                        // In Finder and not in an editor. What the user merges goes
                        // into a file that has their own settings.
                        Button("Reveal") {
                            if let url = HookHealthReader.defaultURL(for: tool) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                    }
                }

                AgentSetup()
                if let tokens = model.tokens { ClaudeTelemetry(tap: tokens) }
            }
            .padding(.top, 10)
        }
    }
}

/// The lines with which Claude Code reports every request, its own too.
struct ClaudeTelemetry: View {
    let tap: TokenTap

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("All requests of Claude Code").font(.headline)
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
