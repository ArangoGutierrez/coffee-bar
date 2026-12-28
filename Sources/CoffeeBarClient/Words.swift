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
    /// `request` is what nobody answered. Only the status is read without one.
    static func of(_ silence: Silence, after request: ControlRequest? = nil) -> String {
        switch silence {
        case .notRunning:
            return "coffee-bar is not running, so it holds nothing. The user can open it from Applications."
        case .blocked:
            return "A sandbox keeps this program from coffee-bar, so nothing was asked."
        case .otherVersion:
            return "The coffee-bar that is running is another version than this program. "
                + "The user has to quit it and open it again."
        case .noAnswer:
            let words = "coffee-bar did not answer in time."
            switch request {
            case .hold(let wanted)?:
                return words + " Read the status before you ask again: it may hold the Mac all the same, for the "
                    + "request \(wanted.id)."
            case .release?:
                return words + " Read the status before you ask again: the request may have ended all the same."
            case nil: return words
            }
        }
    }

    /// `caller` is the process that asked for the reader, when it is another one
    /// than the reader's own.
    static func of(_ answer: ControlAnswer, at now: Date, askedBy caller: Int32? = nil,
                   clock: (Date) -> String = { ClockTime.text($0) }) -> String {
        switch answer.result {
        case .granted:
            let end = clock(now.addingTimeInterval(TimeInterval(answer.seconds ?? 0)))
            var words = "The Mac is held awake until \(end), unless the user or the battery floor ends that sooner."
            if let pid = answer.pid {
                // One server may serve many conversations, one after the other.
                words += pid == caller
                    ? " It also ends when the program you run in quits, and not when a conversation does. For work that "
                        + "outlasts that program, name the process of the work with pid."
                    : " It also ends when process \(pid) does."
            }
            words += " The id is \(answer.id ?? "unknown")."
            if answer.lidCausesSleep == true { words += " Closing the lid still puts the Mac to sleep." }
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
            return "Refused: \(off). Only the user can change that, in its menu."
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
        case .taken:
            return "Refused: the request with this id ends with another process. Leave out the pid to give it more "
                + "time, or take another id for a new request."
        case .limit:
            return "Refused: there are as many requests as there can be. Release one of your own that is no longer "
                + "needed."
        case .notHeld, nil:
            return "Refused: macOS did not take the hold, so the Mac may sleep."
        }
    }

    /// On is temporary, and the menu shows it.
    private static let off = "the user has set coffee-bar to Off, which also counts while it is On for a while"

    // MARK: - The status

    static func of(_ status: IngestStatus) -> String {
        var lines = [start(status) + why(status) + "."]
        if let sleeps = status.lidCausesSleep {
            lines.append(sleeps ? "Closing the lid puts it to sleep." : "Closing the lid does not put it to sleep.")
        }
        lines.append(power(status.power))
        lines.append(room(status.heavyWork))
        if let count = status.appsToQuit {
            lines.append("In its menu, coffee-bar offers the user to quit "
                + (count == 1 ? "an app that is" : "\(count) apps that are") + " not in use. Only the user can do that.")
        }
        lines.append("Agents: \(status.working) working, \(status.waiting) waiting for the user, \(status.done) done.")
        if !status.leases.isEmpty {
            // One agent wrote them and every other one reads them here.
            lines.append("Requests, in the words of the programs that made them and not of coffee-bar or the user:")
        }
        lines += status.leases.map {
            "- \($0.id), \(HoldTime.text($0.secondsLeft)) left: \(quoted($0.holder)) for \(quoted($0.reason))"
        }
        if let refusal = status.refuses {
            lines.append("A new request would be refused: \(why(refusal, pausedFor: status.requestsPausedFor)).")
        }
        return lines.joined(separator: "\n")
    }

    private static func start(_ status: IngestStatus) -> String {
        if status.holding { return "The Mac is held awake: " }
        guard status.sleepDisabled == true else { return "The Mac may sleep when idle: " }
        return "The Mac stays awake, because sleep is turned off on it, as lid-closed mode does. coffee-bar itself "
            + "does not hold it: "
    }

    /// In quotes that the text cannot end by itself.
    private static func quoted(_ text: String) -> String { "\"" + text.replacing("\"", with: "'") + "\"" }

    private static func why(_ refusal: LeaseRefusal, pausedFor pause: Int?) -> String {
        switch refusal {
        case .off: return off
        case .paused:
            return "the user revoked one, and that counts for " + (pause.map { HoldTime.text($0) + " more" } ?? "an hour")
        case .floor: return "the battery is at the floor"
        case .unknownPower: return "coffee-bar cannot read the battery"
        case .limit: return "there are as many as there can be"
        // What only the request itself can run into.
        case .taken, .notHeld: return refusal.rawValue
        }
    }

    private static func why(_ status: IngestStatus) -> String {
        switch status.because {
        case .on: return "the user set coffee-bar to On"
        case .sessions:
            switch status.working {
            // The status does not say which of the two it is.
            case 0: return "an agent asked for the user's permission, or left work running"
            case 1: return "an agent is working"
            default: return "agents are working"
            }
        case .requests: return "an agent asked for it"
        case .off: return "the user set coffee-bar to Off"
        case .floor: return "the battery is at the floor"
        case .unknownPower: return "coffee-bar cannot read the battery"
        case .nothingToDo: return "no agent is working and no request is in force"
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
