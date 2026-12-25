// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import CoffeeBarCore

public protocol MemoryPressureReading: Sendable {
    func pressure() -> MemoryPressure
}

/// Asks the kernel how short memory is. It is the level that Activity Monitor
/// draws in green, yellow and red.
public struct SystemMemoryPressure: MemoryPressureReading {
    public init() {}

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
}
