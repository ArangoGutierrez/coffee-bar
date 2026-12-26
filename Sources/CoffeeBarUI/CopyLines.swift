// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

/// Lines for the user to paste somewhere: a button that copies them, and the
/// lines themselves for whoever wants to read them first.
struct CopyLines: View {
    let text: String
    let label: String
    var isSecret = false

    var body: some View {
        Button(label) { Self.copy(text, isSecret: isSecret, to: .general) }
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

    /// A secret stays on this Mac, and carries the mark by which clipboard
    /// managers know what to leave out of their history.
    static func copy(_ text: String, isSecret: Bool, to board: NSPasteboard) {
        board.prepareForNewContents(with: isSecret ? .currentHostOnly : [])
        board.setString(text, forType: .string)
        if isSecret { board.setString("", forType: .init("org.nspasteboard.ConcealedType")) }
    }
}
