// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import SwiftUI

/// What the panel says about an offer to make room.
struct RoomText: Equatable {
    let title: String
    let words: String
    /// `nil` where there is nothing to click.
    let yes: String?
    let no: String?

    /// It names every app: a click must not do what nobody could read.
    static func of(_ offer: RoomKeeper.Offer) -> RoomText {
        switch offer {
        case .quit(let apps):
            let names = unique(apps.map(\.name))
            let (it, have) = names.count == 1 ? ("it", "It has") : ("them", "They have")
            return RoomText(
                title: "Memory is low",
                words: "Quit \(Self.names(names)) to make room for the agents? \(have) not been used for "
                    + "\(Int(RoomKeeper.unused / 60)) minutes, and coffee-bar offers to open \(it) again afterwards.",
                yes: names.count == 1 ? "Quit \(names[0])" : "Quit \(names.count) apps", no: "Not now")
        case .waiting(let apps):
            return RoomText(title: "Making room", words: "Waiting for \(names(apps.map(\.name))) to quit.",
                            yes: nil, no: nil)
        case .reopen(let apps):
            return RoomText(title: "No agent needs the memory now", words: "Open \(names(apps.map(\.name))) again?",
                            yes: "Open again", no: "Leave closed")
        }
    }

    static func stillOpen(_ apps: [RunningApp]) -> String? {
        let open = unique(apps.map(\.name))
        guard !open.isEmpty else { return nil }
        return names(open) + (open.count == 1 ? " is still open. It" : " are still open. They")
            + " may be asking you something."
    }

    static let couldNotWrite = "coffee-bar could not write down which apps were open, so it quit none of them."

    static func names(_ names: [String]) -> String {
        let names = unique(names)
        return names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    private static func unique(_ names: [String]) -> [String] {
        names.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}

/// The offer in the panel, and what became of the last one. Nothing is drawn
/// while there is nothing to say.
struct RoomOfferView: View {
    let room: MakeRoom

    var body: some View {
        if let text = room.offer.map(RoomText.of) {
            VStack(alignment: .leading, spacing: 6) {
                Text(text.title).font(.caption).bold()
                // `verbatim`, because the names come from outside.
                Text(verbatim: text.words)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let yes = text.yes, let no = text.no {
                    HStack {
                        Button(action: accept) { Text(verbatim: yes).lineLimit(1).truncationMode(.middle) }
                        Button(no, action: decline).fixedSize()
                    }
                    .controlSize(.small)
                }
            }
            .font(.caption)
        }
        if room.couldNotWrite { AdvisoryRow(line: RoomText.couldNotWrite) }
        if let line = RoomText.stillOpen(room.stillOpen) { AdvisoryRow(line: line) }
    }

    private func accept() {
        if case .reopen = room.offer { room.reopen() } else { room.quit() }
    }

    private func decline() {
        if case .reopen = room.offer { room.leaveClosed() } else { room.notNow() }
    }
}
