// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import CoffeeBarIngest
import CoffeeBarPower
import Foundation
import Observation

/// The days a window can add up. All of them end today.
enum TokenPeriod: CaseIterable {
    case today, week, quarter

    var length: Int {
        switch self {
        case .today: 1
        case .week: 7
        case .quarter: TokenLedger.daysKept
        }
    }
}

/// Counts the tokens the agents report, beside the battery that went meanwhile.
///
/// It joins the parts that each do one thing: the receivers take a message, the
/// decoder reads the counts, the ledger adds them up and the store keeps them.
/// A request that a plugin reports comes with the hook events instead, and needs
/// no receiver. Nothing is written until an agent is set up to report.
@MainActor
@Observable
public final class TokenTap {

    /// A write of the whole file, so not at every message.
    private static let saveInterval: TimeInterval = 60
    /// Enough for the requests that come between two reports of the same one.
    private static let mostRequestsKnown = 256

    /// The user's own switch. On until it is turned off.
    private(set) var isOn: Bool
    private(set) var wiring = TapWiring.notWired
    /// `nil` while the user does not want Codex counted.
    private(set) var codexTap: CodexTap?
    private(set) var today: Day
    /// When each tool was last counted, in this run of the app.
    private(set) var lastCounted: [AgentTool: Date] = [:]
    let socketPath: String

    /// Whether this copy of the app may read and write the ledger. Only one may,
    /// or each would save over what the other one counted.
    private enum Ownership { case notAsked, mine, anotherCopy, refused }
    private var ownership = Ownership.notAsked
    private var ledger = TokenLedger()
    private var isOnDisk = false
    /// Whether Claude Code sends here, as far as its settings could be read.
    private(set) var claudeSendsHere = false
    /// The tools whose plugin is installed.
    private var plugins: Set<AgentTool> = []
    /// The tools that reported a request.
    private var heard: Set<AgentTool> = []
    private var misread: Set<AgentTool> = []
    private var claudeIntake: TokenIntake
    private var codexIntake: TokenIntake?

    /// What became of a file that could not be read.
    private enum OldFile { case kept(String), inTheWay }
    private var oldFile: OldFile?
    private var saveFailed = false
    private var deleteFailed = false

    @ObservationIgnored private let makeCodexReceiver: (CodexTap) -> any OTLPReceiving
    @ObservationIgnored private let store: any TokenStoring
    @ObservationIgnored private let settings: any SettingsStoring
    @ObservationIgnored private let battery: any BatteryChargeReading
    @ObservationIgnored private let readWiring: () -> TapWiring
    @ObservationIgnored private let home: String
    @ObservationIgnored private let zone: () -> TimeZone
    @ObservationIgnored private let now: () -> Date

    @ObservationIgnored private var sessions: [AgentSession] = []
    /// The requests counted last, the newest at the end.
    @ObservationIgnored private var known: [String] = []
    @ObservationIgnored private var share = BatteryShare()
    @ObservationIgnored private var unsaved = false
    @ObservationIgnored private var lastSave: TimeInterval?

    public convenience init() {
        let path = UnixOTLPReceiver.defaultSocketPath
        self.init(socketPath: path,
                  claude: UnixOTLPReceiver(socketPath: path),
                  codex: { LoopbackOTLPReceiver(port: $0.port, token: $0.token) },
                  store: TokenStore(),
                  settings: UserDefaultsSettingsStore(),
                  battery: BatteryChargeReader(),
                  wiring: { TapWiringReader().claudeWiring(socketPath: path) },
                  home: NSHomeDirectory(),
                  zone: { .autoupdatingCurrent },
                  now: { Date() })
    }

