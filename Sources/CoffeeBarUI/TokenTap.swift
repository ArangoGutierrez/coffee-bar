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
    private(set) var today: Day
    /// When a plugin or a hook last reported a request, in this run of the app.
    private var lastRequest: [AgentTool: Date] = [:]
    /// The same of the telemetry of Claude Code.
    private(set) var lastTelemetry: Date?
    let socketPath: String

    /// Whether this copy of the app may read and write the ledger. Only one may,
    /// or each would save over what the other one counted.
    private enum Ownership { case notAsked, mine, anotherCopy, refused }
    private var ownership = Ownership.notAsked
    private var ledger = TokenLedger()
    private var isOnDisk = false
    /// Whether Claude Code sends here, as far as its settings could be read.
    private(set) var claudeSendsHere = false
    /// The tools that are set up to report each request.
    private var reporters: Set<AgentTool> = []
    /// The tools that reported a request.
    private var heard: Set<AgentTool> = []
    /// The tools whose set-up changed in this run of the app.
    private var changed: Set<AgentTool> = []
    /// The tools of which a turn went by without a count that should have come.
    private var missed: Set<AgentTool> = []
    private var misread: Set<Report> = []
    private var claudeIntake: TokenIntake

    /// The two ways on which counts come.
    private struct Report: Hashable {
        let tool: AgentTool
        let reporter: ReportedTwice.Reporter
    }

    /// What became of a file that could not be read.
    private enum OldFile { case kept(String), inTheWay }
    private var oldFile: OldFile?
    private var saveFailed = false
    private var deleteFailed = false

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
    @ObservationIgnored private var claudeReports = ReportedTwice()
    /// The session whose turn began last, until something is counted of its tool.
    @ObservationIgnored private var turn: [AgentTool: String] = [:]
    @ObservationIgnored private var share = BatteryShare()
    @ObservationIgnored private var unsaved = false
    @ObservationIgnored private var lastSave: TimeInterval?

    public convenience init() {
        let path = UnixOTLPReceiver.defaultSocketPath
        let settings = UserDefaultsSettingsStore()
        settings.removeWhatNobodyReads()
        self.init(socketPath: path,
                  claude: UnixOTLPReceiver(socketPath: path),
                  store: TokenStore(),
                  settings: settings,
                  battery: BatteryChargeReader(),
                  wiring: { TapWiringReader().claudeWiring(socketPath: path) },
                  home: NSHomeDirectory(),
                  zone: { .autoupdatingCurrent },
                  now: { Date() })
    }

    init(socketPath: String, claude: any OTLPReceiving,
         store: any TokenStoring, settings: any SettingsStoring, battery: any BatteryChargeReading,
         wiring: @escaping () -> TapWiring, home: String, zone: @escaping () -> TimeZone,
         now: @escaping () -> Date) {
        self.socketPath = socketPath
        claudeIntake = TokenIntake(claude)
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
    /// `reporters` are the tools that are set up to report each request, and `nil`
    /// when the caller does not know.
    public func readSettings(reporters: Set<AgentTool>? = nil) {
        if let reporters, reporters != self.reporters { self.reporters = reporters }
        let answer = readWiring(), sentHere = claudeSendsHere
        if answer != wiring { wiring = answer }
        switch wiring {
        case .wired: claudeSendsHere = true
        // Somebody may be half way through writing it, and the sessions that run
        // already send here whatever it says.
        case .ownUnreadable: break
        case .notWired, .incomplete, .foreign, .managed, .unreadable: claudeSendsHere = false
        }
        if claudeSendsHere != sentHere {
            if lastTelemetry != nil { lastTelemetry = nil }
            note(misread: false, by: Report(tool: .claudeCode, reporter: .telemetry))
        }
        follow()
    }

    /// The set-up of this tool is another one now. What was said through the last one
    /// is not true of it.
    func forget(_ tool: AgentTool) {
        lastRequest[tool] = nil
        heard.remove(tool)
        missed.remove(tool)
        turn[tool] = nil
        note(misread: false, by: Report(tool: tool, reporter: .plugin))
        changed.insert(tool)
    }

    /// Counts the request that `event` is about, or follows the turn it is part of.
    ///
    /// Only these two report a request. Whoever else sends such an event has no row in
    /// any window, and its counts would be in the total and nowhere else.
    func hear(_ event: HookEvent, from tool: AgentTool) {
        guard isOn, tool == .claudeCode || tool == .codex else { return }
        if event.isRequest { count(event, from: tool) } else { follow(event, of: tool) }
    }

    /// A request is counted before its turn ends, so a turn that ends without one
    /// means that something is too old or not trusted.
    private func follow(_ event: HookEvent, of tool: AgentTool) {
        switch event.kind {
        case .userPromptSubmit:
            turn[tool] = event.sessionID
        case .stop where turn[tool] == event.sessionID:
            turn[tool] = nil
            // The telemetry comes later, and has its own words.
            let hasOther = tool == .claudeCode && claudeSendsHere
            if reporters.contains(tool), !hasOther, !missed.contains(tool) { missed.insert(tool) }
        default:
            break
        }
    }

    /// Its session may be one that coffee-bar never saw start.
    private func count(_ event: HookEvent, from tool: AgentTool) {
        guard event.usage != nil || event.usageIsMisread else { return }
        turn[tool] = nil
        if missed.contains(tool) { missed.remove(tool) }
        note(misread: event.usageIsMisread, by: Report(tool: tool, reporter: .plugin))
        guard let usage = event.usage else { return }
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
        add(usage.samples(of: tool, session: event.sessionID), from: .plugin, elsewhere: folder)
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
    /// When each tool was last counted, in this run of the app.
    var lastCounted: [AgentTool: Date] {
        guard let lastTelemetry else { return lastRequest }
        return lastRequest.merging([.claudeCode: lastTelemetry], uniquingKeysWith: max)
    }
    /// Whether the counts of this tool come here, as far as anybody can tell.
    func isCounted(_ tool: AgentTool) -> Bool { isOn && isReported(tool) }
    private func isReported(_ tool: AgentTool) -> Bool {
        reporters.contains(tool) || heard.contains(tool) || (tool == .claudeCode && claudeSendsHere)
    }
    func state(of tool: AgentTool, now: Date, zone: TimeZone) -> AgentState.Count {
        guard isOn else { return .off }
        guard isReported(tool) else { return .notReported }
        if missed.contains(tool) { return .missedATurn }
        return lastCounted[tool].map { .last(TokenText.time(of: $0, now: now, zone: zone)) }
            ?? .none(since: changed.contains(tool) ? .setUp : .launch)
    }
    /// Whether anything of this tool is in the ledger.
    func hasCounts(of tool: AgentTool) -> Bool { summary(of: .quarter).tokens[tool] != nil }
    /// Whether a plugin reports the requests of Claude Code, and they are counted.
    var countsClaudeRequests: Bool { isOn && (reporters.contains(.claudeCode) || heard.contains(.claudeCode)) }
    /// Whether the counts of Claude Code lack the requests its plugin does not see.
    /// Lines that are in place and bring nothing do not have them either.
    var missesOwnRequests: Bool {
        isCounted(.claudeCode) && (!claudeSendsHere || (lastRequest[.claudeCode] != nil && lastTelemetry == nil))
    }
    /// Also true for a copy that was set aside, which no other thing shows.
    var canDelete: Bool { isOnDisk || !isEmpty }
    var isEmpty: Bool { ledger.isEmpty }
    var isShown: Bool { isCounting || !isEmpty || !notices.isEmpty }

    func summary(of period: TokenPeriod) -> TokenSummary {
        ledger.summary(of: today.adding(1 - period.length)...today)
    }

    /// The line in the foot of the panel. `nil` while nothing was ever counted.
    var foot: String? {
        isEmpty ? nil : TokenText.foot(today: summary(of: .today).total, isOn: isOn)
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
        out += AgentTool.allCases.filter { tool in misread.contains { $0.tool == tool } }.map(TokenText.notUnderstood)
        return out
    }

    func setOn(_ on: Bool) {
        settings.setBool(on, forKey: SettingsKey.countsTokens)
        isOn = on
        turn = [:]
        follow()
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
        isOn && (claudeSendsHere || !reporters.isEmpty || !heard.isEmpty)
    }

    /// Does what the settings ask for, once this copy of the app may.
    private func follow() {
        takeTheLedger()

        if claudeSendsHere, isCounting {
            claudeIntake.keepOpen { [weak self] in self?.receive($0) }
        } else {
            claudeIntake.close()
        }
    }

    private func note(misread isMisread: Bool, by report: Report) {
        guard isMisread != misread.contains(report) else { return }
        if isMisread { misread.insert(report) } else { misread.remove(report) }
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

    private func receive(_ message: Data) {
        let report = Report(tool: .claudeCode, reporter: .telemetry)
        guard let read = try? OTLPMetrics.decode(message) else {
            note(misread: true, by: report)
            return
        }
        if read.droppedCumulative > 0 || !read.unknownTokenMetrics.isEmpty {
            note(misread: true, by: report)
        } else if !read.samples.isEmpty {
            note(misread: false, by: report)
        }
        add(read.samples, from: .telemetry)
    }

    /// `elsewhere` is the repository for a session that is not known.
    private func add(_ samples: [TokenSample], from reporter: ReportedTwice.Reporter, elsewhere: String? = nil) {
        guard let tool = samples.first?.tool else { return }
        turnTheDay()
        for sample in samples {
            let sample = tool == .claudeCode ? sample.with(count: claudeReports.new(in: sample, from: reporter)) : sample
            let session = sessions.first { $0.tool == sample.tool && $0.sessionID == sample.sessionID }
            ledger.add(sample, repository: session.map(repository) ?? elsewhere, on: today)
        }
        switch reporter {
        case .plugin: lastRequest[tool] = now()
        case .telemetry: lastTelemetry = now()
        }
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

    enum Failure { case anotherCopy, other }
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
        receiver.stop()
        state = .failed(.other)
    }
}
