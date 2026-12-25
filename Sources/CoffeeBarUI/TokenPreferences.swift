// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import CoffeeBarCore
import SwiftUI

/// Who is counted, and the lines that make an agent report here.
///
/// The app prints the lines and never writes them: the settings files are the
/// user's.
struct TokenPreferences: View {
    let tap: TokenTap
    @State private var port = ""
    @State private var portIsRefused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Tokens").font(.headline)
            note(TokenText.whatIsKept)
            ForEach(tap.notices, id: \.self) { AdvisoryRow(line: $0) }

            note(TokenText.claudeState(tap.wiring, lastCounted: lastCounted(.claudeCode)))
            if TokenText.offersClaudeLines(tap.wiring) {
                lines(TapSnippet.claudeCode(socketPath: tap.socketPath), label: "Copy lines for Claude Code")
            }

            Toggle("Count Codex tokens", isOn: Binding(get: { tap.codexTap != nil },
                                                       set: { tap.setCountsCodex($0) }))
            note(TokenText.codexNote)
            if let codex = tap.codexTap {
                if let state = TokenText.codexState(tap.codexIntakeState, port: codex.port,
                                                    lastCounted: lastCounted(.codex)) { note(state) }
                HStack {
                    Text("Port")
                    TextField("Port", text: $port)
                        .labelsHidden()
                        .frame(width: 70)
                        .onSubmit(usePort)
                    Button("Use port", action: usePort).disabled(port == String(codex.port))
                }
                if portIsRefused { AdvisoryRow(line: TokenText.portRange) }
                lines(TapSnippet.codex(port: codex.port, token: codex.token), label: "Copy lines for Codex")
                note(TokenText.codexOffNote)
            }
            note(TokenText.cursorNote)
        }
        .onChange(of: tap.codexTap, initial: true) { _, codex in
            port = codex.map { String($0.port) } ?? ""
            portIsRefused = false
        }
        .onAppear { tap.readSettings() }
        // Back from the editor the lines were pasted into.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            tap.readSettings()
        }
    }

    private func usePort() {
        portIsRefused = !(Int(port).map(tap.setCodexPort) ?? false)
    }

    private func lastCounted(_ tool: AgentTool) -> String? {
        tap.lastCounted[tool].map { ServingModel.clockTime($0) }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func lines(_ text: String, label: String) -> some View {
        Button(label) {
            let board = NSPasteboard.general
            board.clearContents()
            board.setString(text, forType: .string)
        }
        DisclosureGroup("Show the lines") {
            Text(verbatim: text)
                .font(.caption)
                .monospaced()
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.caption)
    }
}
