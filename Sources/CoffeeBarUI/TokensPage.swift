// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import CoffeeBarCore
import SwiftUI
import UniformTypeIdentifiers

/// The switch, and every count there is, for the days the user picks.
struct TokensPage: View {
    let tap: TokenTap
    @State private var period = TokenPeriod.today
    @State private var exportFailed = false

    var body: some View {
        let summary = tap.summary(of: period)
        let repositories = TokenText.repositoryRows(summary)
        SettingsForm(more: [TokenText.whatIsKept, TokenText.batteryNote]
                     + (tap.missesOwnRequests ? [TokenText.ownRequests] : [])) {
            Section {
                Toggle(isOn: Binding(get: { tap.isOn }, set: { tap.setOn($0) })) {
                    Text(SettingText.countTokens)
                    Text(SettingText.countTokensNote)
                }
                ForEach(tap.notices, id: \.self) { AdvisoryRow(line: $0) }
            }
            Section {
                Picker("Days", selection: $period) {
                    ForEach(TokenPeriod.allCases, id: \.self) { Text($0.title) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                VStack(alignment: .leading, spacing: 4) {
                    Text(TokenText.headline(summary, isCounting: tap.isCounting)).font(.headline)
                    if let why = TokenText.whyNothingIsCounted(isOn: tap.isOn, isCounting: tap.isCounting,
                                                               hasNotices: !tap.notices.isEmpty) { Caption(why) }
                    if let battery = TokenText.batteryLine(summary) { Caption(battery) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(TokenText.toolRows(summary, claudeIsCounted: tap.isCounted(.claudeCode),
                                               codexIsCounted: tap.isCounted(.codex)), id: \.name) {
                        TokenRowView(row: $0)
                    }
                }
                if !repositories.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        // Hidden from VoiceOver: each row says which number is which.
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
            Section {
                if exportFailed { AdvisoryRow(line: TokenText.notExported) }
                HStack {
                    Button("Export CSV…", action: export).disabled(tap.isEmpty)
                    Spacer()
                    DeleteTokensButton(tap: tap)
                }
            }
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

/// A name, its tokens and its battery, in columns that line up between rows.
struct TokenRowView: View {
    let row: TokenRow

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // `verbatim`, because a repository's name comes from outside and
            // `Text` would read it as Markdown.
            Text(verbatim: row.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: row.tokens)
                .foregroundStyle(.secondary)
                .fixedSize()
            Text(verbatim: row.battery)
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
        .font(.caption)
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.spoken))
    }
}
