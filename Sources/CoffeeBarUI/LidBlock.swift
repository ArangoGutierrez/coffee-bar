// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

/// The top of the page about the lid: how it stands, and what can be done now.
struct LidBlock: Equatable {
    enum Button: Equatable {
        case restart, arm
        case copyCommand(String)
    }

    let headline: String
    let explanation: String?
    let primary: Button?
    let canEnd: Bool
}

extension ServingModel {
    func lidBlock(_ availability: HelperAvailability) -> LidBlock {
        if lidHoldLeft != nil {
            return LidBlock(headline: "On. The Mac stays awake when you close the lid.", explanation: nil, primary: .restart, canEnd: true)
        }
        let hasHelper = registeredHelperIsActive
        if sleepIsOff == true {
            // Whoever switched it off, the helper puts it back or says why it cannot.
            return LidBlock(headline: "Sleep is switched off on this Mac. It stays awake with the lid closed.",
                            explanation: hasHelper ? nil : Self.turnSleepOn, primary: nil, canEnd: hasHelper)
        }
        let primary: LidBlock.Button = switch availability.buttonAction(holdingFor: holdInForce) {
        case .arm: .arm
        case .copyCommand(let command): .copyCommand(command)
        }
        let headline = sleepIsOff == nil ? "coffee-bar cannot read whether sleep is switched off on this Mac."
            : lidCausesSleep == false ? "Off. With this display and power, the Mac stays awake when you close the lid."
            : "Off. The Mac sleeps when you close the lid."
        return LidBlock(
            headline: headline,
            explanation: hasHelper ? nil : availability.explanation(holdingFor: holdInForce),
            primary: primary, canEnd: hasHelper && sleepIsOff == nil)
    }
}
