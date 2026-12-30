// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarPower

/// The battery in the foot of the panel: a number, a symbol, and the whole in words for
/// whoever points at it or hears it.
struct PanelBattery: Equatable {
    let text: String
    let symbol: String
    let spoken: String
}

extension PanelBattery {
    init(_ reading: PowerReading) {
        guard reading.isKnown else {
            self.init(text: "Battery unknown", symbol: "questionmark.circle", spoken: "The battery cannot be read")
            return
        }
        let isPlugged = reading.source == .ac
        let source = isPlugged ? "AC power" : "battery"
        guard let percent = reading.percent else {
            self.init(text: source, symbol: "powerplug", spoken: "no battery · \(source)")
            return
        }
        let symbol = switch percent {
        case _ where isPlugged: "battery.100.bolt"
        case 88...: "battery.100"
        case 63...: "battery.75"
        case 38...: "battery.50"
        case 13...: "battery.25"
        default: "battery.0"
        }
        self.init(text: "\(percent)%", symbol: symbol, spoken: "\(percent)% · \(source)")
    }
}
