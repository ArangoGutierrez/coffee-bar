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
                CopyLines(text: TapSnippet.claudeCode(socketPath: tap.socketPath), label: "Copy lines for Claude Code")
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
                CopyLines(text: TapSnippet.codex(port: codex.port, token: codex.token), label: "Copy lines for Codex",
                          isSecret: true)
                note(TokenText.codexOffNote)
            }
            note(TokenText.cursorNote)
            // Here too, because the details are out of reach once nobody counts.
            if tap.canDelete { DeleteTokensButton(tap: tap) }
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
        tap.lastCounted[tool].map { TokenText.time(of: $0, now: Date(), zone: .autoupdatingCurrent) }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct DeleteTokensButton: View {
    let tap: TokenTap
    @State private var isAsking = false

    var body: some View {
        Button("Delete all token counts…", role: .destructive) { isAsking = true }
            .disabled(!tap.canDelete)
            .confirmationDialog("Delete all token counts?", isPresented: $isAsking) {
                Button("Delete all", role: .destructive) { tap.deleteAll() }
            } message: {
                Text(TokenText.deleteQuestion(isCounting: tap.isCounting))
            }
    }
}
