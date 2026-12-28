// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import CoffeeBarIngest
import CoffeeBarPower
import Foundation
import Testing
@testable import CoffeeBarUI

// What the token counter does with what arrives, with the sockets, the disk and
// the battery replaced. The messages are the recorded ones the decoder tests
// read, so what is added up here is what an agent really sent.

func tokenFixture(_ name: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/otlp/\(name)"))
}

/// `claude.bin`: 2 in, 4 out, 28,434 read from the cache, 5,507 written to it.
let claudeTotal = 33_947
/// `codex.bin`: 18,330 in, 5 out.
private let codexTotal = 18_335
let recordedSession = "11111111-2222-3333-4444-555555555555"

final class TokenFakeReceiver: OTLPReceiving, @unchecked Sendable {
    var startError: (any Error)?
    private(set) var starts = 0, stops = 0
    private(set) var isReady = false
    private(set) var failure: OTLPReceiverError?
    private var onChange: () -> Void = {}
    private var onMessage: (Data) -> Void = { _ in }

    func start(onChange: @escaping @Sendable () -> Void,
               onMessage: @escaping @Sendable (Data) -> Void) throws {
        starts += 1
        if let startError { throw startError }
        failure = nil
        (self.onChange, self.onMessage) = (onChange, onMessage)
    }
    func stop() {
        stops += 1
        (isReady, failure) = (false, nil)
    }

    var isRunning: Bool { starts > stops }
    func open() { isReady = true; onChange() }
    func fail(_ reason: OTLPReceiverError?) { (isReady, failure) = (false, reason); onChange() }
    /// The node is gone from the disk, which nobody is told about.
    func lose() { isReady = false }
    func send(_ message: Data) { onMessage(message) }
}

final class TokenMemoryStore: TokenStoring, @unchecked Sendable {
    struct Refused: Error {}
    var file: TokenLedger?
    var unreadable = false, refusesSave = false, refusesSetAside = false, refusesDelete = false
    var isElsewhere = false, refusesClaim = false
    /// The days on which a file was set aside.
    var copies: [Day] = []
    private(set) var saves = 0, asides = 0, claims = 0
    private(set) var forgets: [Day] = []

    func claim() throws -> Bool {
        claims += 1
        if refusesClaim { throw Refused() }
        return !isElsewhere
    }
    func holdsSomething() -> Bool { file != nil || unreadable || !copies.isEmpty }
    func load() throws -> TokenLedger {
        if unreadable { throw TokenLedgerError.unknownVersion(9) }
        return file ?? TokenLedger()
    }
    func save(_ ledger: TokenLedger) throws {
        if refusesSave { throw Refused() }
        saves += 1
        file = ledger.isEmpty ? nil : ledger
    }
    func setAside(on day: Day) throws -> URL? {
        if refusesSetAside { throw Refused() }
        asides += 1
        copies.append(day)
        unreadable = false
        return URL(fileURLWithPath: "/x/tokens-set-aside-\(day.text).json")
    }
    func forgetCopies(before day: Day) {
        forgets.append(day)
        copies.removeAll { $0 < day }
    }
    func delete() throws {
        if refusesDelete { throw Refused() }
        (file, unreadable, copies) = (nil, false, [])
    }
}

final class TokenFakeBattery: BatteryChargeReading, @unchecked Sendable {
    var raw = 5_000
    private(set) var reads = 0
    func read() -> BatteryCharge? {
        reads += 1
        return BatteryCharge(raw: raw, full: 10_000)
    }
}

final class TokenMemorySettings: SettingsStoring, @unchecked Sendable {
    private var values: [String: Any] = [:]
    func bool(forKey key: String) -> Bool? { values[key] as? Bool }
    func setBool(_ value: Bool, forKey key: String) { values[key] = value }
    func integer(forKey key: String) -> Int? { values[key] as? Int }
    func setInteger(_ value: Int, forKey key: String) { values[key] = value }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func setStringArray(_ value: [String], forKey key: String) { values[key] = value }
}

