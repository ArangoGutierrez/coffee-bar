// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation

/// One session as the panel draws it.
struct PanelSession: Equatable, Identifiable {
    static let none = "No agent session is open."

    let id: String
    let group: SessionRow.Group
    let name: String
    /// What the heading does not say.
    let below: String?
    /// How long it has waited or worked, or when it was done.
    let right: String
    /// The row for somebody who hears it.
    let spoken: String
    /// Why it keeps the Mac awake through a long silence, and until when. A session that
    /// died looks the same as a long build, and only a person can tell them apart.
    let hold: String?

    /// The name for a row that is too narrow for it. A line may end after a hyphen, and then
    /// half of the worktree is on the next one.
    var drawnName: String { name.replacingOccurrences(of: "-", with: "\u{2011}") }

    /// When a turn ended. The app runs for days, so the time alone could be anybody's.
    static func end(_ date: Date, now: Date, zone: TimeZone = .current, locale: Locale = .current) -> String {
        guard Day(date, in: zone) != Day(now, in: zone) else {
            return ClockTime.text(date, locale: locale, timeZone: zone)
        }
        var day = Date.FormatStyle(locale: locale, timeZone: zone).day().month(.abbreviated)
        day.timeZone = zone
        return date.formatted(day)
    }
}

extension PanelSession {
    init(_ row: SessionRow, name: String, now: Date, hold: String?) {
        let below: String? = switch row.note {
        case .permission: "asks for permission"
        case .maybeAnswered: "asked for permission, maybe answered"
        case .failed: "stopped by an error"
        case .stopped: "you stopped it"
        case .background: "in the background"
        case .silent: "silent for too long to keep the Mac awake"
        case nil: nil
        }
        let seconds = Int(max(0, now.timeIntervalSince(row.since)))
        let right = row.group == .done ? Self.end(row.since, now: now) : LengthOfTime.short(seconds)
        let time = switch row.group {
        case .waiting: "for " + LengthOfTime.spoken(seconds)
        case .working: "working for " + LengthOfTime.spoken(seconds)
        case .done: "done at " + right
        }
        self.init(id: row.id, group: row.group, name: name, below: below, right: right,
                  spoken: [name, below, time].compactMap { $0 }.joined(separator: ", "), hold: hold)
    }
}

extension SessionRow.Group {
    var title: String {
        switch self {
        case .waiting: "Waiting on you"
        case .working: "Working"
        case .done: "Done"
        }
    }

    /// Three shapes, so that the groups differ for somebody who sees no colour.
    var symbol: String {
        switch self {
        case .waiting: "hand.raised.fill"
        case .working: "play.fill"
        case .done: "checkmark"
        }
    }
}

extension SessionHold {
    /// "tool call, held until 18:40"
    func line(at date: Date) -> String {
        let what = switch reason {
        case .working: "working"
        case .toolCall: "tool call"
        case .backgroundWork: "background work"
        case .permissionPrompt: "permission prompt"
        }
        return "\(what), held until \(ClockTime.text(date.addingTimeInterval(remaining)))"
    }
}
