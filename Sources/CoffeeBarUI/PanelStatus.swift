// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore

/// The first two lines of the panel: whether the Mac is kept awake, and why.
struct PanelStatus: Equatable {
    let headline: String
    let why: String
    /// Whether the Mac stays awake, whoever sees to it.
    var isAwake: Bool { headline != Self.asleep }

    static let asleep = "The Mac may sleep"
}

extension ServingModel {
    /// The reason is the one that `coffeebar status` gives.
    var panelStatus: PanelStatus {
        if isServing {
            return PanelStatus(headline: "Keeping the Mac awake",
                               why: (timeLeft ?? reason) + (holdsScreen ? ", screen on" : ""))
        }
        if sleepIsOff == true {
            // The decision about the hold of this app is not what the Mac does now.
            return lidHoldLeft == nil
                ? PanelStatus(headline: "The Mac stays awake", why: "Sleep is switched off on this Mac")
                : PanelStatus(headline: "Keeping the Mac awake", why: "Lid-closed mode is on")
        }
        return PanelStatus(headline: PanelStatus.asleep, why: reason)
    }

    /// A timed hold is On inside, and its end says more.
    private var timeLeft: String? {
        manualHoldRemaining.map {
            let minutes = Int(($0 / 60).rounded(.up))
            return "For \(minutes) more minute" + (minutes == 1 ? "" : "s")
        }
    }

    private var reason: String {
        switch cause {
        case .on:
            return "You switched it on"
        case .requests:
            return "An agent asked for it"
        case .sessions:
            switch atWork {
            case 0: return isPrompted ? "An agent asked for your permission" : "An agent left work running"
            case 1: return "1 agent is working"
            default: return "\(atWork) agents are working"
            }
        case .floor:
            return atFloor
        case .unknownPower:
            return unreadable
        case .off:
            return "Switched off"
        case .notHeld:
            return "macOS did not take the hold"
        case .nothingToDo:
            // The battery also refused an On that somebody clicked just now, while nobody
            // works. An agent that starts would not be held either.
            switch suppression {
            case .batteryFloor: return atFloor
            case .unknownPower: return unreadable
            case nil:
                return count(of: .working) == 0 ? "No agent is working" : "An agent has been silent for too long"
            }
        }
    }

    /// Whether a prompt keeps the Mac awake, and not only what is left of an earlier turn
    /// beside it.
    private var isPrompted: Bool {
        sessionRows.contains { row in
            guard let hold = row.hold, row.note == .permission || row.note == .maybeAnswered else { return false }
            return hold.reason != .backgroundWork || hold.silentFor < policy.workingTimeout
        }
    }

    private var atFloor: String { "Battery at its floor, \(floorReadout)" }
    private var unreadable: String { "The battery cannot be read" }
}
