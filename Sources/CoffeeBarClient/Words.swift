// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import CoffeeBarCore

extension LeaseRequest {
    /// For a caller that names none. Short, because a person may have to type it.
    static func newID() -> String { String(UUID().uuidString.prefix(8)).lowercased() }
}

extension ControlAnswer {
    /// What was asked is done.
    var isYes: Bool { result == .granted || result == .released }
}

/// What the command prints and the MCP tool says.
///
/// An agent acts on these, so each says what is true now and what the reader can
/// do about it. None of them asks an agent to change what the user chose.
enum Words {
    static func of(_ silence: Silence) -> String {
        switch silence {
        case .notRunning:
            return "coffee-bar is not running, so it holds nothing. The user can open it from Applications."
        case .blocked:
            return "A sandbox keeps this program from coffee-bar, so nothing was asked."
        case .otherVersion:
            return "The coffee-bar that is running is another version than this program. "
                + "The user has to quit it and open it again."
        case .noAnswer:
            return "coffee-bar did not answer in time. Read the status before you ask again: "
                + "the request may have been taken."
        }
    }

    static func of(_ answer: ControlAnswer, at now: Date, clock: (Date) -> String = { ClockTime.text($0) }) -> String {
        switch answer.result {
        case .granted:
            let end = clock(now.addingTimeInterval(TimeInterval(answer.seconds ?? 0)))
            var words = "The Mac is held awake until \(end), unless the user or the battery floor ends that sooner. "
                + "The id is \(answer.id ?? "unknown")."
            if answer.lidCausesSleep == true { words += " Closing the lid still puts it to sleep." }
            return words
        case .released: return "Released."
        case .unknown: return "There is no request with that id. It may have ended by itself."
        case .invalid: return answer.problem ?? "coffee-bar could not read the request."
        case .refused: return refusal(answer, at: now, clock: clock)
        }
    }

    private static func refusal(_ answer: ControlAnswer, at now: Date, clock: (Date) -> String) -> String {
        switch answer.because {
        case .off:
            return "Refused: the user has set coffee-bar to Off. Only the user can change that, in its menu."
        case .paused:
            let end = answer.seconds.map { "until " + clock(now.addingTimeInterval(TimeInterval($0))) } ?? "for an hour"
            return "Refused: the user revoked a request, and new ones are refused \(end). Do not ask again before then."
        case .floor:
            let charge = answer.charge.map { "at \($0)%" } ?? "low"
            let floor = answer.floor.map { " at \($0)%" } ?? ""
            return "Refused: the battery is \(charge), and coffee-bar lets go\(floor). "
                + "Save the work now, or ask the user to connect power."
        case .unknownPower:
            return "Refused: coffee-bar cannot read the battery right now. Try again in a minute."
        case .limit:
            return "Refused: there are as many requests as there can be. Release one that is no longer needed."
        case .notHeld, nil:
            return "Refused: macOS did not take the hold, so the Mac may sleep."
        }
    }

    // MARK: - The status

    static func of(_ status: IngestStatus) -> String {
        var lines = [(status.holding ? "The Mac is held awake: " : "The Mac may sleep when idle: ") + why(status) + "."]
        if let sleeps = status.lidCausesSleep {
            lines.append(sleeps ? "Closing the lid puts it to sleep." : "Closing the lid does not put it to sleep.")
        }
        lines.append(power(status.power))
        lines.append(room(status.heavyWork))
        lines.append("Agents: \(status.working) working, \(status.attention) waiting for the user.")
        lines += status.leases.map {
            "Request \($0.id) by \($0.holder): \($0.reason), \(HoldTime.text($0.secondsLeft)) left."
        }
        if let pause = status.requestsPausedFor {
            lines.append("The user revoked a request. New ones are refused for \(HoldTime.text(pause)).")
        }
        return lines.joined(separator: "\n")
    }

    private static func why(_ status: IngestStatus) -> String {
        switch status.because {
        case .on: return "the user set coffee-bar to On"
        case .sessions: return status.working == 1 ? "an agent is working" : "agents are working"
        case .requests: return "an agent asked for it"
        case .off: return "the user set coffee-bar to Off, and requests are refused"
        case .floor: return "the battery is at the floor, and requests are refused"
        case .unknownPower: return "coffee-bar cannot read the battery"
        case .nothingToDo: return "no agent is working and none has asked"
        case .notHeld: return "macOS did not take the hold"
        }
    }

    private static func power(_ power: IngestStatus.Power) -> String {
        let charge = power.charge.map { " \($0)%" }
        switch power.source {
        case .ac: return "Power: mains" + (charge.map { ", battery" + $0 } ?? "") + "."
        case .battery: return "Power: battery" + (charge ?? "") + ". coffee-bar lets go at \(power.floor)%."
        case .unknown: return "Power: unknown."
        }
    }

    private static func room(_ work: HeavyWork) -> String {
        let load = work.loadPerCore.map { String(format: " (load %.2f per core)", $0) } ?? ""
        guard !work.room else { return "Room for heavy work: yes\(load)." }
        let reasons = work.against.map { obstacle in
            switch obstacle {
            case .memory: return "memory is short"
            case .processors: return "every processor is busy"
            case .heat: return "the Mac is hot and slows down"
            }
        }
        return "Room for heavy work: no, " + reasons.joined(separator: " and ") + load + "."
    }
}