/// A tap with everything around it in memory.
@MainActor
final class TokenBench {
    let claude = TokenFakeReceiver(), store = TokenMemoryStore(), battery = TokenFakeBattery()
    let settings: TokenMemorySettings
    private(set) var codex: [(tap: CodexTap, receiver: TokenFakeReceiver)] = []
    var wiring = TapWiring.wired
    private(set) var wiringReads = 0
    /// 25 December 2026, 12:00 in Greenwich.
    var now = Date(timeIntervalSince1970: 1_798_200_000)
    var time: TimeInterval = 1_000
    var sessions: [AgentSession] = []
    private(set) var tap: TokenTap!

    init(wiring: TapWiring = .wired, settings: TokenMemorySettings = TokenMemorySettings(),
         store configure: (TokenMemoryStore) -> Void = { _ in }) {
        self.wiring = wiring
        self.settings = settings
        configure(store)
        tap = TokenTap(
            socketPath: "/tmp/m.sock", claude: claude,
            codex: { [unowned self] tap in
                let receiver = TokenFakeReceiver()
                codex.append((tap, receiver))
                return receiver
            },
            store: store, settings: settings, battery: battery,
            wiring: { [unowned self] in
                wiringReads += 1
                return self.wiring
            },
            home: "/Users/x", zone: { TimeZone(identifier: "GMT")! }, now: { [unowned self] in self.now })
        tap.readSettings()
        claude.open()
    }

    /// `start` is where it started, and `directory` where it is now.
    func session(_ id: String = recordedSession, in start: String?, now directory: String? = nil,
                 tool: AgentTool = .claudeCode, state: SessionState = .working) -> AgentSession {
        AgentSession(tool: tool, sessionID: id, cwd: directory.map { URL(fileURLWithPath: $0) },
                     startFolder: start.map { URL(fileURLWithPath: $0) }, repoName: nil, state: state, stateEnteredAt: now, lastEventAt: now,
                     lastEventAwake: 0, attentionSince: nil, turnCount: 0)
    }

    func tick(after seconds: TimeInterval = 0, working: Set<String> = [], source: PowerSource = .ac) {
        time += seconds
        now += seconds
        tap.tick(sessions: sessions, working: working, source: source, at: time)
    }

    var today: TokenSummary { tap.summary(of: .today) }
}

// MARK: - When it listens

@MainActor
@Test func theReceiverRunsOnlyWhileClaudeCodeSendsHere() {
    let bench = TokenBench(wiring: .notWired)
    #expect(bench.claude.starts == 0)
    #expect(bench.codex.isEmpty)

    bench.wiring = .wired
    bench.tap.readSettings()
    #expect(bench.claude.starts == 1)
    bench.claude.open()
    bench.tap.readSettings()
    #expect(bench.claude.starts == 1, "it runs already")

    // One that cannot be read stops nothing, but starts nothing either.
    #expect(TokenBench(wiring: .ownUnreadable).claude.starts == 0)

    for (index, other) in [TapWiring.notWired, .incomplete(["A"]), .foreign(["A"]), .managed(["A"]),
                           .unreadable("a.json")].enumerated() {
        bench.wiring = other
        bench.tap.readSettings()
        #expect(bench.claude.stops == index + 1, "\(other)")
        #expect(!bench.claude.isRunning, "\(other)")
        bench.wiring = .wired
        bench.tap.readSettings()
        #expect(bench.claude.isRunning)
        bench.claude.open()
    }
}

@MainActor
@Test func aHalfWrittenSettingsFileLosesNoCounts() throws {
    // Sessions that run already go on sending here, and do not repeat what
    // nobody took. So an editor that is half way through a save closes nothing.
    let bench = TokenBench()
    bench.wiring = .ownUnreadable
    bench.tap.readSettings()
    #expect(bench.claude.stops == 0)
    bench.claude.send(try tokenFixture("claude.bin"))
    #expect(bench.today.total == claudeTotal)
    #expect(bench.tap.isCounting)
    #expect(bench.tap.wiring == .ownUnreadable, "Preferences still has to say it")
    // It is read again, and the lines are gone.
    bench.wiring = .notWired
    bench.tap.readSettings()
    #expect(bench.claude.stops == 1)
    #expect(!bench.tap.isCounting)
    bench.wiring = .ownUnreadable
    bench.tap.readSettings()
    #expect(bench.claude.starts == 1, "a file nobody can read opened the socket")
}

