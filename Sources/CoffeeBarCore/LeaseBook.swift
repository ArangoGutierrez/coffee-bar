// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What the Mac is like at the moment somebody asks.
public struct LeaseConditions: Equatable, Sendable {
    /// Off or Auto. On is temporary, so the position under it decides: with Off
    /// there, a lease would end before the time its answer promised.
    public let standing: UserIntent
    public let source: PowerSource
    public let percent: Int?
    /// The floor in force, already bounded.
    public let floor: Int

    public init(standing: UserIntent, source: PowerSource, percent: Int?, floor: Int) {
        self.standing = standing
        self.source = source
        self.percent = percent
        self.floor = floor
    }
}

/// The requests that keep the Mac awake, and who may add one.
///
/// It lives in memory. Every time is on one clock that goes on while the Mac
/// sleeps.
public struct LeaseBook: Equatable, Sendable {
    public static let limit = 16
    public static let pause: TimeInterval = 3_600

    public private(set) var leases: [Lease] = []
    /// While this is in the future nobody gets a lease, whatever they call
    /// themselves: the caller chooses its own names.
    public private(set) var pausedUntil: TimeInterval?

    public init() {}

    /// Why a new request would be refused now, or `nil` when it would not.
    public func refusal(under conditions: LeaseConditions, at now: TimeInterval) -> LeaseRefusal? {
        refusal(isNew: true, under: conditions, at: now)
    }

    private func refusal(isNew: Bool, under conditions: LeaseConditions, at now: TimeInterval) -> LeaseRefusal? {
        if conditions.standing == .stop { return .off }
        if let pausedUntil, now < pausedUntil { return .paused }
        switch conditions.source {
        case .unknown: return .unknownPower
        case .battery:
            guard let percent = conditions.percent else { return .unknownPower }
            if percent <= conditions.floor { return .floor }
        case .ac: break
        }
        return isNew && leases.count >= Self.limit ? .limit : nil
    }

    /// Grants or extends, or says why not.
    ///
    /// `process` is the one the request names, and `caller` the one that asks. An
    /// extension gives more time and changes nothing else about when the lease
    /// ends: somebody was told that, and ids are not secret.
    public mutating func hold(_ request: LeaseRequest, process: ProcIdentity?, caller: ProcIdentity? = nil,
                              under conditions: LeaseConditions, at now: TimeInterval) -> LeaseRefusal? {
        let index = leases.firstIndex { $0.id == request.id }
        if let refusal = refusal(isNew: index == nil, under: conditions, at: now) { return refusal }
        let earlier = index.map { leases[$0] }
        if let earlier, let process, process != earlier.process { return .taken }
        let ends = now + TimeInterval(request.seconds)
        let lease = Lease(id: request.id, holder: request.holder, reason: request.reason,
                          ends: max(ends, earlier?.ends ?? ends),
                          process: earlier == nil ? process ?? caller : earlier?.process)
        if let index { leases[index] = lease } else { leases.append(lease) }
        return nil
    }

    /// Whether there was one to release.
    public mutating func release(_ id: String) -> Bool {
        guard let index = leases.firstIndex(where: { $0.id == id }) else { return false }
        leases.remove(at: index)
        return true
    }

    /// The user ends one lease, and nobody gets another for an hour.
    public mutating func revoke(_ id: String, at now: TimeInterval) {
        if release(id) { pausedUntil = now + Self.pause }
    }

    /// The user ends the pause.
    public mutating func allow() { pausedUntil = nil }

    /// Off, or the battery floor.
    public mutating func endAll() { leases = [] }

    public mutating func expire(at now: TimeInterval, isGone: (ProcIdentity) -> Bool) {
        leases.removeAll { $0.ends <= now || $0.process.map(isGone) == true }
        if let pausedUntil, pausedUntil <= now { self.pausedUntil = nil }
    }
}
