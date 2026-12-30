// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// A warning, and the way to the page where the rest of it stands.
struct PanelNoticeRow: View {
    let notice: PanelNotice
    let show: (SettingsPage) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            // One of them has a command in it that is meant for a terminal.
            AdvisoryRow(line: notice.line).textSelection(.enabled)
            if let page = notice.page {
                Spacer(minLength: 8)
                Button("Show") { show(page) }
                    .controlSize(.small)
                    .accessibilityLabel("Show \(page.title) in Settings")
            }
        }
    }
}