@MainActor
@Test func codexListensOnlyWhileTheUserAsksForIt() throws {
    let bench = TokenBench(wiring: .notWired)
    bench.tap.setCountsCodex(true)
    let first = try #require(bench.codex.first)
    #expect(bench.codex.count == 1)
    #expect(first.tap.port == 8788)
    #expect(first.tap == bench.settings.codexTap())
    #expect(first.receiver.isRunning)
    first.receiver.open()
    bench.tap.readSettings()
    #expect(bench.codex.count == 1, "it runs already")

    // The lines carry the port, and the token in them stays good.
    #expect(bench.tap.setCodexPort(9_000))
    #expect(!first.receiver.isRunning)
    #expect(bench.codex.count == 2)
    #expect(bench.codex[1].tap == CodexTap(port: 9_000, token: first.tap.token))
    #expect(bench.codex[1].receiver.isRunning)
    #expect(!bench.tap.setCodexPort(80), "not a port a user may open")
    #expect(bench.codex.count == 2)

    bench.tap.setCountsCodex(false)
    #expect(!bench.codex[1].receiver.isRunning)
    #expect(bench.settings.codexTap() == nil)
    #expect(bench.tap.codexTap == nil)

    bench.tap.setCountsCodex(true)
    #expect(bench.codex.count == 3)
    #expect(bench.codex[2].tap.token != first.tap.token, "the old token was discarded")
}

@MainActor
@Test func whatArrivesAfterItWasTurnedOffIsNotCounted() throws {
    // A connection that was let in may still be sending.
    let bench = TokenBench(wiring: .notWired)
    bench.tap.setCountsCodex(true)
    let receiver = bench.codex[0].receiver
    receiver.open()
    receiver.send(try tokenFixture("codex.bin"))
    #expect(bench.today.total == codexTotal)
    bench.tap.setCountsCodex(false)
    receiver.send(try tokenFixture("codex.bin"))
    #expect(bench.today.total == codexTotal)
}

@MainActor
@Test func aReceiverThatFailedIsTriedAgain() {
    let bench = TokenBench(wiring: .notWired)
    bench.claude.startError = IngestError.alreadyServing("/tmp/m.sock")
    bench.wiring = .wired
    bench.tap.readSettings()
    #expect(bench.tap.notices == [TokenText.anotherCopyCounts])
    bench.claude.startError = nil
    bench.tap.readSettings()
    #expect(bench.claude.starts == 2)
    bench.claude.open()
    #expect(bench.tap.notices == [])

    // Something removed the socket while the app ran.
    bench.claude.lose()
    bench.tap.readSettings()
    #expect(bench.claude.stops == 1)
    #expect(bench.tap.notices == [TokenText.socketNotOpen])
    bench.tap.readSettings()
    #expect(bench.claude.starts == 3)
}

@MainActor
@Test func aTakenPortIsNamedAtOnce() {
    let bench = TokenBench(wiring: .notWired)
    bench.tap.setCountsCodex(true)
    #expect(bench.tap.notices == [])
    bench.codex[0].receiver.fail(.portTaken(8788))
    #expect(bench.tap.notices == [TokenText.portTaken(8788)])
    #expect(TokenText.portTaken(8788).contains("8788"))
    // The program that had it may be gone.
    bench.tap.readSettings()
    #expect(bench.codex.count == 1)
    #expect(bench.codex[0].receiver.starts == 2)
    bench.codex[0].receiver.open()
    #expect(bench.tap.notices == [])
    bench.codex[0].receiver.fail(.system(13))
    #expect(bench.tap.notices == [TokenText.portNotOpen(8788)])
}

@MainActor
@Test func aLateWordFromAClosedReceiverChangesNothing() {
    let bench = TokenBench()
    bench.wiring = .notWired
    bench.tap.readSettings()
    bench.claude.open()
    bench.wiring = .wired
    bench.tap.readSettings()
    #expect(bench.claude.starts == 2, "it was taken for one that runs")
}

