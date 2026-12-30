// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import SwiftUI

/// Every open session under what it is doing. The model decides the group, the order and
/// the words, and this draws them.
///
/// `verbatim` wherever a name comes from a folder: somebody else may have chosen it, and
/// `Text` would read it as Markdown.
struct SessionListView: View {
    let sessions: [PanelSession]

    /// Five rows with names of two lines under their three headings, then the list scrolls.
    /// An endless one takes the foot of the panel off the screen, and with it the way to
    /// Settings and Quit.
    nonisolated static let maximumHeight: CGFloat = 340

    var body: some View {
        if sessions.isEmpty {
            Caption(PanelSession.none)
        } else {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(SessionRow.Group.allCases, id: \.self) { group in
                        let rows = sessions.filter { $0.group == group }
                        if !rows.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(group.title)
                                    .font(.caption).bold()
                                    .foregroundStyle(.secondary)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(rows, content: PanelSessionRow.init)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // A maximum, so that a short list is not padded. And fixed at what comes out of
            // it: the list is the only part of the panel that can shrink, and without this
            // the panel took every missing point out of it, down to nothing.
            .frame(maxHeight: Self.maximumHeight)
            .fixedSize(horizontal: false, vertical: true)
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct PanelSessionRow: View {
    let row: PanelSession

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: row.group.symbol).font(.caption).frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                // "claude · coffee-bar [release-v040] (87ed91c1)" is too long for one line, and
                // its middle is what tells the sessions apart.
                Text(verbatim: row.drawnName).lineLimit(2).truncationMode(.middle).help(Text(verbatim: row.name))
                if let below = row.below { Caption(below) }
                if let hold = row.hold { Caption(hold) }
            }
            Spacer(minLength: 8)
            Text(verbatim: row.right).font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [row.spoken, row.hold].compactMap { $0 }.joined(separator: ", ")))
    }
}
