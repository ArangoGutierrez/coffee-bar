// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import IOKit
import CoffeeBarCore

/// How busy this Mac is.
public protocol MachineReading: Sendable {
    func pressure() -> MemoryPressure
    /// `nil` when the kernel does not say.
    func loadPerCore() -> Double?
    func heat() -> MachineHeat
    /// `nil` on a Mac without a lid.
    func lidCausesSleep() -> Bool?
    /// Whether sleep is turned off for the whole Mac. `nil` when macOS does not say.
    func sleepDisabled() -> Bool?
}

public struct SystemMachine: MachineReading {
    public init() {}

    /// Asks the kernel how short memory is. It is the level that Activity Monitor
    /// draws in green, yellow and red.
    public func pressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return .unknown
        }
        return Self.pressure(forLevel: level)
    }

    static func pressure(forLevel level: Int32) -> MemoryPressure {
        switch level {
        case 1: return .normal
        case 2: return .warning
        case 4: return .critical
        default: return .unknown
        }
    }

    /// The first number that `uptime` prints, for each processor in use.
    public func loadPerCore() -> Double? {
        var load = 0.0
        let cores = ProcessInfo.processInfo.activeProcessorCount
        guard getloadavg(&load, 1) == 1, cores > 0 else { return nil }
        return load / Double(cores)
    }

    public func heat() -> MachineHeat { Self.heat(for: ProcessInfo.processInfo.thermalState) }

    /// macOS keeps both values up to date itself. The first is `false` while an
    /// external display is in use, and stays `true` while sleep is disabled.
    public func lidCausesSleep() -> Bool? { Self.lidCausesSleep(Self.powerSetting) }

    public func sleepDisabled() -> Bool? { Self.powerSetting("SleepDisabled") }

    private static func powerSetting(_ name: String) -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, name as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }

    static func lidCausesSleep(_ registry: (String) -> Bool?) -> Bool? {
        registry("AppleClamshellCausesSleep").map { $0 && registry("SleepDisabled") != true }
    }

    static func heat(for state: ProcessInfo.ThermalState) -> MachineHeat {
        switch state {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .unknown
        }
    }
}