// MARK: - What is counted, and for whom

@MainActor
@Test func aCountGoesToTheRepositoryItsSessionWorksIn() throws {
    let bench = TokenBench()
    bench.sessions = [bench.session("other", in: "/Users/x/src/other"),
                      bench.session(in: "/Users/x/src/coffee-bar/.worktrees/tap")]
    bench.tick()
    bench.claude.send(try tokenFixture("claude.bin"))
    #expect(bench.today.tokens == [.claudeCode: claudeTotal])
    #expect(bench.today.repositories.map(\.name) == ["coffee-bar"])

    // Claude Code sends the last counts when it has ended already.
    bench.sessions = [bench.session(in: "/Users/x/src/coffee-bar", state: .done)]
    bench.tick()
    bench.claude.send(try tokenFixture("claude.bin"))
    #expect(bench.today.repositories.map(\.tokens) == [2 * claudeTotal])
}

@MainActor
@Test func aCountStaysWithTheFolderItsSessionStartedIn() throws {
    // Named bug this catches: repositories called "Sources" and "tmp", because
    // the agent changed the directory for one command.
    let bench = TokenBench()
    for now in ["/Users/x/src/coffee-bar", "/Users/x/src/coffee-bar/Sources", "/tmp"] {
        bench.sessions = [bench.session(in: "/Users/x/src/coffee-bar", now: now)]
        bench.tick()
        bench.claude.send(try tokenFixture("claude.bin"))
    }
    #expect(bench.today.repositories.map(\.name) == ["coffee-bar"])
    #expect(bench.today.repositories.map(\.tokens) == [3 * claudeTotal])
}

@MainActor
@Test func theHomeFolderIsNotWrittenDownAsARepository() throws {
    let bench = TokenBench()
    let session = bench.session(in: "/Users/x")
    bench.sessions = [session]
    bench.tick(working: [session.id], source: .battery)
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.battery.raw -= 200
    bench.tick(after: 60, working: [session.id], source: .battery)
    #expect(bench.today.repositories.map(\.name) == [nil])
    #expect(bench.today.total == claudeTotal)
    #expect(abs(bench.today.sharedBatteryPercent - 2) < 0.001)
}

@MainActor
@Test func aCountOfAnUnknownSessionIsKeptWithoutARepository() throws {
    let bench = TokenBench()
    // Another tool may use the same ID.
    bench.sessions = [bench.session(in: "/Users/x/src/coffee-bar", tool: .cursor)]
    bench.tick()
    bench.claude.send(try tokenFixture("claude.bin"))
    #expect(bench.today.total == claudeTotal)
    #expect(bench.today.repositories.map(\.name) == [nil])
}

@MainActor
@Test func aDayEndsAtMidnightOnTheUsersClock() throws {
    let bench = TokenBench()
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tick(after: 12 * 3_600 - 1)
    #expect(bench.today.total == claudeTotal)
    bench.tick(after: 1)
    #expect(bench.today.total == 0)
    #expect(bench.tap.summary(of: .week).total == claudeTotal)
    bench.tick(after: 6 * 86_400 - 1)
    #expect(bench.tap.summary(of: .week).total == claudeTotal)
    bench.tick(after: 1)
    #expect(bench.tap.summary(of: .week).total == 0)
    #expect(bench.tap.summary(of: .quarter).total == claudeTotal)
    bench.tick(after: 83 * 86_400)
    #expect(bench.tap.summary(of: .quarter).total == 0)
}

@MainActor
@Test func aCountBelongsToTheDayItArrivedOn() throws {
    // Midnight may pass between two refreshes.
    let bench = TokenBench()
    bench.now += 12 * 3_600
    bench.claude.send(try tokenFixture("claude.bin"))
    #expect(bench.today.total == claudeTotal)
    bench.tick()
    #expect(bench.today.total == claudeTotal)
}