    init(socketPath: String, claude: any OTLPReceiving,
         codex: @escaping (CodexTap) -> any OTLPReceiving,
         store: any TokenStoring, settings: any SettingsStoring, battery: any BatteryChargeReading,
         wiring: @escaping () -> TapWiring, home: String, zone: @escaping () -> TimeZone,
         now: @escaping () -> Date) {
        self.socketPath = socketPath
        claudeIntake = TokenIntake(claude)
        makeCodexReceiver = codex
        self.store = store
        self.settings = settings
        self.battery = battery
        readWiring = wiring
        self.home = home
        self.zone = zone
        self.now = now
        isOn = settings.bool(forKey: SettingsKey.countsTokens) ?? true
        today = Day(now(), in: zone())
    }

    // MARK: - What the model calls

    /// Reads who wants to be counted, and opens or closes the receivers. A
    /// receiver that failed is tried again.
    ///
    /// `plugins` are the tools whose plugin is installed, and `nil` when the
    /// caller does not know.
    public func readSettings(plugins: Set<AgentTool>? = nil) {
        if let plugins, plugins != self.plugins { self.plugins = plugins }
        let answer = readWiring(), sentHere = claudeSendsHere
        if answer != wiring { wiring = answer }
        switch wiring {
        case .wired: claudeSendsHere = true
        // Somebody may be half way through writing it, and the sessions that run
        // already send here whatever it says.
        case .ownUnreadable: break
        case .notWired, .incomplete, .foreign, .managed, .unreadable: claudeSendsHere = false
        }
        if claudeSendsHere != sentHere { forgetConnection(of: .claudeCode) }
        follow()
    }

    /// Counts the request that `event` is about. Its session may be one that
    /// coffee-bar never saw start.
    func count(_ event: HookEvent, from tool: AgentTool) {
        // The telemetry of Claude Code has all its requests, this one too.
        guard let usage = event.usage, isOn, tool != .claudeCode || !claudeSendsHere else { return }
        if !heard.contains(tool) {
            heard.insert(tool)
            takeTheLedger()
        }
        guard ownership == .mine else { return }
        if let id = usage.id {
            guard !known.contains(id) else { return }
            known = known.suffix(Self.mostRequestsKnown - 1) + [id]
        }
        let folder = event.cwd.flatMap { SessionLabel.repository(for: URL(fileURLWithPath: $0), home: home) }
        add(usage.samples(of: tool, session: event.sessionID), elsewhere: folder)
    }

    /// `working` has the IDs of the sessions that work. One that waits at a
    /// prompt holds the Mac too, and is not among them. `time` is on the clock
    /// that counts sleep, because what the battery loses in a sleep is nobody's
    /// work.
    public func tick(sessions: [AgentSession], working: Set<String>, source: PowerSource,
                     at time: TimeInterval) {
        self.sessions = sessions
        turnTheDay()
        if isCounting {
            let folders = sessions.filter { working.contains($0.id) }.map(repository)
            if let loss = share.sample(charge: battery.read(), source: source, working: folders, at: time) {
                ledger.addBattery(loss.percent, to: loss.owner, on: today)
                unsaved = true
            }
        } else {
            share = BatteryShare()
        }
        if unsaved, lastSave.map({ time - $0 >= Self.saveInterval }) ?? true {
            lastSave = time
            save()
        }
    }

    /// Writes what is new. Also for the moment before the app quits.
    public func save() {
        if case .inTheWay = oldFile { return }
        guard unsaved else { return }
        do {
            try store.save(ledger)
            unsaved = false
            saveFailed = false
        } catch {
            saveFailed = true
        }
        isOnDisk = store.holdsSomething()
    }

    // MARK: - What the windows show and do

    var isCounting: Bool { isWanted && ownership == .mine }
    /// Whether the counts of this tool come here, as far as anybody can tell.
    func isCounted(_ tool: AgentTool) -> Bool {
        isOn && (plugins.contains(tool) || heard.contains(tool) || (tool == .claudeCode && claudeSendsHere)
            || (tool == .codex && codexTap != nil))
    }
    /// Also true for a copy that was set aside, which no other thing shows.
    var canDelete: Bool { isOnDisk || !isEmpty }
    var codexIntakeState: TokenIntake.State { codexIntake?.state ?? .closed }
    var isEmpty: Bool { ledger.isEmpty }
    var isShown: Bool { isCounting || !isEmpty || !notices.isEmpty }

