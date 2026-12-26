// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import SwiftUI

/// The list of apps that may make room, in Preferences. The user picks from what
/// runs, and nothing is on it by default.
struct ListedAppsView: View {
    let room: MakeRoom

    static let caption = "Apps you can do without while an agent works. When memory runs low, coffee-bar offers to quit "
        + "the ones you have not used for \(Int(RoomKeeper.unused / 60)) minutes, and to open them again afterwards. "
        + "It quits nothing unless you click."

    @State private var choices: [RunningApp] = []
    @Environment(\.controlActiveState) private var activity

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Self.caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(room.listed) { app in
                HStack {
                    Text(verbatim: app.name).lineLimit(1).truncationMode(.middle).help(Text(verbatim: app.id))
                    Spacer()
                    Button("Remove") { room.remove(app.id) }
                        .controlSize(.small)
                        .accessibilityLabel(Text(verbatim: "Remove \(app.name)"))
                }
            }
            Menu("Add an app") {
                ForEach(choices, id: \.id) { app in
                    Button { room.add(app) } label: { Text(verbatim: app.name) }
                }
                if choices.isEmpty {
                    Text("No other open app can be listed")
                    Text("Terminals, editors and agents that coffee-bar knows never make room")
                }
            }
            .fixedSize()
        }
        // The user opens the app they want to list and comes back here.
        .onAppear { choices = room.choices() }
        .onChange(of: activity) { choices = room.choices() }
        .onChange(of: room.listed) { choices = room.choices() }
    }
}
