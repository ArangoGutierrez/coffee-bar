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
    /// `path` is where this copy of the app has the helper's program.
    func lidBlock(_ availability: HelperAvailability, probeAt path: String) -> LidBlock {
        if lidHoldLeft != nil {
            // The time left is a clock of this app. Whether the Mac stays awake is what macOS says.
            let on = lidCausesSleep == nil ? "On. Sleep is switched off on this Mac."
                : "On. The Mac stays awake when you close the lid."
            return LidBlock(headline: sleepIsOff == true ? on
                                : "Lid-closed mode was started, and macOS does not confirm that it is on.",
                            explanation: nil, primary: .restart, canEnd: true)
        }
        let hasHelper = registeredHelperIsActive
        if sleepIsOff == true {
            // Whoever switched it off, the helper puts it back or says why it cannot.
            let lid = lidCausesSleep == nil ? "" : " It stays awake with the lid closed."
            return LidBlock(headline: "Sleep is switched off on this Mac.\(lid)",
                            explanation: hasHelper ? nil : Self.turnSleepOn, primary: nil, canEnd: hasHelper)
        }
        var explanation = hasHelper ? nil : availability.explanation(holdingFor: holdInForce)
        var primary: LidBlock.Button
        switch availability.buttonAction(holdingFor: holdInForce) {
        case .arm:
            primary = .arm
        case .copyCommand(let arm):
            primary = .copyCommand(arm)
            // The program that the command runs is not there yet, or is that of an older version.
            if helperState == .notInstalled || helperState == .stale {
                let install = Self.lidClosedInstallCommand(probeAt: path)
                primary = .copyCommand("\(install) && \(arm)")
                explanation = """
                    This build is not signed by coffee-bar's developer, so it cannot install a privileged helper. \
                    Lid-closed mode still works with two commands that you run yourself.
                    Once:
                    \(install)
                    Each time:
                    \(arm)
                    """
            }
        }
        let headline = sleepIsOff == nil ? "coffee-bar cannot read whether sleep is switched off on this Mac."
            : lidCausesSleep == nil ? "Off. coffee-bar finds no lid on this Mac."
            : lidCausesSleep == false ? "Off. With this display and power, closing the lid does not put the Mac to sleep."
            : "Off. The Mac sleeps when you close the lid."
        return LidBlock(
            headline: headline, explanation: explanation, primary: primary, canEnd: hasHelper && sleepIsOff == nil)
    }
}