@MainActor
@Test func whatCannotBeReadIsSaidAndNotCounted() throws {
    let bench = TokenBench()
    bench.claude.send(Data([0xff, 0xff, 0xff]))
    #expect(bench.tap.notices == [TokenText.notUnderstood(.claudeCode)])
    #expect(bench.today.total == 0)
    // The next one is fine, so there is nothing to say any more.
    bench.claude.send(try tokenFixture("claude.bin"))
    #expect(bench.tap.notices == [])
    // Claude Code sends metrics about other things too.
    bench.claude.send(Data([0xff]))
    bench.claude.send(Data())
    #expect(bench.tap.notices == [TokenText.notUnderstood(.claudeCode)], "an empty message proves nothing")
}

@MainActor
@Test func whatCanBeReadIsCountedBesideWhatCannot() throws {
    // A release that renames one type must not take the other three with it.
    let bench = TokenBench()
    var renamed = try tokenFixture("claude.bin")
    let name = try #require(renamed.range(of: Data("cacheRead".utf8)))
    renamed.replaceSubrange(name, with: Data("cacheSeen".utf8))
    bench.claude.send(renamed)
    #expect(bench.today.total == claudeTotal - 28_434)
    #expect(bench.tap.notices == [TokenText.notUnderstood(.claudeCode)])

    // The same message as a running total: `aggregation_temporality` is 2.
    let totals = TokenBench()
    var running = try tokenFixture("claude.bin")
    // Every metric in it says so for itself.
    while let delta = running.range(of: Data([0x10, 1, 0x18, 1])) {
        running.replaceSubrange(delta, with: Data([0x10, 2, 0x18, 1]))
    }
    totals.claude.send(running)
    #expect(totals.today.total == 0)
    #expect(totals.tap.notices == [TokenText.notUnderstood(.claudeCode)])
}

// MARK: - The battery

@MainActor
@Test func batteryGoesToTheRepositoryThatWorked() {
    let bench = TokenBench()
    let session = bench.session(in: "/Users/x/src/coffee-bar")
    bench.sessions = [session, bench.session("idle", in: "/Users/x/src/other", state: .done)]
    bench.tick(working: [session.id], source: .battery)
    bench.battery.raw -= 200
    bench.tick(after: 60, working: [session.id], source: .battery)
    #expect(bench.today.repositories.map(\.name) == ["coffee-bar"])
    #expect(abs(bench.today.batteryPercent - 2) < 0.001)

    // On a charger there is nothing to share out.
    bench.battery.raw -= 200
    bench.tick(after: 60, working: [session.id], source: .ac)
    bench.battery.raw -= 200
    bench.tick(after: 60, working: [session.id], source: .battery)
    #expect(abs(bench.today.batteryPercent - 2) < 0.001)
}

@MainActor
@Test func nothingIsKeptAboutTheBatteryWhileNoToolIsCounted() {
    // Which repositories somebody worked in is not kept until they ask for it.
    let bench = TokenBench(wiring: .notWired)
    let session = bench.session(in: "/Users/x/src/coffee-bar")
    bench.sessions = [session]
    for _ in 0..<3 {
        bench.tick(after: 60, working: [session.id], source: .battery)
        bench.battery.raw -= 200
    }
    #expect(bench.today.batteryPercent == 0)
    #expect(bench.battery.reads == 0)
    bench.tap.save()
    #expect(bench.store.saves == 0)

    // The drop from while it was off is not counted afterwards either.
    bench.tap.setCountsCodex(true)
    bench.tick(after: 60, working: [session.id], source: .battery)
    bench.tap.setCountsCodex(false)
    bench.tick(after: 1, working: [session.id], source: .battery)
    bench.battery.raw -= 200
    bench.tap.setCountsCodex(true)
    bench.tick(after: 60, working: [session.id], source: .battery)
    #expect(bench.today.batteryPercent == 0)
    bench.battery.raw -= 100
    bench.tick(after: 60, working: [session.id], source: .battery)
    #expect(abs(bench.today.batteryPercent - 1) < 0.001)
}

// MARK: - The file