    func summary(of period: TokenPeriod) -> TokenSummary {
        ledger.summary(of: today.adding(1 - period.length)...today)
    }

    func exportCSV() -> String { ledger.csv }

    /// What went wrong and is still wrong, the worst first.
    var notices: [String] {
        var out: [String] = []
        switch oldFile {
        case .kept(let name): out.append(TokenText.startedOver(kept: name))
        case .inTheWay: out.append(TokenText.fileInTheWay)
        case nil: break
        }
        if isWanted {
            switch ownership {
            case .anotherCopy: out.append(TokenText.anotherCopyCounts)
            case .refused: out.append(TokenText.folderNotUsable)
            case .notAsked, .mine: break
            }
        }
        if saveFailed { out.append(TokenText.notSaved) }
        if deleteFailed { out.append(TokenText.notDeleted) }
        if case .failed(let reason) = claudeIntake.state {
            out.append(reason == .anotherCopy ? TokenText.anotherCopyCounts : TokenText.socketNotOpen)
        }
        if let codexTap, case .failed(let reason) = codexIntake?.state {
            out.append(reason == .portTaken ? TokenText.portTaken(codexTap.port)
                                            : TokenText.portNotOpen(codexTap.port))
        }
        out += AgentTool.allCases.filter(misread.contains).map(TokenText.notUnderstood)
        return out
    }

    func setOn(_ on: Bool) {
        settings.setBool(on, forKey: SettingsKey.countsTokens)
        isOn = on
        follow()
    }

    func setCountsCodex(_ counts: Bool) {
        if counts { settings.turnCodexTapOn() } else { settings.turnCodexTapOff() }
        follow()
    }

    /// `false` when a user may not open that port.
    func setCodexPort(_ port: Int) -> Bool {
        guard settings.setCodexPort(port) else { return false }
        follow()
        return true
    }

    func deleteAll() {
        guard ownership == .mine else { return }
        do {
            try store.delete()
            ledger = TokenLedger()
            unsaved = false
            (oldFile, saveFailed, deleteFailed) = (nil, false, false)
        } catch {
            deleteFailed = true
        }
        isOnDisk = store.holdsSomething()
    }

    // MARK: - Inside

    private var isWanted: Bool {
        isOn && (claudeSendsHere || codexTap != nil || !plugins.isEmpty || !heard.isEmpty)
    }

    /// Does what the settings ask for, once this copy of the app may.
    private func follow() {
        let wanted = settings.codexTap()
        if wanted != codexTap {
            codexIntake?.close()
            codexIntake = wanted.map { TokenIntake(makeCodexReceiver($0)) }
            codexTap = wanted
            forgetConnection(of: .codex)
        }
        takeTheLedger()

        if claudeSendsHere, isCounting {
            claudeIntake.keepOpen { [weak self] in self?.receive($0, from: .claudeCode) }
        } else {
            claudeIntake.close()
        }
        if isCounting {
            codexIntake?.keepOpen { [weak self] in self?.receive($0, from: .codex) }
        }
    }

    /// What was said about a connection is not true of the next one.
    private func forgetConnection(of tool: AgentTool) {
        if lastCounted[tool] != nil { lastCounted[tool] = nil }
        if misread.contains(tool) { misread.remove(tool) }
    }

    /// Asked again at each reading of the settings, because the copy that has it
    /// may have quit. Nothing is touched while nobody counts and nothing is kept.
    private func takeTheLedger() {
        guard ownership != .mine, isWanted || store.holdsSomething() else { return }
        let answer: Ownership
        do { answer = try store.claim() ? .mine : .anotherCopy } catch { answer = .refused }
        if answer != ownership { ownership = answer }
        if answer == .mine { load() }
    }

