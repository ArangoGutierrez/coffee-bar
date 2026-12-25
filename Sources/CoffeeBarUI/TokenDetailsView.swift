// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import CoffeeBarCore
import SwiftUI
import UniformTypeIdentifiers

/// Every count there is, for the days the user picks.
struct TokenDetailsView: View {
    let tap: TokenTap
    @State private var period = TokenPeriod.today
    @State private var asksToDelete = false
    @State private var exportFailed = false

    var body: some View {
        let summary = tap.summary(of: period)
        let repositories = TokenText.repositoryRows(summary)
        VStack(alignment: .leading, spacing: 12) {
            Picker("Days", selection: $period) {
                ForEach(TokenPeriod.allCases, id: \.self) { Text($0.title) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 4) {
                Text(TokenText.headline(summary, isCounting: tap.isCounting)).font(.headline)
                if let battery = TokenText.batteryLine(summary) {
                    Text(battery).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            ForEach(tap.notices, id: \.self) { AdvisoryRow(line: $0) }

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(TokenText.toolRows(summary, claudeIsCounted: tap.wiring == .wired,
                                               codexIsCounted: tap.codexTap != nil), id: \.name) {
                        TokenRowView(row: $0)
                    }
                    if !repositories.isEmpty {
                        Divider()
                        HStack(spacing: 8) {
                            Text("Repository").frame(maxWidth: .infinity, alignment: .leading)
                            Text("Tokens")
                            Text("Battery")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                        ForEach(repositories, id: \.name) { TokenRowView(row: $0) }
                    }
                }
            }

            Text(TokenText.batteryNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if exportFailed { AdvisoryRow(line: TokenText.notExported) }

            HStack {
                Button("Export CSV…", action: export)
                Spacer()
                Button("Delete all…", role: .destructive) { asksToDelete = true }
            }
            .disabled(tap.isEmpty && tap.notices.isEmpty)
        }
        .padding(20)
        .frame(minWidth: 380, idealWidth: 420, minHeight: 320, idealHeight: 440)
        .confirmationDialog("Delete all token counts?", isPresented: $asksToDelete) {
            Button("Delete all", role: .destructive) { tap.deleteAll() }
        } message: {
            Text(TokenText.deleteQuestion)
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "coffee-bar-tokens-\(tap.today.text).csv"
        panel.begin { answer in
            guard answer == .OK, let url = panel.url else { return }
            exportFailed = (try? Data(tap.exportCSV().utf8).write(to: url, options: .atomic)) == nil
        }
    }
}

/// The window the details are in.
///
/// Made with AppKit like the floor's warning. The app has no windows of its own
/// at launch, and a `Window` scene would be one more for the system to restore.
@MainActor
final class TokenDetailsWindow: NSObject, NSWindowDelegate {
    static let shared = TokenDetailsWindow()
    private(set) var window: NSWindow?

    func show(_ tap: TokenTap) {
        let window = self.window ?? make(tap)
        self.window = window
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func make(_ tap: TokenTap) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: TokenDetailsView(tap: tap)))
        window.title = "Tokens"
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        let closing = window
        window = nil
        // Preferences may still be open, and it needs the Dock and the menu.
        let another = NSApp.windows.contains { $0 !== closing && $0.isVisible && $0.styleMask.contains(.titled) }
        if !another { NSApp.setActivationPolicy(.accessory) }
    }
}
