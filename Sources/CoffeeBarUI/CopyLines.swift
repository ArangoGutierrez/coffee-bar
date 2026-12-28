// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

/// Lines for the user to paste somewhere: a button that copies them, and the
/// lines themselves for whoever wants to read them first.
struct CopyLines: View {
    let text: String
    let label: String

    var body: some View {
        Button(label) { Self.copy(text, to: .general) }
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

    static func copy(_ text: String, to board: NSPasteboard) {
        board.clearContents()
        board.setString(text, forType: .string)
    }
}
