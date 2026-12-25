// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation
import IOKit

public protocol BatteryChargeReading: Sendable {
    /// `nil` on a Mac without a battery.
    func read() -> BatteryCharge?
}

/// The battery gauge's own numbers, which the percentage in the menu bar is
/// rounded from. The gauge writes a new one about once a minute.
public struct BatteryChargeReader: BatteryChargeReading {
    private static let current = "AppleRawCurrentCapacity"
    private static let maximum = "AppleRawMaxCapacity"

    public init() {}

    public func read() -> BatteryCharge? {
        let gauge = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard gauge != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(gauge) }
        var properties: [String: Any] = [:]
        for name in [Self.current, Self.maximum] {
            properties[name] = IORegistryEntryCreateCFProperty(
                gauge, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        return Self.charge(from: properties)
    }

    static func charge(from properties: [String: Any]) -> BatteryCharge? {
        guard let raw = properties[current] as? Int, let full = properties[maximum] as? Int,
              raw >= 0, full > 0 else { return nil }
        return BatteryCharge(raw: raw, full: full)
    }
}