@MainActor
@Test func itSavesAtMostOnceAMinuteAndOnlyWhatIsNew() throws {
    let bench = TokenBench()
    bench.tick()
    #expect(bench.store.saves == 0, "nothing was counted")
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tick(after: 1)
    #expect(bench.store.saves == 1)
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tick(after: 59)
    #expect(bench.store.saves == 1)
    bench.tick(after: 1)
    #expect(bench.store.saves == 2)
    #expect(bench.store.file?.csv == bench.tap.exportCSV())
    bench.tick(after: 600)
    #expect(bench.store.saves == 2)

    // At quit there is no next time.
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tap.save()
    #expect(bench.store.saves == 3)
    bench.tap.save()
    #expect(bench.store.saves == 3)
}

@MainActor
@Test func whatWasSavedIsThereAfterARestart() throws {
    var kept = TokenLedger()
    let sample = TokenSample(tool: .codex, model: "m", kind: .output, source: nil, sessionID: nil, count: 7)
    kept.add(sample, repository: nil, on: Day(year: 2026, month: 12, day: 25))
    kept.add(sample, repository: nil, on: Day(year: 2026, month: 9, day: 26))
    kept.add(sample, repository: nil, on: Day(year: 2026, month: 9, day: 27))
    let bench = TokenBench { $0.file = kept }
    #expect(bench.today.total == 7)
    #expect(bench.tap.exportCSV().contains("2026-09-27"))
    #expect(!bench.tap.exportCSV().contains("2026-09-26"), "older than 90 days")
}

@MainActor
@Test func theFileOfAnAppThatRunsForMonthsForgetsToo() throws {
    let bench = TokenBench()
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tick()
    #expect(bench.store.file?.csv.contains("2026-12-25") == true)
    bench.tick(after: 90 * 86_400)
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tick(after: 60)
    #expect(bench.store.file?.csv.contains("2027-03-25") == true)
    #expect(bench.store.file?.csv.contains("2026-12-25") == false)
}

/// One day that is kept on 25 December 2026, and the last one that is not.
@MainActor
private func oldLedger() -> TokenLedger {
    var kept = TokenLedger()
    let sample = TokenSample(tool: .codex, model: "m", kind: .output, source: nil, sessionID: nil, count: 7)
    kept.add(sample, repository: nil, on: Day(year: 2026, month: 9, day: 26))
    kept.add(sample, repository: nil, on: Day(year: 2026, month: 9, day: 27))
    return kept
}

@MainActor
@Test func theFileForgetsAlsoWhenNobodyCountsAnyMore() throws {
    // Named bug this catches: 90 days are promised, and the file was written
    // again only when a new count came.
    let bench = TokenBench(wiring: .notWired) { $0.file = oldLedger() }
    bench.tick()
    #expect(bench.store.file?.csv.contains("2026-09-27") == true)
    #expect(bench.store.file?.csv.contains("2026-09-26") == false)
    #expect(bench.store.saves == 1)
    bench.tick(after: 11 * 3_600)
    #expect(bench.store.saves == 1, "nothing changed")
    // The day turns, and what was the oldest day goes. With it goes the file.
    bench.tick(after: 3_600)
    #expect(bench.store.file == nil)
    #expect(bench.store.forgets == [Day(year: 2026, month: 9, day: 27), Day(year: 2026, month: 9, day: 28)])
}

@MainActor
@Test func aCopyThatWasSetAsideCanStillBeDeleted() {
    // The notice about it is gone after a restart, and so was the button.
    let first = Day(year: 2026, month: 9, day: 27)
    let bench = TokenBench(wiring: .notWired) { $0.copies = [first] }
    #expect(bench.tap.notices == [])
    #expect(bench.tap.canDelete)
    bench.tap.deleteAll()
    #expect(!bench.tap.canDelete)
    #expect(bench.store.copies == [])

    // One that nobody deletes goes by itself when its 90 days are over.
    let left = TokenBench(wiring: .notWired) { $0.copies = [first] }
    left.tick(after: 11 * 3_600)
    #expect(left.store.copies == [first])
    left.tick(after: 3_600)
    #expect(left.store.copies == [])
    #expect(!left.tap.canDelete)
}

