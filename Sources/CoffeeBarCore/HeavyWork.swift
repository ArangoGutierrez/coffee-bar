// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// How short macOS says that memory is.
public enum MemoryPressure: String, Codable, CaseIterable, Sendable {
    case normal, warning, critical, unknown
}

/// How hot macOS says that the Mac is. From `serious` on it slows itself down.
public enum MachineHeat: String, Codable, CaseIterable, Sendable {
    case nominal, fair, serious, critical, unknown
}

/// Whether a build or a test run would have this Mac to itself, or would
/// compete for it.
///
/// Several agents share one Mac and cannot see each other. Each of them can ask
/// this before it starts something large. It is advice: nothing is reserved, and
/// two that ask at the same moment get the same answer.
public struct HeavyWork: Codable, Equatable, Sendable {
    /// What stands against starting something large now.
    public enum Obstacle: String, Codable, CaseIterable, Sendable {
        case memory
        /// Every processor already has a thread to run.
        case processors
        case heat
    }

    public let room: Bool
    public let against: [Obstacle]
    /// The threads that ran or waited to run over the last minute, for each
    /// processor. Left out when the kernel does not say.
    public let loadPerCore: Double?
    public let heat: MachineHeat

    public init(memory: MemoryPressure, loadPerCore: Double?, heat: MachineHeat) {
        let load = loadPerCore.map { ($0 * 100).rounded() / 100 }
        var against: [Obstacle] = []
        if memory == .warning || memory == .critical { against.append(.memory) }
        if let load, load >= 1 { against.append(.processors) }
        if heat == .serious || heat == .critical { against.append(.heat) }
        self.against = against
        self.loadPerCore = load
        self.heat = heat
        room = against.isEmpty
    }
}
