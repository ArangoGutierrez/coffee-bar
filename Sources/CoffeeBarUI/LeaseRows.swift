// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// One request of an agent to stay awake, as the panel draws it.
struct LeaseRow: Identifiable, Equatable {
    let id: String
    /// Who asks, and what for. Both are the agent's own words.
    let what: String
    let until: String
}

/// The requests that hold the Mac, each with the button that ends it.
///
/// Every one of them can be reached: the list scrolls and leaves nothing out,
/// because a hold that nobody can see is the one thing this panel must not have.
struct LeaseRowsView: View {
    let rows: [LeaseRow]
    let paused: String?
    let revoke: (String) -> Void
    let allow: () -> Void

    nonisolated static let maximumListHeight: CGFloat = 168

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !rows.isEmpty {
                Text("Agent requests").font(.caption).bold()
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(rows) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: row.what)
                                    .lineLimit(2)
                                    .help(Text(verbatim: row.what))
                                HStack(alignment: .firstTextBaseline) {
                                    Text(verbatim: row.until).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Revoke") { revoke(row.id) }
                                        .controlSize(.small)
                                        .help("Ends this request and refuses new ones for an hour.")
                                        .accessibilityLabel(Text(verbatim: "Revoke \(row.what)"))
                                }
                            }
                            .font(.caption)
                        }
                    }
                }
                // The same two bounds as `AttentionListView`, for the same reasons.
                .frame(maxHeight: Self.maximumListHeight)
                .fixedSize(horizontal: false, vertical: true)
                .scrollBounceBehavior(.basedOnSize)
            }
            if let paused {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: paused).foregroundStyle(.secondary)
                    Spacer()
                    Button("Allow", action: allow).controlSize(.small)
                }
                .font(.caption)
            }
        }
    }
}