@MainActor
@Test func aSecondCopyOfTheAppCountsNothingAndOverwritesNothing() throws {
    let bench = TokenBench { $0.isElsewhere = true }
    #expect(bench.claude.starts == 0)
    #expect(bench.tap.notices == [TokenText.anotherCopyCounts])
    #expect(!bench.tap.isCounting)
    #expect(!bench.tap.canDelete)
    bench.tap.setCountsCodex(true)
    #expect(bench.codex.allSatisfy { $0.receiver.starts == 0 })
    #expect(bench.tap.notices == [TokenText.anotherCopyCounts], "said once for both")
    bench.sessions = [bench.session(in: "/Users/x/src/coffee-bar")]
    bench.tick(working: [bench.sessions[0].id], source: .battery)
    bench.battery.raw -= 200
    bench.tick(after: 60, working: [bench.sessions[0].id], source: .battery)
    bench.tap.save()
    #expect(bench.store.saves == 0)
    #expect(bench.today.batteryPercent == 0)

    // Nor does it touch the files of the first copy, which counts on.
    var theirs = TokenLedger()
    theirs.add(TokenSample(tool: .codex, model: "m", kind: .output, source: nil, sessionID: nil, count: 7),
               repository: nil, on: Day(year: 2026, month: 12, day: 25))
    bench.store.file = theirs
    bench.tap.deleteAll()
    bench.tick(after: 12 * 3_600)
    #expect(bench.store.file == theirs)
    #expect(bench.store.forgets == [])

    // The first copy quits.
    bench.store.isElsewhere = false
    bench.tap.readSettings()
    #expect(bench.claude.starts == 1)
    #expect(bench.codex.map(\.receiver.starts) == [1])
    #expect(bench.tap.notices == [])
    bench.claude.open()
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tick(after: 60)
    let file = try #require(bench.store.file)
    #expect(file.csv.contains("2026-12-25,codex,,m,,output,7,"), "it wrote over what the other copy had counted")
    #expect(file.csv.contains("2026-12-26,claudeCode,"))
}

@MainActor
@Test func whoeverDoesNotCountHearsNothingOfAnotherCopy() {
    let bench = TokenBench(wiring: .notWired) { ($0.isElsewhere, $0.file) = (true, oldLedger()) }
    #expect(bench.store.claims == 1)
    #expect(bench.tap.notices == [])
    #expect(!bench.tap.isShown)
}

@MainActor
@Test func aFolderThatCannotBeUsedIsSaid() {
    let bench = TokenBench { $0.refusesClaim = true }
    #expect(bench.tap.notices == [TokenText.folderNotUsable])
    #expect(bench.claude.starts == 0)
    #expect(!bench.tap.isCounting)
    bench.store.refusesClaim = false
    bench.tap.readSettings()
    #expect(bench.tap.notices == [])
    #expect(bench.claude.starts == 1)
}

@MainActor
@Test func nothingIsClaimedUntilSomebodyWantsToCount() {
    // The lock is a file, and nothing is written before the user asks.
    let bench = TokenBench(wiring: .notWired)
    bench.tap.readSettings()
    bench.tick()
    #expect(bench.store.claims == 0)
    #expect(bench.store.forgets == [])
    bench.tap.setCountsCodex(true)
    #expect(bench.store.claims == 1)
    #expect(bench.codex.map(\.receiver.starts) == [1])
    bench.tap.readSettings()
    #expect(bench.store.claims == 1, "it has it already")
}

@MainActor
@Test func aSaveThatFailsIsShownAndCountingGoesOn() throws {
    let bench = TokenBench()
    bench.store.refusesSave = true
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tick()
    #expect(bench.tap.notices == [TokenText.notSaved])
    bench.claude.send(try tokenFixture("claude.bin"))
    #expect(bench.today.total == 2 * claudeTotal)
    bench.store.refusesSave = false
    bench.tick(after: 59)
    #expect(bench.store.saves == 0, "a full disk is not asked at every event")
    bench.tick(after: 1)
    #expect(bench.store.saves == 1)
    #expect(bench.tap.notices == [])
}

