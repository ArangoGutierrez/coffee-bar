// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import SwiftUI

/// The words of the rows in the settings window. The whole sentences are under "More
/// about this" on the same page, and no short one may promise what they limit.
enum SettingText {
    static let more = "More about this"

    static let login = "Open at login"
    static let loginNote = "Adds one file to your LaunchAgents folder. Switching it off removes the file."
    static let updates = "Updates"
    /// Not folded: a period that nobody can see is a hidden duration, and this one governs
    /// the only request that the app makes by itself.
    static let updatesNote = "Looks when it starts, at most once a day. Installs nothing."
    static let licence = "Apache-2.0, no warranty"

    static let byHandNote = "Hook files, requests from agents, and a full token count."

    static let lidClosed = "Lid closed"
    static let batteryAndScreen = "Battery and screen"
    static let screen = "Screen while the Mac is kept awake"
    static let screenNote = "The Mac stays awake either way."
    static let floor = "Battery floor"
    static let floorNote = "On battery, coffee-bar stops keeping the Mac awake at this charge."
    static let floorSleep = "Sleep at the floor"
    /// The numbers come from the rule, so the sentence cannot promise another wait.
    static let floorSleepNote = "In Auto and On, if nobody has used the Mac for "
        + "\(Int(FloorSleepGate.requiredIdle / 60)) minutes. You get \(Int(FloorSleepGate.warningLength)) seconds to cancel."

    static let holdLength = "How long"
    static func holdLengthNote(_ availability: HelperAvailability) -> String {
        switch availability {
        case .registrable: "Used the next time it starts."
        case .unavailable: "Part of the command."
        }
    }
    static let helper = "Helper"
    static let helperNote = "Installed. It runs as root, only for this."

    static let countTokens = "Count tokens"
    static let countTokensNote =
        "Counts only, on this Mac, for \(TokenPeriod.quarter.length) days. No prompt and no answer."
}

/// A page: its rows, and the whole sentences behind them.
struct SettingsForm<Rows: View>: View {
    var more: [String] = []
    @ViewBuilder let rows: Rows

    var body: some View {
        Form {
            rows
            if !more.isEmpty { Section { MoreAboutThis(lines: more) } }
        }
        .formStyle(.grouped)
        // The one of the window, so that the title above is on the same.
        .scrollContentBackground(.hidden)
    }
}

/// Folded whenever the page appears, so that it is the rows that somebody sees first.
struct MoreAboutThis: View {
    let lines: [String]
    @State private var isOpen = false

    var body: some View {
        DisclosureGroup(SettingText.more, isExpanded: $isOpen) {
            VStack(alignment: .leading, spacing: 10) {
                // One of them has a command in it that is meant to be copied.
                ForEach(lines, id: \.self) { Caption($0).textSelection(.enabled) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onDisappear { isOpen = false }
    }
}

/// A name, a grey line below it, and the control at the right.
struct SettingRow<Control: View>: View {
    let name: String
    let note: String
    @ViewBuilder let control: Control

    var body: some View {
        LabeledContent { control } label: {
            Text(name)
            Text(note)
        }
    }
}
