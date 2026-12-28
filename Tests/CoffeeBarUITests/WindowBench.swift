// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import CoffeeBarIngest
import CoffeeBarPower
import Foundation
@testable import CoffeeBarUI

/// A model whose whole surroundings a test decides, for what the windows say and draw.
@MainActor
final class WindowBench {
    /// Everything that the model asks. Change it and call `refresh`.
    final class Mac: @unchecked Sendable, PowerReadingProviding, AssertionHolding, MachineReading, HookHealthProviding,
                     ProcessInspecting, PrivilegedHelperStateProviding, RegisteredHelperReporting, SleepHoldReporting,
                     HelperRemovalControlling, IngestListening, InputAgeReporting {
        var power = PowerReading(source: .battery, percent: 64)
        var takesHolds = true
        var sleepIsOff: Bool? = false
        var hooks: [AgentTool: HookHealthStatus] = [.claudeCode: .wired]
        var agents: [AgentTool: AgentSetUp] = [.claudeCode: AgentSetUp(plugin: .on, reportsTokens: true)]
        var helper = PrivilegedHelperState.notInstalled
        var hasHelper = false
        var isListening = true
        /// 28 December 2026, 14:00 in Greenwich.
        var now: TimeInterval = 1_798_466_400

        func read() -> PowerReading { power }
        func acquire(displaySleep: Bool) -> Bool { takesHolds }
        func release() {}
        func pressure() -> MemoryPressure { .normal }
        func loadPerCore() -> Double? { 0.2 }
        func heat() -> MachineHeat { .nominal }
        func lidCausesSleep() -> Bool? { true }
        func sleepDisabled() -> Bool? { sleepIsOff }
        func status() -> HookHealthStatus { hooks[.claudeCode] ?? .unreadable }
        func statuses(advising selected: Set<AgentTool>) -> [AgentTool: HookHealthStatus] { hooks }
        func reportsInterrupts() -> Bool? { true }
        func setUps() -> [AgentTool: AgentSetUp] { agents }
        func processTable() -> ProcessTable { ProcessTable([]) }
        func snapshot(of pid: pid_t) -> ProcSnapshot? { nil }
        func identity(of pid: pid_t) -> ProcIdentity? { nil }
        func coalition(of pid: pid_t) -> String? { nil }
        func state() -> PrivilegedHelperState { helper }
        func registeredHelperIsActive() -> Bool { hasHelper }
        func sleepIsDisabled() async throws -> Bool {
            guard let sleepIsOff else { throw CocoaError(.fileReadUnknown) }
            return sleepIsOff
        }
        func revert() async -> HelperRevertOutcome {
            sleepIsOff = false
            return .reverted(wasArmed: true)
        }
        /// Nobody has answered a prompt that came less than this many seconds ago.
        func secondsSinceInput() -> TimeInterval? { 86_400 }
        func unregisterHelper() async throws { hasHelper = false }
        var isReady: Bool { isListening }
        func start(onEvent: @escaping @Sendable (AgentTool, HookEvent) -> Void) throws {}
        func stop() {}
    }

    private final class NoSleep: FloorWarningPresenting, SystemSleepRequesting {
        func requestSleep() throws {}
        func show(_ warning: FloorSleepWarning, postpone: @escaping @MainActor () -> Void) {}
        func hide() {}
    }

    let mac = Mac()
    let settings: TokenMemorySettings
    let model: ServingModel
    /// The benches of the parts refer to themselves without owning, so somebody has to.
    var keeps: [AnyObject] = []

    init(settings: TokenMemorySettings = TokenMemorySettings(), tokens: TokenTap? = nil, room: MakeRoom? = nil,
         version: String = "0.4.0") {
        self.settings = settings
        let mac = mac
        model = ServingModel(holder: mac, reader: mac,
                             floorSleep: FloorSleep(sleep: NoSleep(), input: mac, warning: NoSleep()), health: mac, helper: mac, registration: mac,
                             removal: mac, sleepHold: mac, settings: settings, listener: mac,
                             now: { Date(timeIntervalSince1970: mac.now) }, monotonicNow: { mac.now },
                             awakeNow: { mac.now }, tokens: tokens, room: room, processes: mac, machine: mac,
                             bootSession: { "boot" }, version: version)
    }

    func pass(_ seconds: TimeInterval) {
        mac.now += seconds
        model.refresh()
    }

    func hear(_ event: String, _ session: String = "s", in folder: String = "/Users/x/src/coffee-bar",
              from tool: AgentTool = .claudeCode, _ more: String = "") {
        let text = #"{"session_id":"\#(session)","hook_event_name":"\#(event)","cwd":"\#(folder)"\#(more)}"#
        model.ingest(from: tool, try! JSONDecoder().decode(HookEvent.self, from: Data(text.utf8)))
    }

    /// Stands at a permission prompt that nobody has answered.
    func ask(_ session: String = "s", in folder: String = "/Users/x/src/coffee-bar") {
        hear("PreToolUse", session, in: folder, #","tool_name":"Bash","tool_use_id":"\#(session)-1""#)
        hear("Notification", session, in: folder, #","notification_type":"permission_prompt""#)
    }

    /// Turns sleep off, as the helper does when lid-closed mode starts.
    func arm(for seconds: Int = 14_400) async {
        mac.hasHelper = true
        await model.askHelper { [model, mac] in
            await model.startLidHold {
                mac.sleepIsOff = true
                return .armed(seconds: seconds)
            }
        }
        model.refresh()
    }

    func time(in seconds: TimeInterval = 0) -> String {
        ClockTime.text(Date(timeIntervalSince1970: mac.now + seconds))
    }
}
