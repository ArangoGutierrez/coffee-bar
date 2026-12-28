// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import SwiftUI

/// The switch, what is kept, and the way to get rid of it. `YourAgents` has who is
/// counted.
struct TokenPreferences: View {
    let tap: TokenTap

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Tokens").font(.headline)
            Toggle("Count tokens", isOn: Binding(get: { tap.isOn }, set: { tap.setOn($0) }))
            Caption(TokenText.whatIsKept)
            ForEach(tap.notices, id: \.self) { AdvisoryRow(line: $0) }
            // Here too, because the details are out of reach once nobody counts.
            if tap.canDelete { DeleteTokensButton(tap: tap) }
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
