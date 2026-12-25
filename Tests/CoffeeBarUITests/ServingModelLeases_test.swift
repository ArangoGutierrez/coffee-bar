// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import CoffeeBarCore
import CoffeeBarIngest
import CoffeeBarPower
@testable import CoffeeBarUI

private final class Reader: PowerReadingProviding, @unchecked Sendable {
    var next = PowerReading(source: .ac, percent: 80)
    func read() -> PowerReading { next }
}

private final class Holder: AssertionHolding, @unchecked Sendable {
    var refuses = false
    func acquire(displaySleep: Bool) -> Bool { !refuses }
    func release() {}
}

private final class Listener: IngestListening, @unchecked Sendable {
    var isReady = false
    private(set) var answer: (@Sendable (ControlRequest) -> ControlAnswer?)?
    func start(onEvent: @escaping @Sendable (AgentTool, HookEvent) -> Void) throws { isReady = true }
    func stop() { isReady = false }
    func serveControl(_ answer: @escaping @Sendable (ControlRequest) -> ControlAnswer?) { self.answer = answer }
}

private final class Settings: SettingsStoring, @unchecked Sendable {
    private var values: [String: Any] = [:]
    func bool(forKey key: String) -> Bool? { values[key] as? Bool }
    func setBool(_ value: Bool, forKey key: String) { values[key] = value }
    func integer(forKey key: String) -> Int? { values[key] as? Int }
    func setInteger(_ value: Int, forKey key: String) { values[key] = value }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func setStringArray(_ value: [String], forKey key: String) { values[key] = value }
}

private struct Hooks: HookHealthProviding {
    func status() -> HookHealthStatus { .wired }
    func statuses(advising tools: Set<AgentTool>) -> [AgentTool: HookHealthStatus] {
        [.claudeCode: .wired, .codex: .missing(["Stop"])]
    }
    func reportsInterrupts() -> Bool? { true }
}

private final class Clock: @unchecked Sendable { var now: TimeInterval = 10_000 }

@MainActor private final class Bench {
    let reader = Reader(), holder = Holder(), listener = Listener(), settings = Settings(), clock = Clock()
    let model: ServingModel

    init() {
        let clock = clock
        model = ServingModel(holder: holder, reader: reader, health: Hooks(), settings: settings,
                             listener: listener, now: { Date(timeIntervalSince1970: clock.now) },
                             monotonicNow: { clock.now }, awakeNow: { clock.now })
    }

    var status: IngestStatus { model.ingestStatus(version: "test") }
    func work() { model.ingest(from: .claudeCode, hook("UserPromptSubmit")) }
}

private func hook(_ name: String) -> HookEvent {
    try! JSONDecoder().decode(HookEvent.self, from: Data(#"{"session_id":"s","hook_event_name":"\#(name)"}"#.utf8))
}

// MARK: - Why the Mac is held, or is not

@Test @MainActor func theStatusSaysWhyNothingIsHeld() {
    let bench = Bench()
    bench.model.refresh()
    #expect(bench.status.because == .nothingToDo)
    #expect(bench.status.power == .init(source: .ac, charge: 80, floor: 15))
    #expect(bench.status.standing == .auto)
    #expect(bench.status.hooks == ["claude-code": .wired, "codex": .missing])

    bench.model.intent = .stop
    #expect(bench.status.because == .off)
    bench.work()
    #expect(bench.status.because == .off, "Off is why, whoever works")

    bench.model.intent = .auto
    #expect(bench.status.because == .sessions)
    #expect(bench.status.holding)

    bench.reader.next = PowerReading(source: .battery, percent: 15)
    bench.model.refresh()
    #expect(bench.status.because == .floor)
    #expect(!bench.status.holding)
    bench.reader.next = PowerReading(source: .battery, percent: nil)
    bench.model.refresh()
    #expect(bench.status.because == .unknownPower)

    bench.reader.next = PowerReading(source: .ac, percent: 80)
    bench.holder.refuses = true
    bench.model.refresh()
    #expect(bench.status.because == .notHeld)
}

@Test @MainActor func onIsWhyEvenWhileAnAgentWorks() {
    let bench = Bench()
    bench.work()
    bench.model.intent = .serve
    #expect(bench.status.because == .on)
    #expect(bench.status.standing == .auto)
}

@Test @MainActor func aFloorThatRefusedLongAgoIsNotWhyNothingIsHeldNow() {
    // `lastSuppression` outlives the hold it ended. With nobody working, the
    // battery is not what a reader has to fix.
    let bench = Bench()
    bench.work()
    bench.reader.next = PowerReading(source: .battery, percent: 10)
    bench.model.refresh()
    bench.model.ingest(from: .claudeCode, hook("Stop"))
    #expect(bench.status.because == .nothingToDo)
}

@Test @MainActor func theStatusIsRightBeforeTheFirstTick() throws {
    let bench = Bench()
    try bench.model.startMonitoring(interval: 3_600, version: "test")
    #expect(bench.status.listening, "a reader that got an answer was told that nobody listens")
    #expect(bench.status.hookHealth == .wired)
}