@MainActor
@Test func aFileThatCannotBeReadIsKeptAndSaid() throws {
    let bench = TokenBench(wiring: .notWired) { $0.unreadable = true }
    #expect(bench.store.asides == 1)
    #expect(bench.tap.isShown, "somebody who counts no more has lost what was counted")
    #expect(bench.tap.notices == [TokenText.startedOver(kept: "tokens-set-aside-2026-12-25.json")])
    bench.wiring = .wired
    bench.tap.readSettings()
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tick()
    #expect(bench.store.saves == 1)
}

@MainActor
@Test func aFileThatCannotBeMovedAwayIsNotOverwritten() throws {
    let bench = TokenBench { ($0.unreadable, $0.refusesSetAside) = (true, true) }
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tick()
    bench.tap.save()
    #expect(bench.store.saves == 0)
    #expect(bench.today.total == claudeTotal)
    #expect(bench.tap.notices == [TokenText.fileInTheWay])

    // The user may give it up.
    bench.tap.deleteAll()
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tick(after: 60)
    #expect(bench.store.saves == 1)
    #expect(bench.tap.notices == [])
}

@MainActor
@Test func deleteAllLeavesNothing() throws {
    let bench = TokenBench()
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tick()
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tap.deleteAll()
    #expect(bench.store.file == nil)
    #expect(bench.today.total == 0)
    #expect(bench.tap.isEmpty)
    // What was counted since the last save must not bring the file back.
    bench.tap.save()
    #expect(bench.store.file == nil)
}

@MainActor
@Test func aDeleteThatFailsSaysSoAndHidesNothing() throws {
    let bench = TokenBench()
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.tick()
    bench.store.refusesDelete = true
    bench.tap.deleteAll()
    #expect(bench.today.total == claudeTotal)
    #expect(bench.tap.notices == [TokenText.notDeleted])
    bench.store.refusesDelete = false
    bench.tap.deleteAll()
    #expect(bench.tap.notices == [])
}

// MARK: - Whether there is anything to show

@MainActor
@Test func thePanelSaysNothingUntilThereIsSomethingToSay() throws {
    let bench = TokenBench(wiring: .notWired)
    #expect(!bench.tap.isShown)
    bench.wiring = .incomplete(["A"])
    bench.tap.readSettings()
    #expect(!bench.tap.isShown, "Preferences says what is missing")
    bench.wiring = .wired
    bench.tap.readSettings()
    #expect(bench.tap.isShown)
    bench.claude.open()
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.wiring = .notWired
    bench.tap.readSettings()
    #expect(bench.tap.isShown, "what was counted does not disappear")
    bench.tap.deleteAll()
    #expect(!bench.tap.isShown)
    bench.tap.setCountsCodex(true)
    #expect(bench.tap.isShown)
}

@MainActor
@Test func theFirstCountsAreTimed() throws {
    let bench = TokenBench()
    #expect(bench.tap.lastCounted == [:])
    bench.claude.send(Data())
    #expect(bench.tap.lastCounted == [:])
    bench.claude.send(try tokenFixture("claude.bin"))
    #expect(bench.tap.lastCounted == [.claudeCode: bench.now])
}

@MainActor
@Test func whatWasSaidAboutAnOldConnectionIsForgotten() throws {
    // Named bug this catches: "The last count came at 11:02" beside a port that
    // was opened a minute ago, with lines the user has not pasted yet.
    let bench = TokenBench()
    bench.tap.setCountsCodex(true)
    bench.codex[0].receiver.open()
    bench.claude.send(try tokenFixture("claude.bin"))
    bench.codex[0].receiver.send(try tokenFixture("codex.bin"))
    bench.codex[0].receiver.send(Data([0xff]))
    #expect(bench.tap.notices == [TokenText.notUnderstood(.codex)])
    #expect(bench.tap.setCodexPort(9_000))
    #expect(bench.tap.lastCounted == [.claudeCode: bench.now])
    #expect(bench.tap.notices == [])

    bench.claude.send(Data([0xff]))
    #expect(bench.tap.notices == [TokenText.notUnderstood(.claudeCode)])
    bench.wiring = .notWired
    bench.tap.readSettings()
    #expect(bench.tap.lastCounted == [:])
    #expect(bench.tap.notices == [])
    #expect(bench.today.total == claudeTotal + codexTotal, "the counts themselves stay")
}