    private func load() {
        do {
            ledger = try store.load()
        } catch {
            // Overwriting it would destroy counts that a newer version, or a
            // person, can still read.
            do {
                oldFile = try store.setAside(on: today).map { .kept($0.lastPathComponent) }
            } catch {
                oldFile = .inTheWay
            }
        }
        forgetOldDays()
    }

    private func turnTheDay() {
        let day = Day(now(), in: zone())
        guard day != today else { return }
        today = day
        forgetOldDays()
    }

    /// Also while nobody counts: the 90 days are promised for what is kept, and
    /// not for as long as something new comes.
    private func forgetOldDays() {
        guard ownership == .mine else { return }
        let before = ledger
        ledger.prune(today: today)
        if ledger != before { unsaved = true }
        store.forgetCopies(before: TokenLedger.firstDay(today: today))
        isOnDisk = store.holdsSomething()
    }

    private func receive(_ message: Data, from tool: AgentTool) {
        guard let read = try? OTLPMetrics.decode(message) else {
            misread.insert(tool)
            return
        }
        if read.droppedCumulative > 0 || !read.unknownTokenMetrics.isEmpty {
            misread.insert(tool)
        } else if !read.samples.isEmpty {
            misread.remove(tool)
        }
        add(read.samples)
    }

    /// `elsewhere` is the repository for a session that is not known.
    private func add(_ samples: [TokenSample], elsewhere: String? = nil) {
        guard let tool = samples.first?.tool else { return }
        turnTheDay()
        for sample in samples {
            let session = sessions.first { $0.tool == sample.tool && $0.sessionID == sample.sessionID }
            ledger.add(sample, repository: session.map(repository) ?? elsewhere, on: today)
        }
        lastCounted[tool] = now()
        unsaved = true
    }

    /// By the folder it started in. An agent that changes the directory for one
    /// command has not changed what it works on.
    private func repository(of session: AgentSession) -> String? {
        session.startFolder.flatMap { SessionLabel.repository(for: $0, home: home) }
    }
}

/// One receiver, kept open for as long as its counts are wanted.
@MainActor
@Observable
final class TokenIntake {

    enum Failure { case anotherCopy, portTaken, other }
    enum State: Equatable { case closed, opening, open, failed(Failure) }

    private(set) var state = State.closed
    @ObservationIgnored private let receiver: any OTLPReceiving

    init(_ receiver: any OTLPReceiving) { self.receiver = receiver }

    func keepOpen(_ onMessage: @escaping @MainActor (Data) -> Void) {
        switch state {
        case .opening:
            return
        case .open:
            // Started again by the next call. The old one needs a moment to let
            // go of its lock.
            if !receiver.isReady { fail() }
        case .closed, .failed:
            state = .opening
            do {
                // A receiver calls back on the main thread.
                try receiver.start(
                    onChange: { [weak self] in MainActor.assumeIsolated { self?.changed() } },
                    onMessage: { [weak self] message in
                        MainActor.assumeIsolated {
                            // A connection that was let in may outlive `close`.
                            guard let self, self.state != .closed else { return }
                            onMessage(message)
                        }
                    })
            } catch IngestError.alreadyServing {
                state = .failed(.anotherCopy)
            } catch {
                state = .failed(.other)
            }
        }
    }

    func close() {
        if state == .opening || state == .open { receiver.stop() }
        if state != .closed { state = .closed }
    }

    private func changed() {
        guard state != .closed else { return }
        if receiver.isReady { state = .open } else { fail() }
    }

    private func fail() {
        // Read before `stop`, which forgets it.
        let isTaken = if case .portTaken = receiver.failure { true } else { false }
        receiver.stop()
        state = .failed(isTaken ? .portTaken : .other)
    }
}
