// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import CoffeeBarCore
import CoffeeBarIngest
import CoffeeBarPower
@testable import CoffeeBarUI

extension ServingModel {
    /// A model that can never sleep the Mac, for every test that is not about
    /// that.
    ///
    /// In the TEST target on purpose. The shipping initialiser has no default
    /// for `floorSleep`, so an application that forgets it does not compile; a
    /// default there is how the feature could have been switched off with every
    /// check green (audit R3).
    convenience init(holder: any AssertionHolding = AssertionHolder(),
                     reader: any PowerReadingProviding = SystemPowerReader(),
                     health: any HookHealthProviding = HookHealthReader(),
                     helper: any PrivilegedHelperStateProviding = PrivilegedHelperReader(),
                     registration: any RegisteredHelperReporting = PrivilegedHelperClient(),
                     removal: any HelperRemovalControlling = PrivilegedHelperClient(),
                     sleepHold: any SleepHoldReporting = PmsetSleepHoldReader(),
                     settings: any SettingsStoring = UserDefaultsSettingsStore(),
                     listener: any IngestListening = UnixSocketIngestListener(),
                     policy: StalePolicy = .standard,
                     now: @escaping @Sendable () -> Date = { Date() },
                     monotonicNow: @escaping @Sendable () -> TimeInterval = { SystemMonotonicClock.now() },
                     awakeNow: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                     governance: ProcessGovernance? = nil,
                     tokens: TokenTap? = nil,
                     room: MakeRoom? = nil,
                     processes: any ProcessInspecting = SystemProcessInspector(),
                     machine: any MachineReading = SystemMachine(),
                     updates: any ReleaseManifestFetching = PublishedManifestFetcher(),
                     loginItem: any LoginItemInstalling = LoginItemInstaller(),
                     version: String = "0.2.2") {
        self.init(holder: holder, reader: reader, floorSleep: nil, health: health, helper: helper,
                  registration: registration, removal: removal, sleepHold: sleepHold,
                  settings: settings, listener: listener, policy: policy, now: now,
                  monotonicNow: monotonicNow, awakeNow: awakeNow, governance: governance, tokens: tokens, room: room,
                  processes: processes, machine: machine,
                  updates: updates,
                  loginItem: loginItem, version: version)
    }
}
