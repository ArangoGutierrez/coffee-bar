// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import SwiftUI

/// Today's tokens in the panel. A few lines, and the way to the rest.
struct TokenPanelSection: View {
    let tap: TokenTap
    let openDetails: () -> Void

    var body: some View {
        let today = tap.summary(of: .today)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Tokens").font(.headline)
                Spacer()
                Text(TokenPeriod.today.title).font(.caption).foregroundStyle(.secondary)
            }
            Group {
                Text(TokenText.headline(today, isCounting: tap.isCounting))
                if !tap.isOn { Text(TokenText.switchedOff) }
                if let battery = TokenText.batteryLine(today) { Text(battery) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            ForEach(TokenText.panelRows(today), id: \.name) { TokenRowView(row: $0) }
            ForEach(tap.notices, id: \.self) { AdvisoryRow(line: $0) }

            Button("Details…", action: openDetails)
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
