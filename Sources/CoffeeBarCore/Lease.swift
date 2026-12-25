// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Why a request cannot be read. The words go back to whoever asked.
public struct LeaseProblem: Error, Equatable, Sendable {
    public let words: String
}

/// Somebody asks coffee-bar to keep the Mac awake.
///
/// Everything in it was chosen by the caller, so it is checked here, once, for
/// the socket and for the command. Text is made printable, because it is drawn
/// in the panel. A number out of range is refused and never adjusted: an answer
/// of "granted" for another time than the one asked for would be missed.
public struct LeaseRequest: Codable, Equatable, Sendable {
    public static let seconds: ClosedRange<Int> = 60...14_400
    public static let longestReason = 140

    public let id: String
    public let holder: String
    public let reason: String
    public let seconds: Int
    /// The request ends when this process does.
    public let pid: Int32?
    /// Whoever asks. A new request that names no `pid` ends with this one.
    public let caller: Int32?

    public init(id: String, holder: String, reason: String, seconds: Int,
                pid: Int32? = nil, caller: Int32? = nil) throws(LeaseProblem) {
        // Refused and not cut: a shorter ID would be another lease's. A word and
        // no text, because the status gives it to every agent that reads it.
        guard (1...PrintableName.longest).contains(id.unicodeScalars.count), id.unicodeScalars.allSatisfy({
            $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || "._-".unicodeScalars.contains($0))
        }) else {
            throw LeaseProblem(words: "The id must be 1 to \(PrintableName.longest) letters, digits, dots, dashes "
                + "or underscores.")
        }
        guard let holder = PrintableName.line(holder, longest: PrintableName.longest) else {
            throw LeaseProblem(words: "The holder must say which tool asks.")
        }
        guard let reason = PrintableName.line(reason, longest: Self.longestReason) else {
            throw LeaseProblem(words: "The reason must say what the Mac has to stay awake for.")
        }
        guard Self.seconds.contains(seconds) else {
            throw LeaseProblem(words: "The time must be \(Self.seconds.lowerBound) to \(Self.seconds.upperBound) seconds.")
        }
        guard [pid, caller].allSatisfy({ $0 ?? 1 > 0 }) else {
            throw LeaseProblem(words: "The pid must be a process number.")
        }
        self.id = id
        self.holder = holder
        self.reason = reason
        self.seconds = seconds
        self.pid = pid
        self.caller = caller
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: values.decode(String.self, forKey: .id),
                      holder: values.decode(String.self, forKey: .holder),
                      reason: values.decode(String.self, forKey: .reason),
                      seconds: values.decode(Int.self, forKey: .seconds),
                      pid: values.decodeIfPresent(Int32.self, forKey: .pid),
                      caller: values.decodeIfPresent(Int32.self, forKey: .caller))
    }
}

/// A request that was granted.
public struct Lease: Identifiable, Equatable, Sendable {
    public let id: String
    public let holder: String
    public let reason: String
    /// On the clock that goes on while the Mac sleeps: whoever asked was told a
    /// time of day.
    public let ends: TimeInterval
    public let process: ProcIdentity?
}

/// Why a request was refused.
public enum LeaseRefusal: String, Codable, CaseIterable, Sendable {
    /// The user chose Off.
    case off
    /// The user revoked a request less than an hour ago.
    case paused
    /// Nobody can tell how much charge there is.
    case unknownPower
    /// The battery is at or below the floor.
    case floor
    /// The id is that of a request which ends with another process, or with none.
    case taken
    /// There are as many leases as there can be.
    case limit
    /// macOS did not take the hold.
    case notHeld
}
