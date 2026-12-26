// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
@testable import CoffeeBarCore

private func against(_ memory: MemoryPressure = .normal, load: Double? = 0.4,
                     heat: MachineHeat = .nominal) -> [HeavyWork.Obstacle] {
    HeavyWork(memory: memory, loadPerCore: load, heat: heat).against
}

@Test func thereIsRoomOnAQuietMac() {
    #expect(against() == [])
    #expect(HeavyWork(memory: .normal, loadPerCore: 0.4, heat: .nominal).room)
}

@Test func theProcessorsAreFullWhenEveryOneHasAThread() {
    // On 2026-12-25 fifty-six busy loops on 14 cores, 4.0 for each, starved the
    // window server until macOS ended the login session.
    #expect(against(load: 0.99) == [])
    #expect(against(load: 1) == [.processors])
    #expect(against(load: 4) == [.processors])
}

@Test func everyObstacleIsNamed() {
    #expect(against(.warning) == [.memory])
    #expect(against(.critical) == [.memory])
    #expect(against(heat: .fair) == [])
    #expect(against(heat: .serious) == [.heat])
    #expect(against(heat: .critical) == [.heat])
    #expect(against(.warning, load: 2, heat: .serious) == [.memory, .processors, .heat])
    #expect(!HeavyWork(memory: .warning, loadPerCore: 0.4, heat: .nominal).room)
}

@Test func whatNobodyCanTellIsNoObstacle() {
    // The caller can see that it is missing. An answer of "no room" would stop
    // work for a reason that nobody measured.
    #expect(against(.unknown, load: nil, heat: .unknown) == [])
}

@Test func theLoadIsToldInHundredths() {
    #expect(HeavyWork(memory: .normal, loadPerCore: 0.41666, heat: .nominal).loadPerCore == 0.42)
    // The rule reads the number that is told, so the two cannot disagree.
    #expect(against(load: 0.996) == [.processors])
}
