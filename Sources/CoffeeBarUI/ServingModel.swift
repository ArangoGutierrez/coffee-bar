// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import CoffeeBarCore
import CoffeeBarIngest
import CoffeeBarPower

// `import Observation` is required: the `@Observable` macro lives there. The
// POC got it transitively from `import SwiftUI` in the same file. This file
// has no SwiftUI import, so it must ask for Observation directly.

/// Wires the reader and the controller to the assertion.
///
/// This type holds no policy. It samples power, asks `HoldController` what the
/// state should be, and makes IOKit match. Every decision lives in
/// `CoffeeBarCore`.
@MainActor
@Observable
public final class ServingModel {
    private let holder: any AssertionHolding
    private let reader: any PowerReadingProviding
    private let floorSleep: FloorSleep?
    private let health: any HookHealthProviding
    private let helper: any PrivilegedHelperStateProviding
    /// Where the answer to "is the registered helper the thing running lid-closed
    /// mode" comes from (issue #71c).
    ///
    /// A SEAM and not a call, for a reason of its own on top of the ones the
    /// other dependencies here have: the shipping implementation lives in the
    /// one app-layer file entitled to name `SMAppService`, and this file is not
    /// it. `RegisteredHelperReporting` is what carries that answer across the
    /// boundary without moving the entitlement.
    private let registration: any RegisteredHelperReporting
    /// How the helper is asked to end its hold, and how the registration is
    /// taken back off (issue #71).
    ///
    /// A SEAM and a SECOND one, beside `registration` rather than folded into
    /// it, because those are a read and these are actions: the file that reports
    /// whether macOS runs the daemon and the file that reaches the daemon are
    /// the same type in the shipping app, and that is a fact about
    /// `PrivilegedHelperClient` rather than a rule this model should encode.
    /// A conformer built for a preview implements the read and opts out of the
    /// rest.
    private let removal: any HelperRemovalControlling
    /// Whether this machine's sleep is disabled, read back after the revert.
    ///
    /// **The VERIFICATION in "removal is verified", and the reason it is a
    /// separate reading rather than the revert's own answer.** The helper
    /// reports what it BELIEVES it did, across an XPC boundary, about a setting
    /// this process cannot write and did not observe. Reading `pmset` afterwards
    /// asks the machine instead, and the two can disagree: a reply saying the
    /// hold ended over a flag that is still set means something other than this
    /// helper is holding it, and that is precisely the state in which removing
    /// the helper strands the Mac.
    private let sleepHold: any SleepHoldReporting
    private let listener: any IngestListening
    private let settings: any SettingsStoring
    /// Where the published version manifest comes from (issue #29).
    ///
    /// A SEAM and not a call, for the reason every other dependency here is one:
    /// the real implementation reaches the project site, and a check that took
    /// it would post a request from whichever machine runs the suite — from a
    /// build server, from an aeroplane, from a laptop that never asked to.
    ///
    /// The model holds the protocol and never the fetcher's type, so this file
    /// stays out of the one place in this application allowed to name
    /// `URLSession`. `thePreferencesWindowNeverReachesTheNetworkItself` holds
    /// the same line one layer up.
    private let updates: any ReleaseManifestFetching
    private let policy: StalePolicy
    private let now: @Sendable () -> Date
    private let monotonicNow: @Sendable () -> TimeInterval
    /// Stops while the Mac sleeps, so a night asleep is not a silent agent.
    private let awakeNow: @Sendable () -> TimeInterval
    private let safetyTimeout: TimeInterval
    private var controller = HoldController()
    private var manualHoldDeadline: TimeInterval?
    private var manualHoldPriorIntent: UserIntent?
    @ObservationIgnored private var manualHoldTimer: Timer?
    public private(set) var manualHoldRemaining: TimeInterval?
    private var hasAdvisorySnapshot = false
    private var interruptsReported: Set<AgentTool> = []
    private var safetyRevertsInFlight = 0
    private var safetyRevertWaiting = false
    private var safetyAttempt: UUID?
    private var lastSafetyAttempt: TimeInterval?
    private var holdsReleased = false
    private enum SafetyCondition { case normal, floor, unknown }
    private var safetyCondition = SafetyCondition.normal
    private var floorGate = FloorSleepGate()
    private var floorTimer: Timer?
    private var releaseError: String?
    private var sleepError: String?
    private var sleepIsOffWithoutHelper = false
    /// What stopped the floor from doing its work, for the panel.
    public var sleepRequestError: String? {
        let stranded = sleepIsOffWithoutHelper
            ? "Sleep is turned off on this Mac, so it stays awake whatever coffee-bar does. \(Self.turnSleepOn)" : nil
        let parts = [releaseError, stranded, sleepError].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
    @ObservationIgnored var onSafetyCompletion: (@MainActor () -> Void)?
    /// Tests can hold the deadline pending; nil uses the real timeout.
    @ObservationIgnored var safetyTimeoutWait: (@Sendable () async -> Void)?

    /// The composition root for process demotion, or `nil` to govern nothing.
    ///
    /// **The ONE seam on this type whose default is null rather than real, and
    /// the direction is the reason.** The listener's default is the real one
    /// because a null listener ships an app with no ingest and nothing to
    /// notice. Here the direction is inverted: a null governance ships an app
    /// that demotes nothing, which is this product's documented default and the
    /// safe answer. A real default would also point every check in this package
    /// at the user's own demotion journal and their own running applications,
    /// and no check may touch a process it does not own.
    ///
    /// The missing wire cannot ship silently.
    /// `theAppComposesTheProcessGovernanceAndRecoversAtLaunchAndOnQuit` reads
    /// `main.swift` for the construction and for the launch recovery.
    private let governance: ProcessGovernance?

    /// Counts the tokens the agents report. `nil` counts none, which is what
    /// every test gets that is not about tokens: the real one opens a socket and
    /// reads the user's own counts.
    let tokens: TokenTap?
    /// Offers to quit apps the user listed. `nil` offers nothing, which is what
    /// every test gets that is not about it: the real one reads the apps that run
    /// on this Mac.
    let room: MakeRoom?
    /// What agents asked for. `LeaseBook` has the rules.
    private var requests = LeaseBook()
    private let processes: any ProcessInspecting
    private let machine: any MachineReading
    private let bootSession: @Sendable () -> String?

    /// Whether coffee-bar comes back after a reboot (issue #48).
    ///
    /// **The default is the REAL installer, like the listener's and unlike
    /// `governance`'s, and the direction is the reason.** A null default here
    /// ships a switch that moves and installs nothing — the user ticks it, the
    /// preference is recorded, and the cup vanishes at the next reboot exactly
    /// as it did before, with every check in this package green. That is the
    /// honesty failure design §6 exists to prevent, so the wire cannot be the
    /// thing that is missing.
    ///
    /// A real default is safe here in a way it is not for `governance`, because
    /// the installer refuses to touch the disk unless
    /// `SettingsKey.launchAtLogin` already reads `true`. A check that took the
    /// default would read the suite runner's own preferences, so every check in
    /// this package injects one anyway — but the worst a slip could do is
    /// nothing at all.
    private let loginItem: any LoginItemInstalling

    /// True once `startMonitoring` has started the listener successfully.
    ///
    /// The listener starts AT MOST ONCE per model. A second `start()` on the
    /// real listener throws `IngestError.alreadyServing` — it refuses a path it
    /// already answers on — so a repeat `startMonitoring` would otherwise leave
    /// the app with no ingest and an error nobody sees. Set only on success, so
    /// a refused socket can still be retried.
    @ObservationIgnored private var listenerStarted = false
    /// Whether the socket ever answered. One that never did belongs to another copy.
    @ObservationIgnored private var listenerHasServed = false
    /// Until when a started socket may be not open yet. macOS binds it later.
    @ObservationIgnored private var listenerDeadline: TimeInterval = 0

    /// Every agent session ingest is tracking right now.
    ///
    /// Internal, not `public`, for the reason `desired` is: the test target
    /// reaches it through `@testable import CoffeeBarUI`, and no production
    /// code outside this module reads it.
    private(set) var sessions: [AgentSession] = []

    /// The sessions blocked on the human, longest wait first.
    ///
    /// Recomputed in `refresh()` from `sessions`, never accumulated. A list
    /// built once when an event arrives would keep a crashed agent under
    /// "waiting on you" for the life of the process, because the stale timeout
    /// runs on the ticker and nothing else would ever revisit the row.
    public private(set) var attention: [AgentSession] = []

    /// Every open session once: who waits, who works, whose turn is over.
    private(set) var sessionRows: [SessionRow] = []
    /// The same for the eye.
    private(set) var panelSessions: [PanelSession] = []

    func count(of group: SessionRow.Group) -> Int { sessionRows.count { $0.group == group } }

    /// The sessions that hold the machine awake now, and why.
    ///
    /// The array `HoldController.evaluate` was handed, so the panel cannot
    /// disagree with the decision (design §14).
    private(set) var holds: [SessionHold] = []

    /// The sessions in `holds` that are at work. One at a permission prompt holds
    /// too, and the panel lists it under what waits on the user.
    ///
    /// `workingSummary` below is what the panel renders.
    var working: [AgentSession] {
        holds.filter { $0.reason != .permissionPrompt }.map(\.session)
    }

    /// The repeating refresh installed by `startMonitoring`.
    ///
    /// Internal `private(set)` for the same reason `desired` is: the one thing
    /// worth asserting about this timer is that it is not still live after the
    /// model goes away, and a test cannot see that through a `private` handle.
    /// No production code outside this type reads it, so nothing here is
    /// `public`.
    @ObservationIgnored private(set) var timer: Timer?

    /// Whether an assertion is held right now. Reflects what actually happened,
    /// not what was asked for.
    public private(set) var isServing = false

    /// The newest power sample, for the panel's battery line.
    public private(set) var reading: PowerReading

    /// Why the hold is not running, when that reason is still true of the
    /// newest reading. `nil` otherwise — see `refresh()`.
    public private(set) var suppression: HoldSuppression?

    /// How a cancelled On click ended and where it left the control, when that
    /// cancel is still true of the newest reading. `nil` otherwise.
    ///
    /// Filtered ONCE in `refresh()`, against the same `suppression` above, so
    /// the claim has exactly the lifetime of the sentence that explains it. The
    /// two can never appear apart.
    ///
    /// Internal, not `public`, for the reason `desired` is: `suppressionAdvisory`
    /// is what the panel reads, and the test target reaches this through
    /// `@testable import CoffeeBarUI`. Design §5.4 asserts the reason on the
    /// enum, so this stays a `ServeCancellation` and not a rendered string.
    private(set) var cancelledServe: ServeCancellation?

    /// The state `refresh()` last reconciled to, or `nil` before the first
    /// `refresh()`.
    ///
    /// Exposed for the same reason `DesiredPowerState.displaySleepAssertion`
    /// exists at all: the "never hold the display awake" invariant is asserted
    /// on the decision object, so a change that starts asking for a display
    /// assertion has to set that field and goes red immediately.
    ///
    /// Internal, not `public`. No production code reads it — the test target
    /// gets at it through `@testable import CoffeeBarUI`, so widening the
    /// module's public surface for a test would buy nothing.
    private(set) var desired: DesiredPowerState?

    /// Whether the user's Claude Code hooks still point at our socket.
    ///
    /// `.unreadable` until the first `refresh()`, which is what "not read yet"
    /// looks like here. Nothing renders it before then: `PanelView.onAppear`
    /// calls `refresh()`, and the menu-bar label reads `isServing` only.
    ///
    /// **This is a statement about the settings FILE, not about ingest.** PE
    /// finding B2 measured a second app instance stealing the socket path,
    /// which kills ingest and leaves the settings file exactly as it was — so
    /// this stays `.wired` while no event can arrive. Whatever renders it must
    /// never claim events are flowing. `hookAdvisory` below renders NOTHING for
    /// `.wired`, which is the strongest form of that: a panel that says nothing
    /// cannot say something untrue.
    ///
    /// `ingestListening` is the OTHER half of that gap, and the two are kept
    /// apart deliberately. This one sees the user's settings and cannot see
    /// this process; that one sees this process and cannot see the settings.
    /// Merged into one claim, a wired settings file would hide a dead socket.
    ///
    /// DERIVED from `hookHealths`, never stored beside it. A second stored
    /// property fed by a second read would agree with the collection until it
    /// did not, the panel would render one while every existing check drove the
    /// other, and nothing could see the disagreement —
    /// `theClaudeCodeHealthTheModelPublishesIsTheOneInTheCollection` refuses it.
    ///
    /// `.unreadable` covers both "not read yet" and "no such file". Neither is
    /// evidence that the entries are gone, which is exactly what `.unreadable`
    /// means everywhere else in this type.
    public var hookHealth: HookHealthStatus {
        hookHealths[.claudeCode] ?? .unreadable
    }

    /// Every agent tool this machine has EVIDENCE for, with what that tool's
    /// hook file says about coffee-bar's entries.
    ///
    /// A tool is in this map when the user named it or when its hook file is on
    /// disk. It is absent when neither is true, and that is the claim the panel
    /// needs: nothing says the user runs it, so a Claude-Code-only user is never
    /// told to wire Cursor.
    ///
    /// **The user's choice does NOT narrow this map — it narrows `hookAdvisory`
    /// (issue #51).** Everything read is kept, so switching a tool back on says
    /// something immediately instead of waiting for the next read, and an
    /// unselected tool's evidence stays visible to a check.
    ///
    /// Empty until the first `refresh()`. Nothing renders it before then —
    /// `PanelView.onAppear` calls `refresh()`, and the menu-bar label reads
    /// `isServing` only.
    public private(set) var hookHealths: [AgentTool: HookHealthStatus] = [:]

    /// The agent tools the user chose in Preferences, or `nil` when they have
    /// never chosen (issue #51).
    ///
    /// **`nil` is a THIRD state and not a synonym for empty.** `[]` is a user
    /// who switched every tool off and asked for silence; `nil` is a user who
    /// has not been asked. They lead to opposite behaviour, and
    /// `SettingsKey.agentTools` carries the rest of that argument.
    ///
    /// Read ONCE in `init`, like the three settings below it and for the same
    /// reason: this app is the only writer, and re-reading the store on every
    /// 30-second `refresh()` would let an external edit move the user's control
    /// under them.
    public private(set) var selectedAgentTools: Set<AgentTool>?

    /// Which tools coffee-bar assumes when the user has never chosen.
    ///
    /// **`.claudeCode` and nothing else, and this constant IS the unset
    /// decision** — the hard-coded exemption that used to sit in
    /// `HookHealthReader.status(for:)`, restated in one named place the user can
    /// now override. It is what makes an unset key reproduce the behaviour that
    /// shipped before issue #51 exactly: Claude Code is spoken about with or
    /// without a file, every other tool only with one.
    ///
    /// Why Claude Code and not all three: an absent file means different things
    /// for different cohorts. Claude Code is the primary integration and the
    /// first-run path, and the README tells the reader coffee-bar does nothing
    /// until those hooks exist. Codex and Cursor are opt-in, and assuming them
    /// would hand every user two lines about files they do not have — the noise
    /// issue #10c removed.
    ///
    /// It is used for ONE thing: deciding which hook files are read even when
    /// they are not there. What is SAID is `advises(_:)` below.
    public static let assumedAgentTools: Set<AgentTool> = [.claudeCode]

    /// Whether coffee-bar speaks about `tool`.
    ///
    /// The window's checkbox and the panel's advisory are the same question, so
    /// they read the same answer. A window that showed one thing while the panel
    /// did another would be a settings screen the user cannot trust.
    ///
    /// **The unset branch is the second half of the issue #51 default**, and it
    /// is today's inference unchanged: coffee-bar speaks about a tool it found
    /// evidence for. `hookHealths` already holds exactly that — the tools whose
    /// file is on disk, plus `assumedAgentTools` — so an unset key narrows
    /// nothing and every existing user reads what they read yesterday.
    ///
    /// LIMIT, stated rather than hidden: before the first `refresh()` an unset
    /// model has no evidence and answers `false` for everything. Nothing renders
    /// this before then, for the reason `hookHealths` gives.
    public func advises(_ tool: AgentTool) -> Bool {
        if let chosen = selectedAgentTools { return chosen.contains(tool) }
        return hookHealths[tool] != nil
    }

    /// The tools an event came from, since the app started or since their set-up
    /// changed.
    private var heard: Set<AgentTool> = []
    /// How each tool was connected when its files could last be read.
    private var setUps: [AgentTool: AgentSetUp] = [:]
    /// The tools whose file is there and cannot be read now.
    private var broken: Set<AgentTool> = []
    /// The tools whose set-up changed while the app ran. A session that was open then
    /// goes on with the hooks it started with, so only one that starts later shows
    /// that the new ones work.
    private var needNewSession: Set<AgentTool> = []

    func setUp(of tool: AgentTool) -> AgentSetUp {
        var setUp = setUps[tool] ?? AgentSetUp()
        setUp.isBroken = broken.contains(tool)
        return setUp
    }

    /// Whether anything came from it since the app started, or since its set-up changed.
    func isHeard(_ tool: AgentTool) -> Bool { heard.contains(tool) }

    /// Reads how each tool is connected, and forgets what came through a set-up that
    /// is gone.
    private func readSetUps() {
        let read = health.setUps()
        // Somebody may be half way through writing such a file, so the last answer
        // stays, and nothing is forgotten.
        let unreadable = Set(read.filter(\.value.isBroken).keys)
        if unreadable != broken { broken = unreadable }
        for (tool, found) in read where !found.isBroken && found != setUps[tool] {
            guard setUps.updateValue(found, forKey: tool) != nil else { continue }
            heard.remove(tool)
            needNewSession.insert(tool)
            tokens?.forget(tool)
        }
        tokens?.readSettings(reporters: Set(setUps.filter(\.value.reportsTokens).keys))
    }

    /// What "Your agents" shows, for an app whose programs are in `folder`.
    func agentRows(folder: String?, home: String, now: Date = Date(),
                   zone: TimeZone = .autoupdatingCurrent) -> [AgentRow] {
        let path = folder.flatMap(ControlSnippet.lastingPath(ofCommandIn:))
        return AgentTool.hookTools.map { tool in
            return AgentRow(tool, AgentState(
                setUp: setUp(of: tool), isHeard: isHeard(tool),
                count: tokens?.state(of: tool, now: now, zone: zone) ?? .unknown,
                hasCounts: tokens?.hasCounts(of: tool) ?? false,
                command: path.flatMap { ControlSnippet.pluginLine(for: tool, command: $0, home: home) }))
        }
    }

    /// Records that the user does or does not run `tool`.
    ///
    /// **It freezes the whole answer, not the one tool it was handed.** Until
    /// the first call there is no stored selection at all, only an inference, so
    /// writing `[tool]` here would silently discard every other tool the user
    /// runs — switch Codex off and Claude Code goes with it. Building the set
    /// from `advises(_:)` writes down what the window was showing and then
    /// applies the one edit.
    ///
    /// The setter WRITES BEFORE it reconciles, like the three settings below: a
    /// crash between the two would lose a choice the user has already seen take
    /// effect. It reconciles at all because a user switching a tool off is
    /// asking for that advisory to go NOW, not at the next 30-second tick.
    public func setAdvises(_ advises: Bool, for tool: AgentTool) {
        var chosen = Set(AgentTool.hookTools.filter { self.advises($0) })
        if advises { chosen.insert(tool) } else { chosen.remove(tool) }
        selectedAgentTools = chosen
        settings.setSelectedAgentTools(chosen)
        refresh()
    }

    /// What the tool selection is FOR, in one sentence above the rows.
    ///
    /// Here rather than in the window, for the reason `quietOthersLabel` is:
    /// design §5.4 rules out asserting on rendered AppKit text, so a sentence
    /// written in the view is a sentence no check reads.
    ///
    /// **It names no tool.** `AgentTool.allCases` is the one place that list
    /// lives, and a caption spelling it out would still say three when a fourth
    /// arrived, with nothing able to see it.
    ///
    /// It promises no installation either. Design §6 is print-never-touch for
    /// every one of these files, and the rows below offer a Copy button for
    /// exactly that reason.
    /// `theSelectionLabelNamesNoToolAndPromisesNoWriting` holds both halves.
    static let agentToolsLabel = "coffee-bar reports hook health for the tools selected here."

    /// What the root helper on this Mac is, relative to the one this build
    /// ships, or `nil` before anything has been read.
    ///
    /// **`nil` and not `.unverifiable`, and the two are different claims.**
    /// `.unverifiable` means the app looked and could not tell, which is a
    /// sentence the user is entitled to; `nil` means nothing has been asked yet.
    /// Defaulting to `.unverifiable` would put "coffee-bar cannot read its own
    /// copy" on the panel before a single read had happened — a fault reported
    /// with no evidence behind it, which is the failure this release exists to
    /// remove pointing the other way. `hookHealths` is empty until the first
    /// `refresh()` for the same reason.
    ///
    /// Nothing renders it before then: `PanelView.onAppear` calls `refresh()`,
    /// and the menu-bar label reads `isServing` only.
    public private(set) var helperState: PrivilegedHelperState?

    /// Whether macOS is running the helper THIS build registers (issue #71c).
    ///
    /// **A plain `Bool` where `helperState` above is an optional, and the two
    /// are not inconsistent.** That property carries a verdict the user is shown
    /// verbatim, so "not asked yet" had to be distinguishable from "looked and
    /// could not tell". This one is shown nowhere and only ever SUPPRESSES a
    /// sentence, so the unmeasured value has to be the one that suppresses
    /// nothing — and `false` is that value. It is written on the same line group
    /// of `refresh()` as `helperState`, so there is no moment at which one has
    /// been measured and the other has not.
    ///
    /// Re-read on every `refresh()` rather than once in `init`, for the reason
    /// `helperState` is: the user's whole recovery path is a click in the
    /// Preferences window, and a registration remembered from launch would keep
    /// the advisory on screen until coffee-bar was relaunched.
    /// `armingThroughTheHelperClearsTheStaleAdvisoryOnTheNextRefresh` holds it.
    public private(set) var registeredHelperIsActive = false

    /// Whether this process is serving the ingest socket RIGHT NOW.
    ///
    /// Read off the listener on every `refresh()`, never remembered from the
    /// one `start()` call. A `start()` that returns without throwing has
    /// created an `NWListener`, not proved a bind: the bind lands
    /// asynchronously and can still fail, and `stop()` clears it again. A
    /// cached "started successfully" would be the same false claim in a new
    /// place.
    ///
    /// `false` until the first `refresh()`, which is what "not asked yet" looks
    /// like here — and it is the safe direction: the panel says the socket is
    /// not serving until something proves it is.
    public private(set) var ingestListening = false

    /// Why the socket was refused, when `startMonitoring` was told.
    ///
    /// Only `start()` reports a reason, so this is `nil` for a bind that
    /// reaches no `.ready` state on its own. `ingestAdvisory` therefore has to
    /// stand up without it.
    private var listenerRefusal: String?

    /// The one line the panel shows about that health, or `nil` for no line.
    ///
    /// Derived, not stored, so it cannot disagree with what was read. It reads
    /// `hookHealths` — the COLLECTION, not the `hookHealth` convenience above —
    /// so `@Observable` tracks it and the panel updates on the same 30-second
    /// refresh with no second timer.
    ///
    /// Naming the source exactly matters here. `hookHealth` carries a
    /// `?? .unreadable` fallback for the state before the first `refresh()`, and
    /// that fallback must never reach the panel as advice: it would print
    /// "cannot read" over a file nobody has tried to read yet. Reading the
    /// collection means an untouched model yields an EMPTY advisory rather than
    /// a false one. An earlier version of this comment claimed the property was
    /// derived from `hookHealth`, which was wrong once the collection landed.
    ///
    /// **`.wired` says nothing, and that is the honest answer rather than a
    /// terse one.** This check reads the settings FILE. It cannot see whether a
    /// single event has ever arrived — PE finding B2 measured a second app
    /// instance stealing the socket, which kills ingest and leaves the file
    /// untouched — so any line claiming ingest works would be a claim with no
    /// evidence behind it. A panel that announces its own health every time it
    /// opens is also noise the user learns to skip past.
    ///
    /// The two failing states are worded apart on purpose. `.missing` is
    /// evidence the entries are gone, so it names them and names the file.
    /// `.unreadable` is NOT that evidence — it is a file this app could not
    /// parse — so it must never tell the user to add entries that may already
    /// be there. That is how a shared settings file gets clobbered, which is
    /// the pattern design §6 exists to avoid.
    ///
    /// `HookHealth.status(of:for:)` never returns `.missing([])`: it reports
    /// `.wired` when nothing is missing. So no list below is ever empty.
    ///
    /// **One line per tool the user runs, in `AgentTool.allCases` order.** A
    /// property that returned only the first finding would drop two-thirds of
    /// the advice for a user who runs all three, and `PanelView` renders this
    /// verbatim so no check could see it happen. The order is fixed because a
    /// dictionary has none, and an order that reshuffled between refreshes would
    /// rewrite the panel every 30 seconds under a user trying to read it.
    ///
    /// **`advises(_:)` is what narrows it, and that is issue #51.** coffee-bar
    /// used to speak about every tool it found a file for, which handed a user
    /// advice about tools they do not run and cannot act on. The narrowing is
    /// applied HERE, to what is said, rather than to `hookHealths` — the
    /// evidence is worth keeping, and a user who switches a tool back on gets an
    /// answer without waiting for the next read.
    public var hookAdvisory: String? {
        let lines = AgentTool.hookTools.compactMap { tool -> String? in
            guard advises(tool) else { return nil }
            return hookHealths[tool].flatMap { Self.advisory(for: tool, status: $0) }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n\n")
    }

    /// What the window says beside the snippet about the one entry that is not
    /// for every Claude Code, or `nil` once the entry is there.
    ///
    /// Advice and never a fault: see `HookHealth.advisedEvents(for:)`.
    var interruptAdvice: String? {
        guard hasAdvisorySnapshot, advises(.claudeCode), !interruptsReported.contains(.claudeCode)
        else { return nil }
        let withIt = Int(policy.callTimeout / 3600)
        let without = Int(policy.unwatchedCallTimeout / 3600)
        return """
            The Claude Code snippet includes Interrupt, which needs Claude Code \
            \(HookHealth.interruptNeedsVersion) or later. On an older version, leave that \
            entry out. With it, a tool call that stays silent holds this Mac for up to \
            \(withIt) hours. Without it, \(without) hour, because coffee-bar cannot see that \
            you stopped the call. If the entry is in a project's own settings file, \
            coffee-bar does not see it there, and \(without) hour applies.
            """
    }

    /// The line for ONE tool, or `nil` when that tool has nothing to report.
    ///
    /// It names the file it read, and it names that tool's OWN file: a Cursor
    /// user is sent to `~/.cursor/hooks.json`, never to `~/.claude/settings.json`.
    /// The path is the tool's canonical location rather than the URL the reader
    /// was handed, because that is the file every shipping configuration reads —
    /// an injected fixture path would name a file inside this repository.
    static func advisory(for tool: AgentTool, status: HookHealthStatus) -> String? {
        guard let path = HookHealth.settingsPath(for: tool) else { return nil }
        let file = "~/" + path

        switch status {
        case .wired:
            return nil
        case .missing(let events):
            // Names the FILE, and claims nothing about events arriving.
            let opening = "No coffee-bar hooks for \(events.joined(separator: ", ")) in \(file)."
            // The merge sentence is CLAUDE CODE ONLY, and that is a measurement
            // rather than a preference. Claude Code merges hooks from
            // ~/.claude/settings.json, a project's .claude/settings.json and
            // settings.local.json; this reader sees only the first. Measured
            // while writing this: the hooks actually capturing events on the
            // maintainer's machine were in the PROJECT file, so "Not receiving …"
            // was false there while 311 events had flowed — and it sent the user
            // to hand-edit the one file this design deliberately never writes.
            //
            // NOTHING equivalent was measured for Codex or for Cursor, so
            // repeating the sentence for them would invent a claim, in the one
            // place this product promises to tell the truth.
            // `onlyTheClaudeCodeLineMentionsAProjectSettingsFile` holds both
            // halves.
            guard tool == .claudeCode else { return opening }
            return opening + " If yours are in a project's .claude/settings.json, "
                 + "ingest may still be working."
        case .unreadable:
            return "Cannot read \(file), so coffee-bar cannot confirm its "
                 + "hooks are installed. Agent sessions may not arrive."
        case .strandedPlugin:
            return "The \(TokenText.name(of: tool)) plugin does not find coffee-bar, so no session arrives. "
                 + "Move CoffeeBar.app to Applications."
        }
    }

    /// The one line the panel shows about this process's own ingest socket, or
    /// `nil` for no line.
    ///
    /// A SEPARATE line from `hookAdvisory`, never merged with it. The two
    /// answer different questions from different evidence, and one combined
    /// "ingest is fine" would be a claim neither check can support: a wired
    /// settings file says nothing about whether this process holds the socket,
    /// which is PE finding B2 exactly.
    ///
    /// Silent while the socket is serving, for the reason `hookAdvisory` is
    /// silent on `.wired`: a panel that announces its own health every time it
    /// opens is noise the user learns to skip past, and then skips the line
    /// that mattered.
    ///
    /// It names the cause only when `start()` gave one. A bind that fails after
    /// `start()` returned reports no reason at all, so the first sentence has
    /// to stand on its own — and it does: it states what is not happening, and
    /// claims nothing about why.
    public var ingestAdvisory: String? {
        guard !ingestListening else { return nil }
        let opening = "coffee-bar is not listening for agent events, "
                    + "so no agent session can reach it."
        guard let refusal = listenerRefusal else { return opening }
        return "\(opening) \(refusal)"
    }

    /// The probe's product name, spelled once.
    ///
    /// `Package.swift` declares it and `scripts/build-app.sh` copies it into the
    /// bundle; `theLidClosedCommandNamesARealExecutableProduct` holds this
    /// against the manifest, so a rename that misses this line goes red.
    nonisolated public static let probeProductName = "coffee-bar-probe"

    /// Where a disk-image install puts the probe.
    ///
    /// **For DOCUMENTS, and for nothing that can ask a running process.** A page
    /// has to print one path, and this is the one a reader who downloaded the
    /// DMG will have. Anything with a `Bundle` in hand uses
    /// `probePath(besideExecutable:)` instead and gets the truth for that
    /// machine.
    ///
    /// The `CoffeeBar.app` spelling is `APP_NAME` in `scripts/build-app.sh`, and
    /// `theBundleTheScriptAssemblesCarriesTheProbe` pins the two together rather
    /// than trusting this line.
    nonisolated public static let documentedProbePath =
        "/Applications/CoffeeBar.app/Contents/MacOS/\(probeProductName)"

    /// The probe that sits beside `executable`.
    ///
    /// **Derived, because a literal is correct for one install out of four.**
    /// `scripts/build-app.sh` puts both binaries in the same `Contents/MacOS`,
    /// so the probe is always the app's own neighbour — and that holds wherever
    /// the app ended up. A hardcoded `/Applications` path is right for the disk
    /// image and wrong for a Homebrew prefix (`docs/QUICKSTART.md` states that
    /// Homebrew formulae do not write to `/Applications`), wrong for a
    /// `swift build` tree, and wrong for a copy dragged to the Desktop. Each of
    /// those users would be handed a path their shell cannot find.
    ///
    /// **PURE, and it touches no filesystem.** It composes a path and does not
    /// ask whether anything is there. A check that stat'd the disk would assert
    /// a different thing on every machine, and this is the seam a test has to be
    /// able to drive with a location that is not this one —
    /// `theProbePathIsDerivedFromTheBundleAndNotAHardcodedLiteral` drives four.
    ///
    /// The caller supplies the URL, mirroring
    /// `PanelView.versionLine(from: Bundle.main.infoDictionary)`: the view reads
    /// `Bundle.main`, the model stays pure. Reading `Bundle.main` in here would
    /// resolve to the TEST RUNNER under `swift test`, which is neither this app
    /// nor an error anything could detect.
    ///
    /// `nil` — which `Bundle.main.executableURL` is documented to allow — falls
    /// back to `documentedProbePath`. An app that cannot locate itself still has
    /// to print a command, and the disk-image location is the likeliest true
    /// answer at that point.
    nonisolated public static func probePath(besideExecutable executable: URL?) -> String {
        guard let executable else { return documentedProbePath }
        return executable
            .deletingLastPathComponent()
            .appendingPathComponent(probeProductName)
            .path
    }

    /// Where the probe has to be before root will run it.
    ///
    /// **The only kind of place `arm` can succeed from, and this is measured.**
    /// `arm` reaches `LaunchDaemonInstaller.install()`, which puts its own
    /// program path through `PathSecurity.validate` before it writes anything:
    /// every component must be root-owned and neither group- nor
    /// other-writable, because launchd execs that file as uid 0 with
    /// `RunAtLoad` and `KeepAlive`. Measured on macOS 26.5.2, `/`, `/Library`
    /// and `/Library/PrivilegedHelperTools` are all `drwxr-xr-x root:wheel`, so
    /// the chain passes.
    ///
    /// **`/Applications` measurably cannot, which is issue #75.** Apple ships
    /// it `drwxrwxr-x root:admin`, so `PathSecurity` refuses it and everything
    /// below it. NO app installed there can arm in place, and the window used
    /// to print that command anyway:
    ///
    ///     $ sudo /Applications/CoffeeBar.app/Contents/MacOS/coffee-bar-probe arm
    ///     coffee-bar-probe: could not arm: programPathInsecure(...)
    ///       /Applications                groupOrOtherWritable: true
    ///       /Applications/CoffeeBar.app  notOwnedByRoot: true
    ///
    /// The refusal is correct and is not the bug: a root LaunchDaemon pointed
    /// at a binary every member of `admin` can rewrite is root persistence
    /// handed to whoever gets there first. What was wrong is what the app told
    /// the user to type.
    ///
    /// **A LITERAL, unlike `probePath(besideExecutable:)`, and the contrast is
    /// the point.** Where the probe SHIPS depends on the install and has to be
    /// derived. Where it is ARMED cannot depend on the install at all, and it
    /// is the same directory on every Mac.
    /// `theArmedProbeIsNeverTheCopyInsideTheAppBundle` drives four installs and
    /// requires one answer.
    ///
    /// `/Library/PrivilegedHelperTools` is where macOS puts binaries a root
    /// process is meant to exec. coffee-bar installs nothing there itself — it
    /// never elevates its own privilege, so the user runs the copy in their own
    /// shell — but the directory's ownership is what this needs, and the
    /// convention is what makes the path recognisable to anyone auditing their
    /// own machine.
    nonisolated public static let privilegedProbePath =
        "/Library/PrivilegedHelperTools/\(probeProductName)"

    /// The command that copies the probe from `path` to where root can run it.
    ///
    /// **The step issue #75 was missing.** Without it the arm command names a
    /// binary that is not on the machine; with the old arm command in its place
    /// it names one root refuses to exec. The two are one procedure and neither
    /// half works alone.
    ///
    /// The path is a PARAMETER, and this is the one command here that still
    /// takes one: the SOURCE is wherever this copy of the app lives, which is
    /// what `probePath(besideExecutable:)` answers, and it differs for a disk
    /// image, a Homebrew prefix, a build tree and a copy on the Desktop. The
    /// DESTINATION is fixed for all four.
    ///
    /// `install(1)` rather than `cp`: it sets owner, group and mode in the same
    /// call that writes the file, so the copy is never briefly present at the
    /// wrong ownership. `-o root -g wheel -m 755` is what makes the leaf pass
    /// `PathSecurity` — a copy left owned by the user fails the same check
    /// `/Applications` fails, and the user would have followed the instructions
    /// and still met a refusal.
    nonisolated public static func lidClosedInstallCommand(probeAt path: String) -> String {
        "sudo install -o root -g wheel -m 755 "
        + "\(shellQuoted(path)) \(shellQuoted(privilegedProbePath))"
    }

    /// The sentence shown when the installed root helper is not this build's.
    ///
    /// **A SEPARATE surface from `lidClosedSummary`, and that is the design.**
    /// That summary is bounded to two sentences by
    /// `theLidClosedSummaryIsTheShortVersionAndNotTheMovedParagraph`, and the
    /// obvious implementation — one more clause — would break it. This is also
    /// a different KIND of statement: the summary explains a feature, this
    /// reports a fault on the machine in front of the user.
    ///
    /// `nil` for `.current` and `.notInstalled`. Up to date needs no sentence,
    /// and "never installed" is what the install advisory already says; two
    /// sentences about one situation read as two faults.
    ///
    /// `.unverifiable` DOES speak. The app could not read its own bundled
    /// probe, so the check did not run, and saying nothing there is
    /// indistinguishable from saying it is fine.
    nonisolated public static func staleHelperAdvisory(
        state: PrivilegedHelperState, probeAt path: String,
        availability: HelperAvailability = .unavailable) -> String? {
        switch state {
        case .current, .notInstalled:
            return nil
        case .stale:
            if availability == .registrable {
                return "The installed probe is from an older build. Use Arm lid-closed mode "
                    + "and approve coffee-bar in System Settings if asked."
            }
            return "The probe at \(privilegedProbePath) is not the one in this "
                + "build, so lid-closed mode is running an older root binary. "
                + "Replace it with \(lidClosedInstallCommand(probeAt: path)) "
                + "and arm it again."
        case .unverifiable:
            return "coffee-bar cannot read its own copy of "
                + "\(probeProductName), so it cannot tell whether the probe at "
                + "\(privilegedProbePath) is current. Reinstall the app."
        }
    }

    /// The detailed line the Preferences window shows about the root helper,
    /// or `nil` for no line.
    ///
    /// **Derived, not stored, so it cannot disagree with what was read.** It
    /// reads `helperState`, which `refresh()` sets, exactly as `hookAdvisory`
    /// reads `hookHealths`. A second stored sentence fed by a second read would
    /// agree with the state until it did not, and the views render this verbatim
    /// so nothing could see the disagreement.
    ///
    /// **`nil` before the first `refresh()`**, because `helperState` is. An
    /// untouched model yields no line rather than a false one — see that
    /// property.
    ///
    /// **`path` is a PARAMETER and `Bundle.main` is not read here.** Where this
    /// build's probe sits depends on where the app was installed, and only the
    /// running bundle knows; reading `Bundle.main` in this type would resolve to
    /// the TEST RUNNER under `swift test`, which is neither this app nor an
    /// error anything could detect. The views supply it through
    /// `probePath(besideExecutable:)`, the same split
    /// `lidClosedSummary(probeAt:)` and `versionLine(from:)` already use.
    ///
    /// It shares a base name with the static above and that is deliberate: one
    /// composes the sentence from a state, the other reports the state THIS
    /// model measured. The argument labels differ, so no call site is ambiguous,
    /// and `LidClosedPanel_test.swift` pins the static by name.
    /// **Silent while the registered helper is the one running lid-closed mode
    /// (issue #71c), and that gate is HERE rather than in the static above.**
    /// The static composes a sentence from a state and stays a pure function of
    /// the two things it is given; this is where the model reports what it
    /// measured, and the registration is one of the things it measured. Measured
    /// on 2026-08-17: a signed build whose helper had just granted the hold over
    /// XPC was told lid-closed mode was running an older root binary, and to
    /// `install(1)` over it — both false, and following the advice puts back the
    /// manual root binary issue #71 exists to delete. The legacy file at
    /// `privilegedProbePath` really was present and really was a different
    /// build, which is all `PrivilegedHelper.state` can see; it plays no part in
    /// a hold the registered helper is holding.
    ///
    /// **The whole advisory and not the `.stale` case alone.** `.unverifiable`
    /// speaks about the same file, and on a Mac the registered helper is running
    /// "reinstall the app" is advice about a file that is not in play. Silencing
    /// one and not the other trades one wrong paragraph for another.
    ///
    /// Registrable builds can arm through the button even before registration.
    public func staleHelperAdvisory(
        probeAt path: String, availability: HelperAvailability = .unavailable) -> String? {
        guard !registeredHelperIsActive else { return nil }
        return helperState.flatMap {
            Self.staleHelperAdvisory(state: $0, probeAt: path, availability: availability)
        }
    }

    /// A short fault for the panel. The page about the lid has the steps.
    nonisolated public static func staleHelperPanelAdvisory(state: PrivilegedHelperState) -> String? {
        switch state {
        case .current, .notInstalled: return nil
        case .stale: return "The installed probe is out of date."
        case .unverifiable: return "The installed probe cannot be verified."
        }
    }

    public var staleHelperPanelAdvisory: String? {
        guard !registeredHelperIsActive else { return nil }
        return helperState.flatMap { Self.staleHelperPanelAdvisory(state: $0) }
    }

    /// `path` as exactly ONE operand of a shell command line.
    ///
    /// **Every command on this surface is printed to be pasted into a ROOT
    /// shell**, so where the word boundaries fall is not cosmetic. The source
    /// path is composed from `Bundle.main.executableURL` — the user never chose
    /// it with a shell in mind, and `~/My Apps`, a `Coffee Bar.app` rename and
    /// any home directory with a space in it each put a space in the middle of
    /// a line that runs as uid 0. Interpolated bare, that line hands
    /// `install(1)` four operands, which makes it read the last as a
    /// destination DIRECTORY:
    ///
    ///     install: /Library/PrivilegedHelperTools/coffee-bar-probe: Not a directory
    ///
    /// The user is told their own destination is wrong about a file they were
    /// told to create. An apostrophe in the path is worse — the shell refuses
    /// the whole line — and a `$(…)` or a backtick is worse again, because that
    /// substitution RUNS, as root, measured: `$(id -u)` in a fixture path
    /// expanded to `502` before this existed.
    ///
    /// POSIX single quotes, because between them every byte is literal: no
    /// expansion, no escape sequence, no globbing. The single quote is the one
    /// character that cannot appear inside them, so it is closed, escaped and
    /// reopened as `'\''` — what `shlex.quote` produces, and what `install`
    /// then receives as one apostrophe.
    ///
    /// **Left alone when nothing needs quoting**, deliberately rather than as a
    /// shortcut. This window's whole premise is that a user READS the command
    /// before running it as root, and quotes around a path that does not need
    /// them invite the reader to wonder what is being hidden. The bare-word set
    /// is `shlex.quote`'s: alphanumerics and `_@%+=:,./-`. Everything else is
    /// quoted whether or not this author can say what a shell would do with it,
    /// which is the conservative direction — a path quoted needlessly still
    /// installs, and one that needed it does not.
    ///
    /// `aShellFindsNoSyntaxInTheProbePathHoweverItIsSpelled` holds this against
    /// a real `/bin/sh` rather than against a second implementation of these
    /// rules.
    nonisolated static func shellQuoted(_ path: String) -> String {
        let bareWord = Set(
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-")
        guard !path.isEmpty else { return "''" }
        guard path.contains(where: { !bareWord.contains($0) }) else { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The command that arms lid-closed mode.
    ///
    /// The verb comes from `ProbeVerb.arm` rather than being typed here. A
    /// literal drifts the moment the verb is renamed, and the drift lands on
    /// the user at the worst possible moment: they have already typed `sudo`,
    /// and the binary answers with a usage error.
    ///
    /// **No path parameter since issue #75, and its absence is the fix.** It
    /// had one on the grounds that the path is "the one part of this string
    /// that depends on the machine". That was false. `arm` is refused from
    /// every location the app can be installed to, so the only path this
    /// command can name is `privilegedProbePath` — and a parameter with exactly
    /// one correct argument is how the bundle path came to be passed in the
    /// first place, on a surface where no guard could see it because the model
    /// and the checks read the same value.
    nonisolated public static let lidClosedCommand =
        "sudo \(shellQuoted(privilegedProbePath)) \(ProbeVerb.arm.rawValue)"

    /// The line the Preferences window shows once the button has copied that
    /// command (issue #142).
    ///
    /// Composed on the model side, like every other sentence that window
    /// renders: M1 design §5.4 forbids asserting on rendered AppKit text, so a
    /// string written in the view is a string no check reads.
    ///
    /// **It NAMES what was copied rather than saying "done".** The window looks
    /// identical before and after the press, the pasteboard is not a surface the
    /// user can see from here, and the whole reason this build has a button at
    /// all is that the command was otherwise recoverable only by selecting the
    /// sentence beside it by hand. Printing it back is also the confirmation:
    /// a user who pasted into the wrong window can read what they should have.
    ///
    /// Built ON `lidClosedCommand` and not beside it, for the reason
    /// `lidClosedCommand(holdingFor:)` gives: two spellings of one command line
    /// drift, and this one is quoted for a root shell.
    nonisolated public static func commandCopiedNote(holdingFor seconds: Int) -> String {
        "\(lidClosedCommand(holdingFor: seconds)) is on the clipboard. Paste it into Terminal and "
        + "run it there: coffee-bar never elevates its own privilege."
    }

    /// The same command, carrying the hold the user chose (issue #74).
    ///
    /// **This function IS the channel the setting travels down.** The value a
    /// user picks in Preferences reaches the root daemon by being typed into a
    /// shell as part of this string, and by no other route: coffee-bar never
    /// elevates its own privilege, and a root process reading an unprivileged
    /// user's preference file is a new data flow SECURITY.md declines to create
    /// until it has had its own review. So the window prints, and the user runs.
    ///
    /// Built ON `lidClosedCommand` rather than beside it, so `sudo`, the path
    /// and the verb have one spelling. A second composition here would drift
    /// from the bare command that `site/docs.html` prints and that
    /// `theLidClosedCommandNamesAVerbTheBinaryAcceptsAndItIsArm` reads.
    ///
    /// `ProbeVerb.ttlFlag` and never a literal `--ttl`. `parse()` in
    /// `main.swift` ignores unknown flags by design, so a flag renamed on one
    /// side leaves this printing a command that succeeds, reports success, and
    /// arms the default hold instead of the chosen one — silent in both
    /// directions. `theTTLFlagThePrintedCommandUsesIsTheOneTheBinaryParses`
    /// reads the constant out of both sides.
    ///
    /// **UNCONDITIONAL, even when the hold equals the default.** Omitting the
    /// flag for the default would be shorter and is the wrong trade: the window
    /// shows a number beside a slider and then a command, and a command that
    /// sometimes carries that number and sometimes does not is one the user has
    /// to reason about before pasting. Always stating it also removes the branch
    /// that could state it wrongly.
    ///
    /// The caller passes `holdInForce`, never the raw setting. Bounding lives
    /// there; this composes a string and bounds nothing, which is the same split
    /// `floorReadout` keeps.
    nonisolated public static func lidClosedCommand(holdingFor seconds: Int) -> String {
        "\(lidClosedCommand) \(ProbeVerb.ttlFlag) \(seconds)"
    }

    /// The command that prints what is currently armed.
    ///
    /// `report` is a root verb for a reason worth repeating here: the journal
    /// it prints is a root-owned `0600` file inside a `0700` directory, so an
    /// unprivileged read cannot open it at all.
    ///
    /// **It names the installed copy too, and NOT because `report` would be
    /// refused otherwise.** Read from source rather than run, since this app
    /// cannot sudo: `.report` in `Sources/CoffeeBarProbe/main.swift` builds a
    /// `GuardedJournalReader` and nothing else, and that type validates the
    /// JOURNAL's path. `LaunchDaemonInstaller.validatedProgramPath` is the only
    /// code that judges the program's OWN path, and `install()` is its single
    /// caller — so `arm` alone reaches it. `revert` and `watchdog` reach
    /// `uninstall()`, which validates nothing. `sudo` on the in-bundle probe
    /// would therefore have printed the journal.
    ///
    /// It moves because of what `sudo` means here, not because of what the code
    /// checks. `/Applications` is writable by `admin`, so telling a user to run
    /// the in-bundle binary as root is telling them to run a file another
    /// account can replace — the same primitive `PathSecurity` refuses for
    /// `arm`, reached by a route that happens not to be guarded. The installed
    /// copy is root-owned `0755` under a root-only directory, and by the time
    /// anyone asks what is armed it is already there.
    nonisolated public static let lidClosedReportCommand =
        "sudo \(shellQuoted(privilegedProbePath)) \(ProbeVerb.report.rawValue)"

    /// The short version of lid-closed mode, for the Preferences window.
    ///
    /// **Two sentences, and the brevity is the requirement.** This replaced
    /// `lidClosedAdvisory`, roughly 80 words that the 260pt Serving panel
    /// rendered unconditionally — a man page in a popover, and issue #56. The
    /// panel keeps nothing now: that surface reports what coffee-bar is doing
    /// NOW, and this is neither live state nor a control. The explanation a
    /// reader actually needs — the root requirement, the launchd watchdog, why
    /// arm-state cannot be shown, what the TTL is for — is on `site/docs.html`,
    /// which carried no lid-closed documentation at all until that issue, which
    /// is why the panel's paragraph pointed at nothing.
    ///
    /// `theLidClosedSummaryIsTheShortVersionAndNotTheMovedParagraph` bounds the
    /// sentence count, because the failure this replaced is not "the wrong
    /// window" — it is a paragraph on a control surface, and moving one window
    /// over reproduces it.
    ///
    /// **coffee-bar cannot show whether the mode is armed, and this is measured
    /// rather than assumed.** `FileJournalStore.systemURL` lives in a directory
    /// `GuardedJournalReader` requires to be exactly `0700` and root-owned.
    /// Measured on macOS 26.5.2 as uid 502 against `/var/root`, a root-owned
    /// directory this process has no execute bit on: `stat(2)` on a path inside
    /// it fails EACCES, and so does `open(2)`. The app cannot read the journal,
    /// cannot read its mode, and cannot even learn whether it exists.
    ///
    /// Issue #13 asked for a state display. Widening the journal's modes to
    /// provide one was rejected: those modes are the security property that
    /// makes a root process safe to hand a file, and they outrank a nicer
    /// window. So this states the limit instead of inventing a reading, and
    /// names the command that CAN answer the question. That half is a product
    /// LIMITATION rather than an explanation, which is why it stayed in the
    /// short version while the rest went to the site: cut it and a user who
    /// armed the mode meets no signal anywhere.
    ///
    /// **A STATIC, and always shown.** Every other advisory here is optional
    /// and silent when it has nothing to report — but silence is exactly what
    /// this one cannot afford. There is no signal to condition it on, and a
    /// window that said nothing would read as "lid-closed mode is off", which is
    /// a claim this app has no evidence for. It is also the only route the user
    /// has to a capability with no control anywhere in the product.
    ///
    /// It offers no control, deliberately. coffee-bar never elevates its own
    /// privilege (SECURITY.md, design §6.3), so the user runs the command in
    /// their own shell — the same posture the product takes with hooks, where
    /// it prints the snippet and refuses to write `~/.claude/settings.json`.
    /// `theAppLayerNeverReachesForPrivilegeEscalation` refuses the alternative
    /// structurally.
    /// **A FUNCTION since issue #64**, and the parameter is the whole point. The
    /// probe ships inside the bundle and is not on any `PATH`, so this sentence
    /// has to name an absolute path — and the right one depends on where this
    /// copy of the app is. The window passes
    /// `probePath(besideExecutable: Bundle.main.executableURL)`.
    ///
    /// **The parameter is the install SOURCE since issue #75**, and nothing
    /// else. It used to be the path the user was told to `sudo`, which was a
    /// command no install of this app could run: `arm` validates its own
    /// program path and refuses every location the app can be dragged to. Now
    /// the sentence tells the user to copy that binary somewhere root trusts
    /// and to arm the copy, which is a sequence that was measured to work.
    ///
    /// **STILL TWO SENTENCES, and the install step is a clause rather than a
    /// third.** The brevity above is a requirement and this had to grow inside
    /// it. It cannot be met by dropping the install step: a window that names
    /// `privilegedProbePath` alone points at a file that is not on the machine
    /// yet, which is the same failure as #75 with a different error message.
    /// `theLidClosedSummaryIsTheShortVersionAndNotTheMovedParagraph` bounds the
    /// count, and `site/docs.html` carries the version with the reasoning in it.
    /// **`holdingFor` HAS NO DEFAULT, deliberately, and issue #74 is why.** The
    /// hold is now a setting, and this sentence prints the command that carries
    /// it. A default here would let a caller render the paragraph without ever
    /// deciding which hold it describes — and the failure is silent and exactly
    /// wrong: the window would show a slider reading 12 hours above a sentence
    /// promising 8, printing a command that arms 8. The one production caller,
    /// `PreferencesView`, passes `model.holdInForce`, which is the bounded
    /// value. `WatchdogService`'s `environment` parameter is required for the
    /// same reason and records what the omission cost there.
    nonisolated public static func lidClosedSummary(probeAt path: String,
                                                    holdingFor seconds: Int) -> String {
        "Lid-closed mode needs root, so you install the probe where root can "
        + "trust it with \(lidClosedInstallCommand(probeAt: path)) and arm it "
        + "yourself with \(lidClosedCommand(holdingFor: seconds)), which holds "
        + "for \(holdLabel(for: seconds)). coffee-bar cannot show "
        + "you whether it is armed — the journal belongs to root and this app "
        + "runs as you — so run \(lidClosedReportCommand) to find out."
    }

    /// The same paragraph, or `nil` while the REGISTERED helper is the one
    /// running lid-closed mode (issue #71k).
    ///
    /// **The gate is HERE and not in the static above**, which is the split
    /// `staleHelperAdvisory` already keeps and it is the same argument. That
    /// static composes a sentence from a path and a hold and stays a pure
    /// function of the two things it is handed — `LidClosedPanel_test.swift`
    /// drives it with a fixed install that is never this machine's. This is
    /// where the model answers for what it MEASURED, and the registration is one
    /// of the things it measured.
    ///
    /// **What went wrong, observed on signed 0.3.0-rc2 with the helper
    /// registered.** Two of its three clauses are flatly false there. It tells
    /// the user to `install(1)` the probe by hand, which is the manual path
    /// issue #71 exists to delete, and to arm it themselves, which the button
    /// below the paragraph has already done. Following the first puts the manual
    /// root binary back, so this is work that user must not do rather than work
    /// they merely need not do.
    ///
    /// **The third clause is OVER-BROAD rather than false, and the difference is
    /// worth keeping straight.** `HelperArmOutcome.statusLine` does report what
    /// a click armed ("Lid-closed mode is armed for N, and the display was put
    /// to sleep so you can close the lid. coffee-bar's helper is supervising it
    /// and will put the setting back."), so "coffee-bar cannot
    /// show you whether it is armed" is untrue for a hold that this app armed:
    /// `helperLine` reports it, and `lidHoldLeft` counts its time. It is true for
    /// one that was armed with the command. `LidClosedControl` has no verb that
    /// asks for the status, and this app cannot read the root-owned journal, so
    /// `lidClosedReportCommand` remains the way to ask. The LIMITATION survives;
    /// the blanket phrasing does not.
    ///
    /// The panel shows the mode only while such a hold is on, and explains
    /// nothing (issue #56), so no argument here may rest on what the panel shows.
    ///
    /// **`nil` and not a shortened sentence.** The install and the arming are
    /// the paragraph's spine and both have to go; what is left is a caveat with
    /// no subject. `HelperArmOutcome.statusLine` is what speaks on that surface
    /// instead, and it reports the hold this app actually obtained.
    ///
    /// **Nothing else about it changes**, which is the half that keeps this from
    /// being a deletion. An unsigned build cannot register a helper at all, so the
    /// `sudo` route is the only route there is and every word of the paragraph is
    /// what it was.
    /// `withoutARegisteredHelperTheLidClosedSummaryIsWordForWordWhatItWas` holds
    /// the whole string against a literal.
    ///
    /// A build whose button arms does not show it before the first click either: the
    /// button needs no command, and `HelperAvailability.explanation` says what it does.
    public func lidClosedSummary(probeAt path: String, holdingFor seconds: Int,
                                 availability: HelperAvailability) -> String? {
        guard availability == .unavailable, !registeredHelperIsActive else { return nil }
        return Self.lidClosedSummary(probeAt: path, holdingFor: seconds)
    }

    /// Which holds the two Power controls actually govern (issue #73).
    ///
    /// **The defect is a promise, not a floor.** The battery slider sits in a
    /// window that reads as the product's settings, so it reads as governing
    /// every hold coffee-bar is involved in. The root daemon behind a lid-closed
    /// hold never sees it: `main.swift` builds `WatchdogService` with no
    /// `policy:` argument, that default is `WatchdogPolicy.default`, and its
    /// floor is the compiled-in `BatteryFloor.default`.
    ///
    /// **Two processes can end that hold, so the note names both.** At the
    /// user's floor the app asks its registered helper to end it
    /// (`releaseLidHold()`). That needs the app running and the helper
    /// installed. Without either, only the daemon's own floor is left.
    /// `theCaptionSaysThatTheUsersFloorEndsALidClosedHoldToo` holds the first
    /// half to what the model does.
    ///
    /// **Plumbing the setting through is the other repair and it is refused.**
    /// SECURITY.md defers it in as many words — "a root process reading an
    /// unprivileged user's preferences is a new data flow into a privileged
    /// process, and it deserves its own review before it exists rather than
    /// after" — and #74 re-confirmed the same refusal for the hold length. So
    /// the gap stays and stops being undiscoverable, which is the only half of
    /// it this layer may close.
    ///
    /// **BOTH controls, and #74 is why that is not padding.** The window now
    /// shows "Battery floor" immediately above a slider labelled "Lid-closed
    /// hold". A reader takes those as one group governing one feature, so a
    /// note scoping only the first, under a heading naming the second, reads as
    /// confirming the misreading rather than correcting it. The second sentence
    /// therefore states the route the chosen hold DOES take — a deadline handed
    /// to the daemon, and nothing more — beside the setting that takes no route
    /// at all.
    ///
    /// **It names no MECHANISM, and issue #71k is why.** It used to say that a
    /// lid-closed hold "is armed by the root command below". That was true until
    /// issue #71 put a button under it, and wrong twice over afterwards: on a
    /// signed build the click is what arms the hold, and the paragraph carrying
    /// that command is silent on exactly those machines — so the sentence
    /// pointed "below" at something the reader could not see. This is a STATIC
    /// and must not be made to vary (see below), so the repair is a wording true
    /// in both worlds: what the floor governs, that the daemon reads no
    /// preference of the user's, and that the chosen hold reaches it only as a
    /// deadline. WHICH of the two routes armed it changes none of those.
    /// `theScopeNoteNamesNoMechanismForArmingALidClosedHold` refuses the claim's
    /// return, and measures its premise — that the paragraph below really is
    /// absent — rather than restating it.
    ///
    /// **The number is DERIVED, and that is the whole durability of this.** A
    /// literal `15%` here is correct on the day it is written and becomes a
    /// false claim the moment `BatteryFloor.default` moves, in the one
    /// paragraph whose entire job is to say what the daemon really does.
    /// `WatchdogPolicy.default.batteryFloorPercent` is the value the shipped
    /// probe runs under, reached through the same symbol it reaches it through.
    /// `theScopeNoteNamesTheFloorTheLidClosedDaemonActuallyEnforces` goes red on
    /// a literal that has drifted, and it derives its own expectation by running
    /// `decide` rather than by reading this expression back.
    ///
    /// `ProbeVerb.ttlFlag` and never a literal `--ttl`, for the reason
    /// `lidClosedCommand(holdingFor:)` above gives: a flag renamed on one side
    /// leaves this describing a route the binary no longer offers.
    ///
    /// A STATIC, unlike `floorReadout`, and the isolation is the guarantee. This
    /// sentence describes a process that reads no preference of the user's, so
    /// it must not vary with one — as a static there is no instance for it to
    /// read a setting from, which makes the substitution
    /// `theScopeNoteDescribesTheDaemonWhileTheReadoutDescribesTheUser` refuses
    /// unwritable rather than merely refused.
    ///
    /// Composed here rather than in the window, for the reason every other
    /// sentence in this file is: M1 design §5.4 forbids asserting on rendered
    /// AppKit text, so a paragraph written in `PreferencesView.swift` is a
    /// paragraph no check reads — and an unread paragraph is precisely how this
    /// window came to promise a scope nobody had checked.
    nonisolated static let powerScopeNote =
        "The battery floor also ends a lid-closed hold, while coffee-bar runs and "
        + "its helper is installed. The root daemon behind that hold reads none of "
        + "your preferences. On battery it ends the hold at its own built-in floor "
        + "of \(WatchdogPolicy.default.batteryFloorPercent)% in any case, and the "
        + "hold you chose reaches it only as a \(ProbeVerb.ttlFlag) deadline, never "
        + "as a setting it can read back."

    /// When the floor puts the Mac to sleep. The numbers come from the rule, so
    /// the sentence cannot promise a wait that the rule does not keep.
    private nonisolated static let floorSleepRule =
        "In Auto and On, if nobody has used the Mac for \(Int(FloorSleepGate.requiredIdle / 60)) minutes, "
        + "it then warns for \(Int(FloorSleepGate.warningLength)) seconds and puts the Mac to sleep, "
        + "also when another app asks to stay awake."

    /// Under the floor's slider in Preferences.
    nonisolated static let floorSleepNote =
        "At the battery floor coffee-bar releases its own holds in every mode. " + floorSleepRule

    /// The one line the panel shows about the battery floor, or `nil` for no
    /// line.
    ///
    /// Built HERE and not in `PanelView`, for the reason `hookAdvisory` is: M1
    /// design §5.4 forbids asserting on rendered AppKit text, so a sentence
    /// composed in the view is a sentence no check reads. `PanelView` built this
    /// one until now, and that is exactly why the defect below stayed invisible.
    ///
    /// **The two sentences are ONE property, never two.** They answer the same
    /// question from the same evidence, and the refusal half is meaningless
    /// without the reason half. Split across two properties the view can render
    /// one and drop the other, and no check can see it do that. Merged, that
    /// mistake cannot be made.
    ///
    /// The first sentence is unchanged, and both halves of its wording are load
    /// bearing. It has to be true in BOTH cases that reach it: spec §5.3 refuses
    /// a toggle-on that starts below the floor, and `evaluate` records the same
    /// `lastSuppression` for that refusal as for a real release, so "Released at
    /// N%" would announce a release that never happened. "at or below" matches
    /// `PowerBroker`, which suppresses at `percent <= floor`, so at exactly 20%
    /// a line reading "below 20%" states the opposite of what the product did.
    /// The percentage is the reading the DECISION was made on, not the newest
    /// one — the battery keeps draining after a release, and the battery line in
    /// the panel carries the current value.
    ///
    /// The second sentence exists because the first cannot separate THREE
    /// histories that all reach it:
    ///
    ///   A — the user clicked On, the floor refused it outright, and coffee-bar
    ///       moved their control back to where it stood.
    ///   B — the user clicked nothing, and the floor is refusing a hold the
    ///       sessions asked for.
    ///   C — the user clicked On, coffee-bar HONOURED it and held the machine,
    ///       and the floor released that hold later as the battery drained.
    ///
    /// All three used to render the identical line. In A and C the app changed a
    /// setting for the user, the picker snaps back on its own, and nothing said
    /// so — so a return to Auto reads as On being honoured.
    ///
    /// A and C get DIFFERENT sentences, and that separation is the point. `.serve`
    /// holds unconditionally in `PowerBroker`, so C is the normal end of the On
    /// position rather than an edge case, and calling it a refusal tells a user
    /// whose click worked for hours that it did not.
    /// `anHonouredOnClickReleasedByTheFloorNeverSaysItWasRefused` goes red on
    /// exactly that, and it is the defect the first round of this task shipped.
    ///
    /// B adds NO sentence, and must not: a user who touched nothing cannot be
    /// told their click was refused.
    ///
    /// Both sentences name the position from `cancelledServe` rather than a
    /// fixed "Auto", because the standing position is not always Auto: a user
    /// who vetoed serving lands back on Off. Each wording carries its OWN check,
    /// and that is not a formality — `aRefusedOnClickFromOffNamesOffNotAuto`
    /// drives the refusal sentence only, so hard-coding the word in the release
    /// sentence survived the whole suite until
    /// `aReleasedHoldFromOffNamesOffNotAuto` was added. Measured, not assumed.
    /// A third sentence here needs a third check.
    public var suppressionAdvisory: String? {
        let reason: String
        switch suppression {
        case .batteryFloor(let percent, let floor):
            reason = "At \(percent)% — coffee-bar does not hold at or below \(floor)%."
        case .unknownPower:
            reason = "coffee-bar cannot read the battery, so it holds nothing now."
        case nil:
            return nil
        }

        switch cancelledServe {
        case nil:
            // Situation B stops here, with the line it has always had.
            return reason
        case .refused(let landed):
            return reason + " The hold you asked for was refused, so the control is back on "
                 + "\(Self.label(for: landed))."
        case .released(let landed):
            return reason + " coffee-bar released the hold you asked for, "
                 + "so the control is back on \(Self.label(for: landed))."
        }
    }

    /// What the three control positions are CALLED, in one place.
    ///
    /// `PanelView`'s picker reads this too. The sentence above names a position
    /// the user has to find on that picker, so a second list of labels in the
    /// view is a list that can drift — and the drift is invisible, because
    /// design §5.4 rules out asserting on the rendered control.
    static func label(for intent: UserIntent) -> String {
        switch intent {
        case .stop: return "Off"
        case .auto: return "Auto"
        case .serve: return "On"
        }
    }

    /// What the two positions of the display control are CALLED.
    ///
    /// Here rather than in `PanelView`, for the reason `label(for:)` is: design
    /// §5.4 rules out asserting on the rendered control, so two literals in the
    /// view are two literals no check reads — and `servingSummary` below
    /// describes the same two states in prose that a check DOES read.
    ///
    /// It names what the SCREEN does, not what the setting is called. "On" and
    /// "Off" sit on the Serving control one line above and would read as a
    /// second power switch.
    static func displayLabel(for holdsDisplay: Bool) -> String {
        holdsDisplay ? "Stays on" : "Sleeps"
    }

    /// What one segment of the floor control is CALLED.
    ///
    /// Here rather than in `PanelView`, for the reason `displayLabel(for:)` is:
    /// design §5.4 rules out asserting on the rendered control, so a label
    /// built in the view is a label no check reads.
    ///
    /// It carries the `%`, because the segments sit under a heading and a bare
    /// "20" beside "30" reads as a count of something rather than as a charge.
    /// `suppressionAdvisory` above quotes the same number the same way.
    ///
    /// It FORMATS a percent and chooses none. Which number the readout shows is
    /// `floorReadout`'s business, below, and issue #68 is why the two are
    /// separate: a formatter that picks its own number would be a second place
    /// the floor is decided.
    static func floorLabel(for percent: Int) -> String {
        "\(percent)%"
    }

    /// What the floor control's readout SAYS, ready to render.
    ///
    /// **`controller.floorInForce`, never `batteryFloorPercentStorage`** — the
    /// rule `refresh()` already applies to the suppression sentence, and issue
    /// #68 is what its absence cost here. The stored setting is unbounded, the
    /// slider is built over `BatteryFloor.permitted`, and `PowerInputs.init`
    /// bounds what the decision uses, so a floor of 75 left over from the old
    /// `5...100` policy pegged the slider at 50, printed "75%" beside it, and
    /// was enforced as 50. Three numbers for one setting, in one window.
    ///
    /// It READS the bounded value; it does not bound one. `BatteryFloor` names
    /// `PowerInputs.init` as the single bounding site and `PreferencesView`
    /// already refuses to add a second — a `BatteryFloor.bounded` call here
    /// would be the third, which issue #68's own acceptance rules out.
    /// `theFloorReadoutNamesTheDefaultUntilTheFirstRefresh` goes red on that
    /// mutant specifically.
    ///
    /// A finished STRING rather than an `Int`, so the view has no number left to
    /// get wrong. The defect was a call site handing the formatter the stored
    /// setting, and a readout that still takes a percent can still be handed
    /// one.
    ///
    /// It does not rewrite what the user stored. Clamping the setting on read
    /// was weighed in the issue and rejected: it removes the same disagreement
    /// by editing a preference the user set, which this project does not do
    /// silently. `batteryFloorPercent` still reports their choice.
    ///
    /// LIMIT, stated rather than hidden: `floorInForce` is `BatteryFloor.default`
    /// until the first `evaluate`, and `init` deliberately makes no decision, so
    /// a readout drawn before the first `refresh()` names the default rather
    /// than the stored floor. What makes that window narrow is the route — the
    /// panel refreshes on appear, the `SettingsLink` inside it opens this
    /// window, and the ticker refreshes every 30 seconds regardless. The window
    /// is pinned by the check named above rather than left to this paragraph.
    public var floorReadout: String {
        Self.floorLabel(for: controller.floorInForce)
    }

    /// The one line the panel shows about what is held right now.
    ///
    /// Built HERE and not in `PanelView`, and issue #12 is why. The view
    /// composed it as "Holding the system awake. The display may still sleep."
    /// — unconditional, and FALSE the moment a user opts in. M1 design §5.4
    /// forbids asserting on rendered AppKit text, so that sentence was a claim
    /// no check in this package could read, in the UI of a product whose pitch
    /// is that it tells you the truth about what is keeping your Mac awake.
    ///
    /// It reads the DECISION and not the setting, deliberately — but be honest
    /// about what that buys today. No check at this level can tell the two
    /// apart, and an earlier version of this comment wrongly claimed one did.
    /// `PowerBroker.decide` grants `displaySleepAssertion` only in the branch
    /// that also grants the system hold, and the guard below returns before the
    /// expression whenever nothing is held, so `desired?.displaySleepAssertion`
    /// and `holdDisplayAwake` agree in every state reachable here. Substituting
    /// one for the other is a semantic no-op today, proved by mutation.
    ///
    /// Reading the decision is still the correct source: it stays right if a
    /// later change ever denies the screen while granting the machine, which is
    /// exactly when a setting-derived sentence would begin to lie. The invariant
    /// is pinned where it IS falsifiable — `theOffPositionVetoesTheDisplayHoldToo`
    /// and `theBatteryFloorReleasesTheDisplayHoldToo` in `PowerBroker_test.swift`.
    ///
    /// Not `Optional`, unlike the advisories: this line is always on screen.
    /// "Nothing is held" is the answer a user opening the panel most needs.
    public var servingSummary: String {
        guard isServing else { return "Not holding any assertion." }
        return desired?.displaySleepAssertion == true
            ? "Holding the system awake, and the display with it."
            : "Holding the system awake. The display may still sleep."
    }

    /// Turns a `start()` failure into something the user can act on.
    ///
    /// Each case names the path and the next step, because "ingest is not
    /// working" leaves a user with nowhere to go. `IngestError` is matched
    /// through a cast: the parameter is `any Error`, and a listener injected by
    /// a test may throw something else entirely.
    private static func describe(_ error: any Error) -> String {
        guard let ingestError = error as? IngestError else {
            return "The socket was refused: \(error)."
        }
        switch ingestError {
        case .alreadyServing(let path):
            return "Another process already answers on \(path). "
                 + "Quit the other copy of coffee-bar, then reopen this one."
        case .socketPathBlocked(let path):
            return "Something that is not a socket sits at \(path). "
                 + "Move it out of the way, then reopen coffee-bar."
        case .directoryUnwritable(let path):
            return "\(path) could not be created or written."
        case .socketPathTooLong(let bytes):
            return "The socket path is \(bytes) bytes, over the 103-byte limit."
        }
    }

    /// The one line the panel shows about what is holding the machine awake, or
    /// `nil` for no line.
    ///
    /// PE finding I4, resolved as design §14. The attention list shows the two
    /// BLOCKED states, so without this the session actually holding the
    /// assertion appears nowhere — in a product whose whole pitch is that you
    /// can see what is keeping your Mac awake. §14 says a count is enough.
    ///
    /// The sentence is built here rather than in `PanelView` for the reason
    /// `hookAdvisory` is: M1 design §5.4 forbids asserting on rendered AppKit
    /// text, so a sentence composed in the view would be a sentence no check
    /// reads — and "1 sessions working" would ship.
    ///
    /// It states the COUNT and claims no cause. Under `.serve` the hold exists
    /// whatever the sessions are doing, and under `.stop` it exists for none of
    /// them, so "2 sessions are keeping this Mac awake" would be false in both
    /// positions. The panel already says whether it is holding, one line above.
    /// Both lines are true independently, which is the only way two lines can
    /// sit together and stay honest.
    ///
    /// Derived, not stored, so it cannot disagree with `working`.
    public var workingSummary: String? {
        guard working.isEmpty == false else { return nil }
        return working.count == 1 ? "1 session working" : "\(working.count) sessions working"
    }

    /// What the ingest socket's read route answers with (issue #9).
    ///
    /// **Derived at the moment of the read, from the properties the panel
    /// renders, and never stored.** Design §14's rule holds here for the same
    /// reason it holds for `working` and `attention`: a snapshot pushed on the
    /// 30-second refresh would be a second source that agrees with the panel
    /// until it does not, and a reader would have no way to tell which of the
    /// two was describing this machine.
    ///
    /// **It answers about coffee-bar and never about your work.** `IngestStatus`
    /// has nowhere to put a session identity, a working directory, a transcript
    /// path or any message text, and the counts below are counts: `working` and
    /// `attention` are arrays of `AgentSession`, and what crosses the socket is
    /// how many.
    ///
    /// `version` is handed in rather than read here, because `Bundle.main` is
    /// read at the composition point and the model stays pure — the same split
    /// `versionLine(from: Bundle.main.infoDictionary)` uses for the panel. See
    /// `startMonitoring`.
    func ingestStatus(version: String) -> IngestStatus {
        // Somebody can ask before the first tick, and nothing is known then.
        if !hasAdvisorySnapshot { refresh() }
        let pressure = machine.pressure()
        return IngestStatus(
            version: version, intent: intent, standing: controller.standingIntent,
            holding: isServing, because: cause, working: count(of: .working), attention: attention.count,
            waiting: count(of: .waiting), done: count(of: .done),
            power: .init(source: reading.source, charge: reading.percent, floor: controller.floorInForce),
            memoryPressure: pressure,
            heavyWork: HeavyWork(memory: pressure, loadPerCore: machine.loadPerCore(), heat: machine.heat()),
            lidCausesSleep: machine.lidCausesSleep(), sleepDisabled: machine.sleepDisabled(),
            leases: requests.leases.map {
                .init(id: $0.id, holder: $0.holder, reason: $0.reason, secondsLeft: secondsLeft(until: $0.ends))
            },
            requestsPausedFor: requests.pausedUntil.map(secondsLeft(until:)),
            refuses: requests.refusal(under: leaseConditions, at: monotonicNow()),
            appsToQuit: room?.appsToQuit,
            hookHealth: hookHealth, hooks: hookHealths,
            // Asked and not remembered: `ingestListening` is as old as the last tick.
            listening: listener.isReady)
    }

    /// Why the Mac is held, or why it is not, from the newest decision.
    var cause: IngestStatus.Cause {
        if isServing {
            if intent == .serve { return .on }
            // A prompt that nobody has answered holds too, for a while. A request
            // says more about what goes on now.
            return count(of: .working) == 0 && !requests.leases.isEmpty ? .requests : .sessions
        }
        switch desired?.suppression {
        case .batteryFloor: return .floor
        case .unknownPower: return .unknownPower
        case nil: break
        }
        if intent == .stop { return .off }
        return desired?.idleSleepAssertion == true ? .notHeld : .nothingToDo
    }

    /// Whether the screen is held too.
    var holdsScreen: Bool { isServing && desired?.displaySleepAssertion == true }

    private func drawSessions(at date: Date) {
        // Off and the battery floor hold nothing, and On does not end when a session does.
        let holdEnds = isServing && controller.intent == .auto
        let names = SessionLabel.rowNames(for: sessionRows.map(\.session))
        let drawn = sessionRows.map { row in
            let quiet = row.hold.flatMap { holdEnds && $0.silentFor > policy.workingTimeout ? $0 : nil }
            return PanelSession(row, name: names[row.id] ?? row.session.sessionID, now: date,
                                hold: quiet?.line(at: date))
        }
        if drawn != panelSessions { panelSessions = drawn }
    }

    // MARK: - What agents ask for

    /// Decides about a request that came over the socket, and does it.
    func answer(_ request: ControlRequest) -> ControlAnswer {
        switch request {
        case .release(let id):
            guard requests.release(id) else { return .unknown }
            refresh(forceAdvisory: false)
            return .released

        case .hold(let wanted):
            // First, so that the answer is about the power there is now.
            refresh(forceAdvisory: false)
            let process = wanted.pid.flatMap(processes.identity(of:))
            let caller = wanted.caller.flatMap(processes.identity(of:))
            for (pid, found) in [(wanted.pid, process), (wanted.caller, caller)] where found == nil {
                if let pid { return .invalid("There is no process \(pid) of yours.") }
            }
            if let refusal = requests.hold(wanted, process: process, caller: caller, under: leaseConditions,
                                           at: monotonicNow()) {
                return refused(refusal)
            }
            refresh(forceAdvisory: false)
            guard isServing, let lease = requests.leases.first(where: { $0.id == wanted.id }) else {
                // Nothing may stay behind that would hold the Mac later, after
                // the caller was told that it does not.
                _ = requests.release(wanted.id)
                refresh(forceAdvisory: false)
                return .refused(.notHeld)
            }
            return .granted(id: lease.id, seconds: secondsLeft(until: lease.ends), pid: lease.process?.pid,
                            lidCausesSleep: machine.lidCausesSleep())
        }
    }

    private var leaseConditions: LeaseConditions {
        LeaseConditions(standing: controller.standingIntent, source: reading.source, percent: reading.percent,
                        floor: controller.floorInForce)
    }

    private func refused(_ refusal: LeaseRefusal) -> ControlAnswer {
        switch refusal {
        case .paused: return .refused(refusal, seconds: requests.pausedUntil.map(secondsLeft(until:)))
        case .floor: return .refused(refusal, charge: reading.percent, floor: controller.floorInForce)
        case .off, .unknownPower, .taken, .limit, .notHeld: return .refused(refusal)
        }
    }

    private func secondsLeft(until end: TimeInterval) -> Int {
        Int(max(0, end - monotonicNow()).rounded())
    }

    private func timeOfDay(at end: TimeInterval) -> String {
        ClockTime.text(now().addingTimeInterval(end - monotonicNow()))
    }

    /// The requests in force, in the order in which they came.
    var leaseRows: [LeaseRow] {
        requests.leases.map {
            LeaseRow(id: $0.id, what: "\($0.holder): \($0.reason)", until: "until \(timeOfDay(at: $0.ends))")
        }
    }

    /// Says until when requests are refused, or `nil` when they are not.
    var requestsPaused: String? {
        requests.pausedUntil.map { "Agent requests paused until \(timeOfDay(at: $0))" }
    }

    /// The button on a row: ends that request, and refuses new ones for an hour.
    func revokeLease(_ id: String) {
        requests.revoke(id, at: monotonicNow())
        refresh(forceAdvisory: false)
    }

    /// The button beside the pause.
    func allowRequests() { requests.allow() }

    /// The listener default is the REAL one, deliberately.
    ///
    /// A null default would let a missing wire ship silently, and ingest that
    /// looks connected while delivering nothing is the exact honesty failure
    /// design §6 exists to prevent. Tests inject a double; the three checks in
    /// `ServingModel_test.swift` that call `startMonitoring` all do.
    ///
    /// `now` is injected so the stale-timeout checks move the clock by hand
    /// instead of waiting five real minutes.
    public init(holder: any AssertionHolding = AssertionHolder(),
                reader: any PowerReadingProviding = SteadyPowerReader(),
                floorSleep: FloorSleep?,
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
                safetyTimeout: TimeInterval = 5,
                governance: ProcessGovernance? = nil,
                tokens: TokenTap? = nil,
                room: MakeRoom? = nil,
                processes: any ProcessInspecting = SystemProcessInspector(),
                machine: any MachineReading = SystemMachine(),
                bootSession: @escaping @Sendable () -> String? = { SystemBootTime.currentSessionID() },
                updates: any ReleaseManifestFetching = PublishedManifestFetcher(),
                loginItem: any LoginItemInstalling = LoginItemInstaller(),
                version: String = AppVersion.display(from: Bundle.main.infoDictionary)) {
        self.holder = holder
        self.reader = reader
        self.floorSleep = floorSleep
        self.health = health
        self.helper = helper
        self.registration = registration
        self.removal = removal
        self.sleepHold = sleepHold
        self.settings = settings
        self.listener = listener
        self.policy = policy
        self.now = now
        self.monotonicNow = monotonicNow
        self.awakeNow = awakeNow
        self.safetyTimeout = safetyTimeout
        self.governance = governance
        self.tokens = tokens
        self.room = room
        self.processes = processes
        self.machine = machine
        self.bootSession = bootSession
        self.updates = updates
        self.loginItem = loginItem
        self.reading = reader.read()
        self.controller = HoldController(intent: settings.standingPosition())
        // Read ONCE, here, and never again. `refresh()` runs every 30 seconds
        // and on every hook event; re-reading the store on each of those would
        // make an external write to the preferences move the user's control
        // under them, and this app is the only writer anyway.
        //
        // `?? false` is the product's default: the screen sleeps unless the
        // user has said otherwise. A key nobody wrote reads as `nil` here, not
        // as `false` — see `SettingsStoring`.
        self.holdDisplayAwakeStorage =
            settings.bool(forKey: SettingsKey.holdDisplayAwake) ?? false
        self.sleepsAtFloorStorage = settings.bool(forKey: SettingsKey.sleepsAtFloor) ?? true
        // Read once, here, for the reason above. `?? BatteryFloor.default` is
        // the product's documented floor, and the `??` is load bearing: a key
        // nobody wrote reads as `nil` here rather than as 0, and a 0 floor
        // fires only once the machine is already dead.
        //
        // NOT bounded here, deliberately. `PowerInputs.init` is the one place a
        // floor is bounded — see `BatteryFloor` — and a second application of
        // that rule on this line is the drift the invariant forbids. What this
        // costs is a display-only oddity: a floor hand-written outside the
        // permitted range with `defaults write` shows as no selection on the
        // panel's control, while the DECISION still bounds it correctly. The
        // first touch of the control heals it.
        self.batteryFloorPercentStorage =
            settings.integer(forKey: SettingsKey.batteryFloorPercent) ?? BatteryFloor.default
        // Read once, here, for the reason above, and the `??` is load-bearing in
        // a way the floor's is not. `UserDefaults.integer(forKey:)` answers 0
        // for a key nobody wrote; 0 seconds becomes `--ttl 0`, a hold that has
        // expired before the watchdog's first tick. Every user who has never
        // opened Preferences would find lid-closed mode does nothing at all,
        // with nothing to read anywhere that says why.
        //
        // NOT bounded here, for the reason the floor above is not: `holdInForce`
        // is the one place that happens, and a second application of the rule on
        // this line is the drift the invariant forbids.
        self.lidClosedHoldSecondsStorage =
            settings.integer(forKey: SettingsKey.lidClosedHoldSeconds) ?? ProbeVerb.defaultTTLSeconds
        // A hold of an earlier launch, while its time runs and the Mac says that sleep is
        // off. The helper goes on without this app.
        if let hold = settings.lidHold(inBoot: bootSession()), hold.end > monotonicNow() {
            let isOff = machine.sleepDisabled()
            if isOff == true {
                lidHoldSeconds = hold.seconds
                lidHoldDeadline = hold.end
            }
            storedLidHoldIsOver = isOff == false
        }
        // Read once, here, for the reason above. `?? false` is the product's
        // default and is the second of the two opt-ins issue #14 requires: a
        // key nobody wrote reads as `nil` here, never as `true`, so coffee-bar
        // demotes nothing for a user who never asked.
        self.quietEverythingElseStorage =
            settings.bool(forKey: SettingsKey.quietEverythingElse) ?? false
        // Read once, here, for the reason above. **NO `??` on this one, and that
        // is the point of issue #51's fifth key**: `nil` is a user who has never
        // been asked and `[]` is one who asked for silence, and a coalesce in
        // either direction would make the two the same user. What an unset key
        // MEANS is decided in `assumedAgentTools` and `advises(_:)`, where it is
        // named and can be read.
        //
        // Reading does NOT write. A default seeded here would be
        // indistinguishable from a choice a second later, and issue #52's wizard
        // has to tell those apart to know whom it is for.
        self.selectedAgentTools = settings.selectedAgentTools()
        // Read once, here, for the reason above, and `?? false` is the direction
        // the whole of issue #52 rests on: a key nobody wrote means NOT YET
        // SHOWN. The other way round ships a quick start no user ever sees, with
        // every check about what it asks still green.
        //
        // **This init READS the store and writes nothing to it, and that is the
        // acceptance bullet rather than a style note.** Everything the quick
        // start shows is pre-filled from the five reads above — the user's own
        // floor, their own display answer, their own tool selection — and a
        // sixth line here seeding any of them back would turn a deliberate 40%
        // floor into 15% for a user who did nothing but click through.
        self.quickStartCompletedStorage =
            settings.bool(forKey: SettingsKey.quickStartCompleted) ?? false
        // Read once, here, for the reason above, and NO `??`: an absent key is
        // a machine that has never checked, and reading it as the epoch would
        // put "Last checked: 1970-01-01 00:00" in the window for every new
        // user. Both readings make the first check due; only one of them tells
        // the truth on the surface.
        self.lastUpdateCheck = settings.integer(forKey: SettingsKey.lastUpdateCheck)
            .map { Date(timeIntervalSince1970: TimeInterval($0)) }
        // Read once, here, for the reason above, and beside the stamp because it
        // is the stamp's twin. Issue #147 is what happened while only one of the
        // pair survived a quit: the window restored WHEN coffee-bar last looked,
        // had nothing to say about what it found, and printed "has not looked
        // yet" directly above the time it did.
        //
        // A stored value this build cannot read restores NOTHING rather than a
        // guess, and `updateStatusLine` has a sentence for that state which
        // claims neither "never checked" nor "up to date".
        self.updateVerdict = settings.stringArray(forKey: SettingsKey.lastUpdateVerdict)
            .flatMap(UpdateCheck.storedVerdict(from:))
            .map { UpdateCheck.verdict(of: $0, running: version) }
        // Read once, here, for the reason above, and `?? false` is the whole of
        // issue #48's posture: a key nobody wrote is a user who never asked, and
        // nothing is installed for them.
        //
        // **It READS and reconciles NOTHING**, which is the difference between
        // this seam and `governance`. `refresh()` reconciles the demotion state
        // on every tick because a demotion is a live process attribute; a launch
        // agent is a file, and a model that installed one here would put it back
        // for a user who had deleted it by hand. The switch is the only thing
        // that touches the disk.
        self.launchAtLoginStorage =
            settings.bool(forKey: SettingsKey.launchAtLogin) ?? false
    }

    // There is deliberately NO `deinit` here, and none may be added.
    //
    // **The compiler will not stop you.** Measured, not read: a plain
    // `deinit { listener.stop() }` COMPILES on this toolchain — `listener` is a
    // `Sendable` `let`, so a nonisolated `deinit` may read it and no
    // `isolated deinit` is needed. The experimental feature that broke CI at
    // 6.1.2 is a different shape. So the only thing holding this line is
    // `aModelThatGoesAwayLeavesTheListenerAlone`, which goes red on exactly
    // that mutant.
    //
    // The reason is PE finding B2, which was measured rather than reasoned.
    // One extra `App` build makes one orphaned model, and an orphan that stops
    // the listener takes ingest down for the LIVE instance while the panel
    // still reports the hooks wired.
    //
    // What leaving it out costs, stated exactly, because the sentence that used
    // to sit here was FALSE. An orphan's `startMonitoring` cannot steal the
    // socket — `UnixSocketIngestListener` connect-probes first and throws
    // `alreadyServing` — but this then claimed the orphan's own `NWListener`
    // went with it when the object did. It does not. Measured against this
    // repo's own class, with a control at each step:
    //
    //   - the `UnixSocketIngestListener` DOES deallocate — a weak reference to
    //     it goes nil — which is what made the claim look right;
    //   - the `NWListener` it started does NOT. The socket still accepts
    //     connections two seconds after the last owning reference goes away,
    //     and a real `curl` post to it exits 52: accepted, then dropped;
    //   - only `cancel()` frees it. The same class stopped through `stop()`
    //     refuses the next connection.
    //
    // So an orphan that DID bind leaks its socket for the life of the process.
    // Nothing reaches that today, so this is LATENT and not a live defect:
    // `startMonitoring` runs once per model from `App.init`, and a second
    // model's `start()` throws off the FIRST model's still-live listener rather
    // than binding a second one. The instrumented bundle ran `App.init` exactly
    // once over 122 s and five real hook events.
    //
    // A bind RETRY is what would wake it up, and `main.swift` carries that
    // decision. `occupant()` cannot tell a socket this process leaked from one
    // another process owns, so a retry finds the leak `.live` and throws
    // `alreadyServing` for ever — measured — while the panel blames a second
    // instance that does not exist.

    /// Bound to the panel's 3-way control. What the user ASKED FOR.
    ///
    /// Off and Auto are stored, so they survive a restart. On is not.
    ///
    /// This replaced a `serving: Bool` whose getter returned `isServing` — the
    /// actual hold — and whose setter wrote `newValue ? .serve : .stop`. Both
    /// halves were wrong once `.auto` existed:
    ///
    ///   - the getter made the control move by itself as agent sessions came
    ///     and went, because it reported what the machine was doing rather
    ///     than what had been asked of it;
    ///   - the setter could only express two of the three positions, so one
    ///     click wrote an explicit `.stop` or `.serve` the user never chose
    ///     and `.auto` — the position the product SHIPS in — could never be
    ///     selected again.
    ///
    /// The getter reads the controller, not a copy held here, so the `.serve`
    /// cancel is visible to the panel: a hold the battery floor refuses moves
    /// the control off On, which is exactly what has happened to the intent.
    /// It moves back to the STANDING position — Auto or Off — rather than to
    /// Off every time, so a click that FAILED never leaves the user more
    /// restricted than before they made it. See `HoldController.evaluate`.
    ///
    /// `isServing` stays as the read-only ACTUAL state and stays on screen
    /// beside this. The two answer different questions and the panel shows
    /// both.
    public var intent: UserIntent {
        get { controller.intent }
        set {
            clearManualHold(restoringIntent: false)
            controller.userToggled(to: newValue)
            settings.setStandingPosition(newValue)
            refresh()
        }
    }

    /// Whether the panel offers the timed hold. Not under On, which has no end: a
    /// click that reads like more would give it one.
    var offersManualHold: Bool { controller.intent != .serve }

    /// A bounded hold for apps that cannot send task events. Power safety still applies.
    public func startManualHold(for duration: TimeInterval = HoldController.defaultManualHoldDuration) {
        guard duration.isFinite, duration > 0 else { return }
        let bounded = min(duration, HoldController.maximumManualHoldDuration)
        if manualHoldPriorIntent == nil {
            manualHoldPriorIntent = controller.standingIntent
        }
        manualHoldDeadline = monotonicNow() + bounded
        manualHoldRemaining = bounded
        controller.userToggled(to: .serve)
        manualHoldTimer?.invalidate()
        let timer = Timer(timeInterval: bounded, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(forceAdvisory: false) }
        }
        manualHoldTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        refresh(forceAdvisory: false)
    }

    public func endManualHold() {
        clearManualHold(restoringIntent: true)
        refresh(forceAdvisory: false)
    }

    private func clearManualHold(restoringIntent: Bool) {
        let prior = manualHoldPriorIntent
        manualHoldTimer?.invalidate()
        manualHoldTimer = nil
        manualHoldDeadline = nil
        manualHoldPriorIntent = nil
        manualHoldRemaining = nil
        if restoringIntent, let prior { controller.userToggled(to: prior) }
    }

    /// Bound to the panel's display control. Whether a hold covers the SCREEN
    /// as well as the machine (issue #12).
    ///
    /// A SETTING and not a fourth control position, because it answers a
    /// different question from `intent`: that one says whether to hold at all,
    /// this one says what a hold covers. The two are independent, so the panel
    /// shows two controls.
    ///
    /// It never reaches IOKit on its own. The setter hands it to
    /// `PowerBroker` through `refresh()`, which weighs the off switch and the
    /// battery floor first, and only `DesiredPowerState.displaySleepAssertion`
    /// reaches `AssertionHolder`. A model that passed this straight to
    /// `acquire` would keep the screen lit through the off switch and below the
    /// battery floor — `theOffPositionWithdrawsTheDisplayHoldAsWell` and
    /// `theBatteryFloorWithdrawsTheDisplayHoldAsWell` go red on exactly that.
    ///
    /// Computed over a stored property, the same shape as `intent` above, so
    /// `@Observable` tracks the read and the panel redraws.
    ///
    /// The setter WRITES BEFORE it reconciles. A crash between the two would
    /// otherwise lose a choice the user has already seen take effect, and the
    /// store is the only thing that outlives the process.
    public var holdDisplayAwake: Bool {
        get { holdDisplayAwakeStorage }
        set {
            holdDisplayAwakeStorage = newValue
            settings.setBool(newValue, forKey: SettingsKey.holdDisplayAwake)
            refresh()
        }
    }

    /// The backing store for `holdDisplayAwake`, seeded from the settings in
    /// `init`. Private: `holdDisplayAwake` is the property with the behaviour.
    private var holdDisplayAwakeStorage: Bool

    /// Bound to the panel's floor control. The charge at or below which
    /// coffee-bar stops holding the machine awake (issue #11).
    ///
    /// A SETTING, like `holdDisplayAwake` above and for the same reason: it
    /// answers a different question from `intent`. That one says whether to
    /// hold at all, this one says how much battery a hold may spend. The floor
    /// governs every position — `theBatteryFloorGovernsAutoAsWellAsServe` — so
    /// it cannot be a fourth segment on the Serving control.
    ///
    /// The value is NOT bounded here. `PowerInputs.init` bounds it, once, and
    /// `BatteryFloor` states why that is the only site. So this reports what
    /// the user chose and `desired.suppression` reports what the decision used;
    /// they differ only for a floor hand-written outside the permitted range.
    ///
    /// The setter WRITES BEFORE it reconciles, like `holdDisplayAwake`: a crash
    /// between the two would lose a choice the user has already seen take
    /// effect. It reconciles at all because a user raising the floor on a low
    /// battery is asking for the hold to stop NOW, not at the next 30-second
    /// tick — `changingTheFloorReconcilesImmediatelyRatherThanAtTheNextTick`.
    public var batteryFloorPercent: Int {
        get { batteryFloorPercentStorage }
        set {
            batteryFloorPercentStorage = newValue
            settings.setInteger(newValue, forKey: SettingsKey.batteryFloorPercent)
            refresh()
        }
    }

    /// The backing store for `batteryFloorPercent`, seeded from the settings in
    /// `init`. Private, for the reason `holdDisplayAwakeStorage` is.
    private var batteryFloorPercentStorage: Int

    /// Bound to the Preferences window's lid-closed hold slider. How long the
    /// user wants `arm` to hold the machine (issue #74).
    ///
    /// **It reports what the user STORED, unbounded**, exactly as
    /// `batteryFloorPercent` above does and for the same reason: this project
    /// does not silently rewrite a preference somebody set. What the window
    /// ACTS on is `holdInForce` below, which is the bounded one, and the two
    /// differ only for a hold hand-written outside the permitted range with
    /// `defaults write`.
    ///
    /// The setter writes through to the store on every change. A setter that
    /// updated only the property would keep every in-session assertion green —
    /// the getter reads what it just wrote — while the choice vanished at the
    /// next launch. `draggingTheHoldSliderSurvivesARelaunch` drives two models
    /// over one store, which is what a relaunch is.
    ///
    /// **No `refresh()`, unlike the floor setter.** That one reconciles because
    /// raising the floor on a low battery is a request for the hold to stop NOW.
    /// This changes nothing coffee-bar is currently doing: it changes the text
    /// of a command the user has not run yet, on a mode this process cannot
    /// arm, observe or revert. There is nothing to reconcile.
    public var lidClosedHoldSeconds: Int {
        get { lidClosedHoldSecondsStorage }
        set {
            lidClosedHoldSecondsStorage = newValue
            settings.setInteger(newValue, forKey: SettingsKey.lidClosedHoldSeconds)
        }
    }

    /// The backing store for `lidClosedHoldSeconds`, seeded from the settings in
    /// `init`. Private, for the reason `holdDisplayAwakeStorage` is.
    private var lidClosedHoldSecondsStorage: Int

    /// The hold the window ACTS on — bounded, and the single place that happens.
    ///
    /// **Issue #68's defect, refused in advance for the second numeric setting.**
    /// There the stored floor was unbounded, the slider was built over the
    /// permitted range, and the decision bounded somewhere else: three numbers
    /// for one setting in one window, with the readout naming the wrong one.
    /// Here the readout and the printed command both read THIS property, so
    /// they cannot disagree with each other whatever is in the preferences file.
    ///
    /// The stakes are higher than a mislabelled slider. This number is
    /// interpolated into a string the user pastes into a ROOT shell, and
    /// `defaults write … -int -3600` is one command away — `--ttl -3600` in a
    /// sudo command is a product telling its user something has gone wrong
    /// without saying what.
    ///
    /// It BOUNDS rather than clamps-and-stores, so `lidClosedHoldSeconds` still
    /// reports the user's own value and a hold typed outside the range is
    /// reported back inside it rather than overwritten.
    public var holdInForce: Int {
        LidClosedHold.bounded(lidClosedHoldSecondsStorage)
    }

    /// What the hold control's readout SAYS, ready to render.
    ///
    /// A finished STRING rather than an `Int`, following `floorReadout`: the
    /// view is then left no number to pick the wrong one of, which is precisely
    /// the defect issue #68 shipped when a call site handed the formatter the
    /// stored setting instead of the bounded one.
    ///
    /// HOURS AND MINUTES, not raw seconds. The stored unit is seconds because
    /// that is what `--ttl` takes, and "28800" beside a slider is a number a
    /// reader has to do arithmetic on before it means anything. Singular and
    /// plural are both spelled because "1 hours" beside a settings control reads
    /// as a bug in the product.
    ///
    /// It reads `holdInForce`, never the storage. `theFloorReadoutNamesTheDefault…`
    /// records what the equivalent mistake cost on the floor, and
    /// `aHoldOutsideThePermittedRangeIsReadOutBoundedAndPrintedBounded` goes red
    /// on this one.
    public var holdReadout: String {
        Self.holdLabel(for: holdInForce)
    }

    /// What the menu "How long" offers. A stored time that is none of the usual ones is in
    /// it, so that opening the page changes no choice.
    var holdChoices: [Int] {
        let usual = [1_800, 3_600, 7_200, 14_400, 28_800, 43_200, 86_400]
        return usual.contains(holdInForce) ? usual : (usual + [holdInForce]).sorted()
    }

    /// `seconds` as a phrase a person reads.
    ///
    /// `static` and taking its number as a parameter, for the reason
    /// `floorLabel(for:)` is: it FORMATS a duration and chooses none. Which
    /// duration the readout shows is `holdReadout`'s business, and a formatter
    /// that picked its own number would be a second place the hold is decided.
    ///
    /// Whole minutes, because `LidClosedHold.step` is half an hour and every
    /// position the control can take is a whole number of them. A hold with
    /// seconds in it can only arrive from `defaults write`, and it is bounded
    /// before it reaches here; the remainder is dropped rather than rendered,
    /// because "8 hours 0 minutes 30 seconds" answers a question nobody asked
    /// of a settings window.
    nonisolated static func holdLabel(for seconds: Int) -> String {
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) hour" + (hours == 1 ? "" : "s")) }
        if minutes > 0 { parts.append("\(minutes) minute" + (minutes == 1 ? "" : "s")) }
        // Only reachable for a sub-minute hold, which `LidClosedHold.bounded`
        // rules out on every path that reaches this. Spelled anyway: a readout
        // that renders as the empty string is a control with a blank beside it
        // and no way to tell that from a layout fault.
        return parts.isEmpty ? "\(seconds) seconds" : parts.joined(separator: " ")
    }

    /// Bound to the panel's fourth control. Whether coffee-bar puts the
    /// processes the user named into darwin background state while an agent
    /// works (issue #14).
    ///
    /// **A SETTING, and the SECOND of two opt-ins.** `demotableProcessNames`
    /// says WHICH processes may be touched and defaults to empty; this says
    /// whether to touch any of them and defaults to `false`. Carlos chose two
    /// over one so a user who has named a process can stop the behaviour
    /// without losing their list.
    ///
    /// It is the whole profile. There is no `Aggressive` tier in this package
    /// and none is planned — handoff §2.2 ships one switch.
    ///
    /// **macOS cannot promote a process**, so nothing here may be worded as a
    /// speed-up. The handoff cites Oakley twice: `taskpolicy` "functions as a
    /// brake, but not as an accelerator". `ServingModel.quietOthersLabel(for:)`
    /// carries the wording.
    ///
    /// It never reaches `setpriority` on its own. The setter hands it to
    /// `ProcessGovernance` through `refresh()`, which weighs it against the
    /// other three conditions first.
    ///
    /// The setter WRITES BEFORE it reconciles, like the two settings above: a
    /// crash between the two would lose a choice the user has already seen take
    /// effect. It reconciles at all because a user turning this OFF is asking
    /// for their applications back now, not at the next 30-second tick —
    /// `turningTheSwitchOffRestoresImmediatelyRatherThanAtTheNextTick`.
    public var quietEverythingElse: Bool {
        get { quietEverythingElseStorage }
        set {
            quietEverythingElseStorage = newValue
            settings.setBool(newValue, forKey: SettingsKey.quietEverythingElse)
            refresh()
        }
    }

    /// The backing store for `quietEverythingElse`, seeded from the settings in
    /// `init`. Private, for the reason `holdDisplayAwakeStorage` is.
    private var quietEverythingElseStorage: Bool

    /// Whether the battery floor may put an idle Mac to sleep. Off does not touch
    /// what the floor releases.
    public var sleepsAtFloor: Bool {
        get { sleepsAtFloorStorage }
        set {
            sleepsAtFloorStorage = newValue
            settings.setBool(newValue, forKey: SettingsKey.sleepsAtFloor)
            refresh()
        }
    }
    private var sleepsAtFloorStorage: Bool
    nonisolated static let floorSleepLabel = "Put an idle Mac to sleep at the battery floor"

    /// What the quiet-others control is CALLED.
    ///
    /// Here rather than in `PanelView`, for the reason `displayLabel(for:)` is:
    /// design §5.4 rules out asserting on the rendered control, so a label
    /// written in the view is a label no check reads.
    ///
    /// **It names what happens to the OTHER applications, never what happens to
    /// the agent.** macOS has no mechanism to promote a process — the handoff
    /// cites Oakley twice, that `taskpolicy` "functions as a brake, but not as
    /// an accelerator" — so "Boost agents" would be a claim this product cannot
    /// support. Handoff §2.2 ships this phrase for exactly that reason.
    ///
    /// No battery saving, no percentage and no duration appears here either. A
    /// 2026-08-01 audit spent a day removing unverifiable claims of that kind,
    /// and `theQuietOthersLabelNamesWhatIsQuietedAndClaimsNoSpeedUp` refuses
    /// their return.
    ///
    /// A single constant rather than one string per position: this is a binary
    /// opt-in and the panel renders it as a toggle, so a second label would be a
    /// label nothing draws.
    static let quietOthersLabel = "Quiet everything else"

    static let quietOthersCaption = "On battery, slows these apps down while an agent works or has asked for the Mac. "
        + "The app in front keeps its speed."

    // MARK: - Coming back after a reboot (issue #48)

    /// Whether coffee-bar opens at login.
    ///
    /// **A SETTING and an ARTIFACT, which no other property on this type is.**
    /// The eight settings above change what this process does while it runs, so
    /// forgetting one costs a preference. This one governs a file in
    /// `~/Library/LaunchAgents` that launchd reads at every boot, so forgetting
    /// it leaves something on the machine that outlives every process here.
    ///
    /// **The setter records the choice BEFORE it reconciles, and here that
    /// ordering is load-bearing rather than the crash-safety argument the
    /// settings above make.** `LoginItemInstaller.install()` refuses unless
    /// `SettingsKey.launchAtLogin` already reads `true` — the opt-in is a
    /// precondition of the write, not a convention this call site observes — so
    /// a setter that reconciled first would drive an installer that refuses
    /// every single time. The switch would move, the preference would be
    /// recorded, no launch agent would ever appear, and the app would still not
    /// survive a reboot. `turningItOnRecordsTheChoiceBeforeItInstalls` holds it
    /// by asking the store what the installer would have seen.
    ///
    /// **Turning it off reconciles too**, and that is the acceptance criterion
    /// rather than symmetry for its own sake: a setter that recorded `false` and
    /// stopped would leave the launch agent in place while this window said
    /// there was none, and the one control that would take it off would then
    /// believe there was nothing to take off. An install with no uninstall is a
    /// trap.
    ///
    /// **The failure is swallowed, deliberately, and this is the weakest part of
    /// this feature stated out loud.** A refused disk write leaves the
    /// preference `true` and no agent installed, and this surface says nothing.
    /// The alternative — rolling the preference back — makes a switch that
    /// springs back under the user's finger with no explanation, which is worse.
    /// Reporting it properly needs an advisory line of the shape `hookAdvisory`
    /// and `staleHelperAdvisory` already have, and that is a follow-up rather
    /// than something to improvise here.
    public var launchAtLogin: Bool {
        get { launchAtLoginStorage }
        set {
            launchAtLoginStorage = newValue
            settings.setBool(newValue, forKey: SettingsKey.launchAtLogin)
            if newValue {
                try? loginItem.install()
            } else {
                try? loginItem.uninstall()
            }
        }
    }

    /// The backing store for `launchAtLogin`, seeded from the settings in
    /// `init`. Private, for the reason `holdDisplayAwakeStorage` is.
    private var launchAtLoginStorage: Bool

    /// What the login-item control is CALLED.
    ///
    /// Here rather than in `PreferencesView`, for the reason every other control
    /// label on this type is: design §5.4 rules out asserting on the rendered
    /// control, so a label written in the view is a label no check reads.
    ///
    /// **It names OPENING THE APP and claims nothing about holding the machine
    /// awake.** "Keep my Mac awake after a reboot" is the tempting wording and
    /// it is false: what is held is decided by the intent, the battery floor and
    /// the running sessions, none of which this switch touches. All this does is
    /// start the process, which then behaves exactly as it does today.
    static let launchAtLoginLabel = "Open coffee-bar at login"

    /// What ticking the switch puts on the machine, and how to get it off again.
    ///
    /// **The sentence that earns this control the right to write a file at all.**
    /// Everywhere else this product prints a command and refuses to touch the
    /// user's files — Your agents copies a command to the pasteboard
    /// and says so, and lid-closed mode prints a root command it will not run.
    /// This one puts a file in the user's home directory, so the surface names
    /// the file, in a form the user can go and look at, and says plainly that
    /// unticking the switch takes it away.
    ///
    /// No `sudo` anywhere near it, unlike the lid-closed paragraph on the same
    /// page. A launch AGENT in the user's own tree needs no privilege whatever;
    /// that is the whole reason this ships as a switch and lid-closed mode does
    /// not.
    static let launchAtLoginNote =
        "Ticking this puts one file, "
        + "~/Library/LaunchAgents/com.coffeebar.loginitem.plist, in your home "
        + "folder, and macOS starts coffee-bar from it when you log in. "
        + "Unticking removes that file. Nothing else on your Mac is changed, and "
        + "no administrator password is needed either way."

    // MARK: - The quick start (issue #52)

    /// Whether the quick start still has to be shown.
    ///
    /// **It is not a first-run flag, and the difference is the product
    /// decision.** The obvious gate — "this user has no settings yet" — skips
    /// everybody who has ever opened Preferences, and this page is also the
    /// UPGRADE experience: it is shown once to EVERYONE, with the answers they
    /// already have pre-filled. `theQuickStartIsShownToAnUpgradingUserAndNotOnlyToAnEmptyOne`
    /// drives a store holding three configured settings, which is exactly the
    /// state a has-settings gate reads as "already sorted".
    ///
    /// TWO conditions, and only one of them outlives the process.
    /// `completeQuickStart()` records the answer for good; `deferQuickStart()`
    /// puts the page away for this window only. That is what separates "not
    /// now" from "never" — see the two methods below.
    ///
    /// **Reading this writes nothing**, and that is the whole of the acceptance
    /// bullet this feature is most likely to fail. A default seeded on the way
    /// in is indistinguishable from a choice a second later, and for
    /// `SettingsKey.agentTools` the difference is not recoverable afterwards:
    /// absent is a user who has never been asked, and any written value is a
    /// user who answered. `theQuickStartWritesNothingWhateverOnTheWayIn` holds
    /// it against a store that logs writes rather than values, because a seed
    /// that happens to write back the value already there is invisible to a
    /// value assertion and has still destroyed the distinction.
    public var quickStartPending: Bool {
        !quickStartCompletedStorage && !quickStartDeferred
    }

    /// The backing store for the recorded half, seeded from the settings in
    /// `init`. Private, for the reason `holdDisplayAwakeStorage` is.
    private var quickStartCompletedStorage: Bool

    /// The session-only half, which is deliberately NOT a setting.
    ///
    /// It resets when the process does, and that IS the behaviour: a user who
    /// chose "not now" is asking to be asked again, not to be left with no route
    /// back short of clearing their preferences.
    private var quickStartDeferred = false

    /// Records that the user has been shown the quick start.
    ///
    /// **It writes the completion record and NOTHING else.** Every answer was
    /// already written as the user gave it — the page binds to
    /// `holdDisplayAwake`, `batteryFloorPercent` and `setAdvises(_:for:)`, the
    /// same properties the Settings window binds to — so there is nothing left
    /// to apply here. A Done button that "applied" the pre-filled answers would
    /// be the overwrite this feature exists to avoid, arriving through the exit
    /// rather than the entrance, and it is the likelier of the two because it
    /// reads as obviously correct.
    /// `finishingTheQuickStartRecordsOnlyThatItWasShown` asserts the write log
    /// is exactly one key long.
    ///
    /// No `refresh()`. Nothing coffee-bar is currently doing changes when the
    /// page closes; the setters that DID change something reconciled at the
    /// moment they were touched.
    public func completeQuickStart() {
        quickStartCompletedStorage = true
        settings.setBool(true, forKey: SettingsKey.quickStartCompleted)
    }

    /// Puts the quick start away for this session without recording anything.
    ///
    /// **"Not now", and it must not become "never".** Writing the completion
    /// record here is one line and reads as harmless; it leaves a user who meant
    /// to answer later with no route back except clearing their preferences.
    /// `dismissingTheQuickStartWritesNothingAndBringsItBackNextLaunch` drives a
    /// second model over the same store, which is what a relaunch is.
    ///
    /// Nothing else is written either, so a dismissal leaves the app exactly as
    /// it was: per issue #51 the three keys stay unset, an unset `agentTools` is
    /// a user who has not been asked rather than a broken state, and the panel
    /// says what it said before the page appeared.
    public func deferQuickStart() {
        quickStartDeferred = true
    }

    /// What the page says it is for.
    ///
    /// Here rather than in the view, for the reason `quietOthersLabel` is:
    /// design §5.4 rules out asserting on rendered AppKit text, so a sentence
    /// composed in the view is a sentence no check reads — which is how this
    /// window came to promise a scope nobody had checked (issue #73).
    ///
    /// It promises the answers can be changed later, because they can: every one
    /// of them is a control in this same window once the page is done with.
    static let quickStartIntro = """
        Connect the agents you use, and answer two questions. All of it is in this window too, so it can be \
        changed later.
        """

    /// The display question.
    ///
    /// It names the DEFAULT rather than recommending an answer. coffee-bar lets
    /// the screen sleep unless the user says otherwise — that is the product's
    /// difference from the blunt tools — and a first-run page that talked a user
    /// into the display hold would be selling the behaviour it exists to avoid.
    static let quickStartDisplayQuestion = """
        While an agent is working, should the screen stay on? coffee-bar lets it \
        sleep unless you say otherwise.
        """

    /// The battery-floor question.
    ///
    /// It says what the number DOES, because "battery floor" names a concept
    /// this user has not met yet. The wording is the scope the two power
    /// controls share; `powerScopeNote` states the lid-closed exception where
    /// that control lives, and repeating it here would put an exception in front
    /// of a user who has not been told the rule.
    static let quickStartFloorQuestion =
        "At or below this charge on battery, coffee-bar releases its wake holds in every mode. "
        + floorSleepRule

    /// The label on the exit that records the page as shown.
    /// What holds without a question. Whoever updates sees the first run too, so it
    /// names the settings in force and not the defaults.
    var floorSentence: String {
        "On battery, coffee-bar stops at \(floorReadout)"
            + (sleepsAtFloor ? " and then puts an idle Mac to sleep, after a warning" : "") + ". "
            + (holdDisplayAwake ? "The screen stays on while the Mac is kept awake" : "The screen may sleep") + ". "
            + "Change this in Settings, under \(SettingsPage.power.title)."
    }

    static let quickStartFinishLabel = "Done"

    /// The label on the exit that records nothing.
    ///
    /// It says LATER rather than "Cancel" or "Skip", because that is what it
    /// does: the page comes back next launch. A label promising dismissal on a
    /// button that defers is a label that lies about which of the two exits the
    /// user pressed.
    static let quickStartDeferLabel = "Ask me later"

    // MARK: - Taking the helper back off (issue #71)

    /// The label on the control that removes the registered helper.
    ///
    /// Here rather than in the window, for the reason `quietOthersLabel` is:
    /// M1 design §5.4 forbids asserting on rendered AppKit text, so a label
    /// written in a `View` is one no check reads.
    ///
    /// It names the HELPER rather than "lid-closed mode", because the two are
    /// not the same thing and only one of them this button ends. Lid-closed
    /// mode still works afterwards, by the `sudo` route it always worked by.
    nonisolated static let removeHelperLabel = "Remove the helper"

    /// What a click on the arm button came to, with what the Mac says when nobody
    /// answered it.
    ///
    /// The helper of the 0.3.x images arms when it is asked, and this build does not
    /// hear it: macOS checks who sends the ANSWER. "It did not work" over a Mac that
    /// stays awake in a bag is the one thing this window must not say.
    ///
    /// `register()` leaves a job alone that is registered already, and an update of the
    /// app does not replace a helper that runs. So the way out is to take it off first,
    /// which ends the hold as well: that helper does what `revert` asks, too.
    public func afterReadingTheMac(_ outcome: HelperArmOutcome) async -> HelperArmOutcome {
        if case .armed(let seconds) = outcome {
            lidHoldEnded = nil
            lidHoldSeconds = seconds
            lidHoldDeadline = monotonicNow() + TimeInterval(seconds)
        }
        let reason: String
        switch outcome {
        case .armed, .refused: return outcome
        case .unanswered, .notStarted: reason = Self.sentence(outcome.statusLine)
        }
        let earlier = "If an earlier version of coffee-bar installed "
        switch try? await sleepHold.sleepIsDisabled() {
        case true?:
            return .refused("\(reason) But sleep is turned off on this Mac now, so it stays awake with its lid "
                            + "closed. \(earlier)the helper, choose \(Self.removeHelperLabel), which ends that too "
                            + "or says how, and arm again.")
        case false?:
            return .refused("\(reason) \(earlier)it, choose \(Self.removeHelperLabel) and arm again.")
        case nil:
            return .refused("\(reason) coffee-bar could not read whether sleep is turned off now. "
                            + "\(earlier)the helper, choose \(Self.removeHelperLabel) and arm again.")
        }
    }

    /// Arms, and registers a helper again that macOS does not start.
    ///
    /// macOS keeps the rule by which it starts a helper. The one it keeps from 0.3.x does
    /// not fit the helper of this version, so macOS refuses that. Ten seconds later it mends
    /// the rule, and uses it from the next registration on. Apple asks for a registration
    /// after every update of a helper, too.
    ///
    /// Once, because a second refusal is for the user to read. And never while sleep may be
    /// off: this helper could be the one that turns it on again.
    public func armLidHold(_ arm: () async -> HelperArmOutcome) async -> HelperArmOutcome {
        let first = await arm()
        guard first == .notStarted, (try? await sleepHold.sleepIsDisabled()) == false,
              (try? await removal.unregisterHelper()) != nil else { return await afterReadingTheMac(first) }
        return await afterReadingTheMac(await arm())
    }

    /// Why lid-closed mode could not last now, or `nil`.
    ///
    /// Asked before the helper is. The floor ends every hold, so one that starts
    /// below it is hours promised and minutes kept, with the lid shut over it.
    public func lidHoldRefusal(start: String = LidClosedHelperService.didNotStart) -> String? {
        refresh(forceAdvisory: false)
        // The helper ends a hold at a floor of its own, which no setting moves.
        let floor = max(controller.floorInForce, WatchdogPolicy.default.batteryFloorPercent)
        guard safetyCondition != .unknown, !reading.isRemembered else {
            return start + "coffee-bar cannot read the battery now, and it does not keep a Mac awake then."
        }
        if let percent = reading.percent, reading.source == .battery, percent <= floor {
            return start + "the charge is \(percent)%, and coffee-bar ends it at or below \(floor)%. "
                + "Connect the charger first."
        }
        return nil
    }

    /// That coffee-bar ended lid-closed mode by itself, and why. It stays until the
    /// mode starts again, or for a day: whoever shut the lid reads it much later.
    public private(set) var lidHoldEnded: String?
    private var lidHoldEndedAt: TimeInterval?
    /// When a hold that this app armed is over, while nothing says that it is. With a
    /// line in `lidHoldEnded` at the same time, that line is about a hold whose time
    /// was up and that did not end.
    @ObservationIgnored private var lidHoldDeadline: TimeInterval? {
        didSet { lidHoldDeadlineChanged() }
    }
    /// The store has a hold that ended while the app was closed. The first refresh takes it
    /// out: a later hold, armed with the command, would get the time of this one.
    @ObservationIgnored private var storedLidHoldIsOver = false
    /// How long that hold was when it began.
    @ObservationIgnored private var lidHoldSeconds = 0
    /// When the Mac may be asked again whether the hold is over. `pmset` runs as a child.
    private var nextLidHoldCheck: TimeInterval = 0

    /// What is left of a lid hold that this app armed. `nil` while there is none.
    public private(set) var lidHoldLeft: LidHoldLeft?

    /// Whether sleep is switched off for the whole Mac, by whomever. `nil` when macOS does
    /// not say.
    public private(set) var sleepIsOff: Bool?

    private func readSleep() {
        let isOff = machine.sleepDisabled()
        if isOff != sleepIsOff { sleepIsOff = isOff }
    }

    /// The page that the settings window shows. Whoever opens the window sets it first.
    var settingsPage = SettingsPage.general

    /// What the last click that asked the helper came to. In the model and not in a view,
    /// because the panel and the window both ask, and an open window went on saying
    /// "armed" after the panel had ended the mode. `nil` once there is newer news.
    public private(set) var helperLine: String?
    /// Whether sleep was off when `helperLine` and `lidHoldEnded` were written. They speak
    /// of the present ("the Mac sleeps when you close the lid"), so each is gone once the
    /// Mac says otherwise. `nil` for a line about the past, which stays true.
    @ObservationIgnored private var helperLineSleepIsOff: Bool?
    @ObservationIgnored private var newsSleepIsOff: Bool?
    /// While the helper is asked. Every control that asks it is disabled then.
    public private(set) var helperIsBusy = false

    /// Asks the helper for one thing and keeps the line that came of it.
    ///
    /// One at a time: to arm and to take the helper off are opposite requests, and a
    /// second click would wait behind an approval that nobody has given yet. The time left
    /// stays as it is meanwhile, on the screen and in the store, because a hold is on until
    /// the helper says that it is over.
    public func askHelper(_ work: () async -> String) async {
        guard !helperIsBusy else { return }
        helperIsBusy = true
        let line = await work()
        helperLineSleepIsOff = try? await sleepHold.sleepIsDisabled()
        // The panel shows the news as well, and once is enough.
        helperLine = line == lidHoldEnded ? nil : line
        helperIsBusy = false
        lidHoldDeadlineChanged()
    }

    private func dropLinesThatAreNoLongerTrue() {
        guard !helperIsBusy, let isOff = machine.sleepDisabled() else { return }
        if helperLine != nil, helperLineSleepIsOff == !isOff { helperLine = nil }
        if lidHoldEnded != nil, newsSleepIsOff == !isOff { lidHoldEnded = nil }
    }

    /// Stores the end of a hold that the helper is about to arm. When the app is closed
    /// before the answer, the next launch knows that hold and not the one before it. What
    /// is true then `askHelper` stores at its end.
    private func storeTheHoldToCome() {
        let seconds = holdInForce
        settings.setLidHold((monotonicNow() + TimeInterval(seconds), seconds), inBoot: bootSession())
    }

    private func lidHoldDeadlineChanged() {
        guard !helperIsBusy else { return }
        readSleep()
        settings.setLidHold(lidHoldDeadline.map { ($0, lidHoldSeconds) }, inBoot: bootSession())
        showLidHoldLeft()
    }

    private func showLidHoldLeft() {
        guard !helperIsBusy else { return }
        let left = lidHoldDeadline.map { $0 - monotonicNow() } ?? 0
        guard left > 0, lidHoldEnded == nil else {
            if lidHoldLeft != nil { lidHoldLeft = nil }
            return
        }
        // Whole minutes, rounded up: somebody who reads "0 minutes" has no time to act.
        let minutes = Int((left / 60).rounded(.up))
        lidHoldLeft = LidHoldLeft(
            share: min(1, left / TimeInterval(lidHoldSeconds)),
            text: "\(Self.holdLabel(for: minutes * 60)) left, "
                + "until \(ClockTime.text(now().addingTimeInterval(left)))",
            short: LengthOfTime.short(minutes * 60))
    }

    /// The label of the control that ends a running hold and starts it again. It names the
    /// time, because the slider that sets it is in another window than the panel, and in
    /// short, because the panel is narrow.
    var restartLidHoldLabel: String {
        "Start again (\(LengthOfTime.short(holdInForce)))"
    }

    /// Starts lid-closed mode when it can last, and answers with the line to show.
    public func startLidHold(_ arm: () async -> HelperArmOutcome) async -> String {
        if let refusal = lidHoldRefusal() { return refusal }
        storeTheHoldToCome()
        return await armLidHold(arm).statusLine
    }

    /// Ends lid-closed mode and arms it again, and answers with the line to show.
    ///
    /// In two steps, because the helper refuses to arm what is armed. It notes the
    /// setting that it finds and puts that back, so nothing arms before sleep is on. A
    /// hold that could not start again is not ended either.
    ///
    /// When the second step fails, the Mac sleeps with its lid closed, and nobody asked
    /// for that. So it is news like a hold that ended by itself, and stays on both surfaces.
    public func restartLidHold(_ arm: () async -> HelperArmOutcome) async -> String {
        let start = "Lid-closed mode did not start again"
        if let refusal = lidHoldRefusal(start: start + ": ") { return refusal }
        let ended = await endLidHold()
        let stillOff = try? await sleepHold.sleepIsDisabled()
        guard stillOff == false else {
            // Still on, as far as anybody knows.
            guard lidHoldDeadline == nil else { return ended }
            let news = start + ". " + ended
            announce(news, whileSleepIsOff: stillOff)
            return news
        }
        // Read again: the end took its time, and the charger can be gone by now.
        var news = lidHoldRefusal(start: start + ": ") ?? ""
        if news.isEmpty {
            storeTheHoldToCome()
            let outcome = await armLidHold(arm)
            if case .armed = outcome { return outcome.statusLine }
            var reason = Self.sentence(outcome.statusLine)
            if reason.hasPrefix(LidClosedHelperService.didNotStart) {
                reason.removeFirst(LidClosedHelperService.didNotStart.count)
            }
            news = start + ": " + reason
        }
        let isOff = try? await sleepHold.sleepIsDisabled()
        if isOff == false { news += " The old hold is over, and the Mac sleeps when you close the lid." }
        announce(news, whileSleepIsOff: isOff)
        return news
    }

    /// The label of the control that ends lid-closed mode and keeps the helper.
    nonisolated static let endLidHoldLabel = "End lid-closed mode"

    /// Ends lid-closed mode, and answers with the line the window shows.
    ///
    /// The Mac has the last word and not the answer: a helper that refuses can have
    /// turned sleep on, and one that agrees can leave a setting that is not its own.
    public func endLidHold() async -> String {
        let outcome = await endingLidHold { await removal.revert() }
        let sleepIsOff = try? await sleepHold.sleepIsDisabled()
        let unread = "coffee-bar could not read whether sleep is still turned off."
        switch outcome {
        case .reverted(let wasArmed):
            let line = wasArmed ? "Lid-closed mode has ended" : "Lid-closed mode was not on"
            switch sleepIsOff {
            case false?: return line + (wasArmed ? ". The Mac sleeps when you close the lid." : ".")
            case true?:
                return line + ", but sleep is still turned off on this Mac. Something else did that. "
                    + Self.turnSleepOn
            case nil: return line + ", but " + unread
            }
        case .refused(let given), .unanswered(let given):
            let reason = Self.sentence(given)
            switch sleepIsOff {
            case false?:
                forgetLidHold()
                return "The Mac sleeps when you close the lid. But the helper did not confirm it: \(reason)"
            case true?: return "Lid-closed mode did not end: \(reason) Try again. \(Self.turnSleepOn)"
            case nil: return "Lid-closed mode did not end: \(reason) \(unread)"
            }
        }
    }

    /// `revert`, asked by the user. What they end is no news to them, also while the
    /// answer is on its way.
    private func endingLidHold(_ revert: () async -> HelperRevertOutcome) async -> HelperRevertOutcome {
        let (deadline, line) = (lidHoldDeadline, lidHoldEnded)
        lidHoldDeadline = nil
        let outcome = await revert()
        // A line that came meanwhile is news all the same.
        if lidHoldEnded == line { lidHoldDeadline = deadline }
        if case .reverted = outcome { forgetLidHold() }
        return outcome
    }

    /// The user ended the hold, so nothing about it is news any more.
    private func forgetLidHold() {
        guard lidHoldDeadline != nil else { return }
        lidHoldDeadline = nil
        lidHoldEnded = nil
    }

    /// Notices a lid hold that ended without this app. The Mac says that it did, and
    /// nothing says why. The registry is a cheap question, so before the time is up it
    /// decides whether to ask `pmset`.
    private func noticeEndOfLidHold() {
        let now = monotonicNow()
        guard let deadline = lidHoldDeadline, now >= nextLidHoldCheck,
              now >= deadline || machine.sleepDisabled() == false else { return }
        nextLidHoldCheck = now + 30
        Task { [weak self, sleepHold] in
            let isOff = try? await sleepHold.sleepIsDisabled()
            guard let self, lidHoldDeadline == deadline else { return }
            if isOff == false { return announce(Self.lidHoldIsOver) }
            // The helper looks every few seconds, so it gets a minute.
            guard monotonicNow() >= deadline + 60 else { return }
            let line = "The time of lid-closed mode was up, but " + (isOff == nil
                ? "coffee-bar could not read whether sleep is still turned off."
                : "sleep stayed turned off on this Mac. " + Self.turnSleepOn)
            // The deadline stays, so the Mac is asked until this is no longer true.
            if lidHoldEnded == nil { lidHoldEndedAt = monotonicNow() }
            if lidHoldEnded != line { helperLine = nil }
            lidHoldEnded = line
            newsSleepIsOff = nil
        }
    }

    private nonisolated static let lidHoldIsOver = "Lid-closed mode has ended. It ends when its time is up, "
        + "when the battery runs low or cannot be read, when the Mac gets too hot, and when somebody turns "
        + "sleep on again."

    nonisolated static let turnSleepOn = "To turn sleep on again: sudo pmset -a disablesleep 0"

    /// `reason` with one full stop. The helper and macOS do not agree on whether
    /// they send one.
    private nonisolated static func sentence(_ reason: String) -> String {
        reason.hasSuffix(".") ? reason : reason + "."
    }

    /// What the user is told when the HELPER refused to end its hold.
    ///
    /// The helper's own words are carried through, for the reason
    /// `HelperArmOutcome.statusLine` passes a refusal through verbatim: the
    /// sentence is about a machine this process cannot inspect, and a house
    /// phrasing throws away the only thing that says what to fix.
    static func revertRefusedRefusal(_ reason: String) -> String {
        "coffee-bar did not remove the helper, because the helper could not end "
        + "its hold. Removing it now would leave the sleep setting where it is "
        + "with nothing on this Mac able to put it back. \(reason)"
    }

    /// What the user is told when the helper gave no answer and sleep is still off.
    ///
    /// It does not say who turned sleep off, because nobody knows: an answer that was
    /// not heard says nothing about a hold, and the user can have done it by hand. It does
    /// not say that waiting helps either. A helper of 0.3.x that was armed twice restores
    /// "off", and then nothing on this Mac turns sleep on again.
    static func unansweredWhileHeldRefusal(_ reason: String) -> String {
        "coffee-bar asked the helper to end lid-closed mode, but sleep is still turned off "
        + "on this Mac, so it did not remove the helper. Turn sleep on again with "
        + "`sudo pmset -a disablesleep 0`, and remove the helper then. \(reason)"
    }

    /// What the user is told when the machine is still held.
    ///
    /// It names `SleepDisabled` because the user's next action depends on
    /// knowing WHICH thing is still set: this is the setting `pmset -g` prints
    /// and the one a hold puts there. A house sentence like "removal failed"
    /// leaves them with a Mac that will not sleep and nothing to search for.
    ///
    /// The state it describes is a helper that REPORTED success over a machine
    /// that disagrees, which is why the sentence does not tell the user to end
    /// a hold: the hold this helper knows about has already been ended.
    static let sleepStillHeldRefusal =
        "coffee-bar did not remove the helper: it reported the hold ended, but "
        + "this Mac's SleepDisabled setting is still on. Something other than "
        + "this helper is holding it, and removing the helper would leave "
        + "nothing able to put it back."

    /// What the user is told when the reading itself failed.
    ///
    /// A DIFFERENT sentence from the one above, and the difference is the whole
    /// of it. "The flag is still set" points at another holder; "the flag could
    /// not be read" points at this Mac's power settings, and a hold may not be
    /// involved at all. One message for both sends half of them after the wrong
    /// fault.
    static func sleepUnreadableRefusal(_ error: any Error) -> String {
        "coffee-bar could not read this Mac's SleepDisabled setting, so it did "
        + "not remove the helper: an unread setting is not evidence the machine "
        + "is free. \(error.localizedDescription)"
    }

    /// What the user is told when there was nothing registered to remove.
    static let nothingRegisteredRefusal =
        "macOS is not running a helper registered by this copy of coffee-bar, "
        + "so there is nothing here to remove."

    /// Ends the helper's hold, confirms this Mac can sleep, and only then asks
    /// macOS to stop running the helper.
    ///
    /// **THE ORDER IS THE SAFETY PROPERTY.** Unregister first and the daemon
    /// that owns `SleepDisabled` is gone while the flag is still set: the state
    /// `GuardedJournalReader` describes as an open-ended hold, with the one
    /// thing that could end it removed. The machine cannot sleep, the journal
    /// says nothing about why, and the only route back is a root shell.
    /// `theHelperIsUnregisteredOnlyAfterTheHoldIsRevertedAndTheFlagIsReadClear`
    /// asserts the three steps as one sequence, because "each of them happened"
    /// is green over the reversal.
    ///
    /// **The HELPER reverts, and not this process, because only the helper
    /// can.** `SleepDisabled` is a system-wide setting written by root through
    /// `pmset`. `AssertionHolding` is the IOKit assertion THIS process holds and
    /// is a different mechanism entirely: releasing it clears no flag, so a
    /// sequence built on it could never verify anything while a hold was in
    /// force and would refuse instead of removing. The app's own assertion is
    /// deliberately untouched here — whether coffee-bar holds sleep for a
    /// working agent has nothing to do with whether the privileged helper is
    /// installed, `refresh()` owns that decision, and
    /// `theRemovalLeavesTheAppsOwnAssertionAlone` holds the line.
    ///
    /// **A revert the helper REFUSED aborts, and this is the case with teeth.**
    /// The helper is the only thing on the machine that can put the setting
    /// back. Carrying on to the unregister after it has said no deletes exactly
    /// that.
    ///
    /// **A helper that gives NO answer does not abort by itself.** The helper of the
    /// 0.3.x images runs on after an update and this build does not trust its answers.
    /// What decides then is the machine: with sleep not disabled there is no hold to
    /// lose, and removing it is what lets the button install the helper of this version.
    ///
    /// **The verification READS THE MACHINE**, rather than believing the reply.
    /// The helper reports what it thinks it did, across a process boundary,
    /// about a setting this process cannot write. A reply saying the hold ended
    /// over a flag that is still set means something else is holding it.
    ///
    /// **A read that FAILED aborts too.** A `try?` here would turn "I could not
    /// find out" into "there is nothing holding it" and unregister anyway.
    /// `PmsetSleepDisabledController` refuses that collapse one layer down for
    /// the same reason: it throws on a value it cannot interpret rather than
    /// reporting the flag unset.
    ///
    /// **Nothing is touched when there is nothing to remove.** The window offers
    /// this control only while a helper is registered, but a click can still
    /// arrive against a stale render, and opening a channel to a root daemon
    /// that is not there is not something to do on the strength of a stale
    /// value.
    @discardableResult
    public func removeRegisteredHelper() async -> HelperRemovalOutcome {
        // ASKED afresh rather than read off `registeredHelperIsActive`, which
        // is only written in `refresh()` and can be up to 30 seconds old. The
        // stored value drives the WINDOW; this decides whether to act.
        guard registration.registeredHelperIsActive() else {
            return .refused(Self.nothingRegisteredRefusal)
        }

        var noAnswer: String?
        switch await endingLidHold({ await removal.revert() }) {
        case .refused(let reason): return .refused(Self.revertRefusedRefusal(reason))
        case .unanswered(let reason): noAnswer = reason
        case .reverted: break
        }

        do {
            // AWAITED, not merely called. The read forks `/usr/bin/pmset` and
            // waits for it, and this body runs on the main actor: a synchronous
            // read here freezes the window for as long as the child takes,
            // bounded at 30 seconds rather than at the 10 ms it usually is. The
            // `await` releases the actor and the ORDER survives it untouched,
            // because the unregister below cannot start until this has answered.
            if try await sleepHold.sleepIsDisabled() {
                return .refused(noAnswer.map(Self.unansweredWhileHeldRefusal) ?? Self.sleepStillHeldRefusal)
            }
        } catch {
            return .refused(Self.sleepUnreadableRefusal(error))
        }
        // The hold is over, also when the helper did not answer.
        forgetLidHold()

        do {
            try await removal.unregisterHelper()
        } catch {
            // VERBATIM, for the reason `HelperArmOutcome.statusLine` passes a
            // refusal through: macOS answers `kSMErrorJobNotFound` for a job
            // already gone and something else entirely for a `launchd` that
            // declined, and those need different things from the user.
            return .refused("macOS did not remove the helper: \(error.localizedDescription)")
        }

        // Re-read rather than assumed, and NOT before the line above. A model
        // that set this to `false` on the strength of its own call would hide
        // the only control that could try again, after an unregister that
        // failed. Asking macOS is also what makes the control disappear without
        // waiting for the next 30-second tick.
        registeredHelperIsActive = registration.registeredHelperIsActive()
        return .removed
    }

    // MARK: - Is there a newer coffee-bar? (issue #29)

    /// What the last check concluded, or `nil` when none has run.
    ///
    /// **`nil` is not "up to date"**, and keeping the two apart is the whole of
    /// the state. A window that said "up to date" before any check had run would
    /// be stating a fact nobody had established — and it would keep saying it
    /// for a user whose checks have been failing since the day they installed.
    public private(set) var updateVerdict: UpdateVerdict?

    /// When coffee-bar last ASKED, whatever came back.
    ///
    /// The ATTEMPT and not the last success, deliberately. It is what bounds the
    /// one outbound request this application makes, so a run of failures must
    /// not turn into a request on every tick. `updateStatusLine` says what the
    /// attempt concluded, separately and beside it, so the pair cannot read as a
    /// check that worked.
    public private(set) var lastUpdateCheck: Date?

    /// What the window says about the last check.
    ///
    /// THREE states and not two, and the missing third was issue #147. A model
    /// with no verdict but a stamp HAS looked, so saying it has not, directly
    /// above the time it did, is a window contradicting itself in two lines a
    /// user reads as one. It says what it actually knows instead.
    ///
    /// It still refuses to say "up to date" in that state, which is the whole of
    /// `UpdateCheck.neverCheckedLine`'s argument carried into the new case:
    /// silence read as good news is how a check broken for a year goes
    /// unnoticed, and a missing verdict is silence.
    public var updateStatusLine: String {
        guard let updateVerdict else {
            return lastUpdateCheck == nil
                ? UpdateCheck.neverCheckedLine
                : UpdateCheck.verdictNotRecordedLine
        }
        return UpdateCheck.sentence(for: updateVerdict)
    }

    /// When the window says that was.
    /// The version that is out and newer than this one, where a check has found one.
    var newerVersion: String? {
        guard case .updateAvailable(let version) = updateVerdict else { return nil }
        return version
    }

    public var lastUpdateCheckLine: String { UpdateCheck.lastCheckLine(lastUpdateCheck) }

    /// Looks for a newer published version, whatever the interval says.
    ///
    /// This is the Check now button. It ignores `UpdateCheck.interval` on
    /// purpose: the user asked, and a press that silently did nothing because
    /// the last check was an hour ago is a button lying about having a job.
    ///
    /// **A build with no usable stamp does not post at all.** The request is the
    /// thing this feature spends, and there is nothing to learn from an answer
    /// that cannot be compared to anything — so the refusal happens BEFORE the
    /// fetch rather than after it. `anUnstampedBuildNeverPostsAtAll` measures
    /// that on the fetcher's own call count, because a model that fetched and
    /// then declined to compare would look identical in the window.
    ///
    /// `version` is a parameter with the bundle read at its DEFAULT, which is
    /// the same split `startMonitoring(version:)` uses: the model stays pure and
    /// a check can hand in a stamp of its own.
    ///
    /// **It replaces the bundle with nothing and downloads no release.** The
    /// entire effect is `updateVerdict` and `lastUpdateCheck`, and the two
    /// settings keys those two are read back from at the next launch.
    public func checkForUpdates(
        version: String = AppVersion.display(from: Bundle.main.infoDictionary)
    ) async {
        guard UpdateCheck.releaseCore(of: version) != nil else {
            updateVerdict = .cannotCompare(UpdateCheck.unstampedLine)
            return
        }

        // Stamped BEFORE the request rather than after it, so a check that
        // takes the whole timeout records when it started. The alternative
        // drifts the interval outward by however long the network took.
        let attempted = now()

        // What the check concluded, in the form that survives a quit, decided
        // HERE where the cause is still in hand. Deriving it afterwards from the
        // sentence the verdict carries would mean matching prose, and the prose
        // is the thing this whole shape exists to keep out of the store.
        let concluded: UpdateCheck.StoredVerdict

        do {
            let fetched = try await updates.fetch()
            switch UpdateCheck.manifest(from: fetched.body, statusCode: fetched.statusCode) {
            case .success(let manifest):
                switch UpdateCheck.compare(running: version, published: manifest.version) {
                case .upToDate:
                    concluded = .upToDate
                case .updateAvailable(let published):
                    concluded = .updateAvailable(published)
                case .cannotCompare:
                    // `compare` refuses one of two stamps, and the running one
                    // parsed at the guard above, so the published one is what it
                    // could not read.
                    concluded = .refused(.unreadable)
                }
            case .failure(let refusal):
                concluded = .refused(refusal)
            }
        } catch {
            // Every transport failure reads the same to a user: it did not
            // happen. The error's own text is a `URLError` code that names a
            // library rather than a thing to do about it.
            concluded = .unreachable
        }

        updateVerdict = UpdateCheck.verdict(of: concluded)

        lastUpdateCheck = attempted
        settings.setInteger(Int(attempted.timeIntervalSince1970),
                            forKey: SettingsKey.lastUpdateCheck)
        // Written WITH the stamp and never without it. The pair is the fix for
        // issue #147: a stamp that outlives its verdict is what put "has not
        // looked yet" above "Last checked".
        settings.setStringArray(UpdateCheck.fields(of: concluded),
                                forKey: SettingsKey.lastUpdateVerdict)
    }

    /// Looks for a newer published version only if the stated interval has run
    /// out.
    ///
    /// This is the automatic half, and `main.swift` calls it once at launch.
    /// There is no timer: a check that fires while the app sits in the menu bar
    /// for a week is a request the user is not present for, and the interval is
    /// enforced across launches by the stored stamp rather than by a ticker this
    /// process holds.
    public func checkForUpdatesIfDue(
        version: String = AppVersion.display(from: Bundle.main.infoDictionary)
    ) async {
        guard UpdateCheck.isDue(lastChecked: lastUpdateCheck, now: now()) else { return }
        await checkForUpdates(version: version)
    }

    /// Undoes every demotion the journal records. Call it at launch and on a
    /// clean exit.
    ///
    /// Both are the same operation, because the journal is what says which
    /// processes to put back and it outlives whatever wrote it. `main.swift`
    /// calls this once from `App.init()` and again from
    /// `NSApplication.willTerminateNotification`.
    ///
    /// Does nothing when no governance was supplied, which is the state every
    /// check in this package runs in.
    public func restoreDemotedProcesses() {
        governance?.restoreEverythingDemoted()
    }

    /// Whether the panel offers to quit apps. The icon shows it.
    public var hasOffer: Bool { room?.hasOffer == true }

    /// The user went to another app.
    public func applicationCameToFront(_ pid: pid_t) {
        governance?.applicationCameToFront(pid)
        room?.applicationCameToFront(pid)
    }

    /// Re-samples power, retires silent sessions, and reconciles the assertion.
    /// Safe to call on a timer.
    ///
    /// Expiry happens HERE and not in `ingest`, and design §5 is why: the stale
    /// timeout is a SAFETY property, so it has to be evaluated on a TIMER. A
    /// crashed agent sends no further event, so an expiry that runs only on the
    /// next event never runs at all and the Mac stays awake until the user
    /// reboots.
    public func refresh() {
        refresh(forceAdvisory: true)
    }

    private func isGone(_ process: ProcIdentity) -> Bool {
        guard let found = processes.identity(of: process.pid) else {
            // One that became another user's, as with `exec sudo`, is there and
            // cannot be identified.
            return processes.snapshot(of: process.pid) == nil
        }
        return found != process
    }

    private func refresh(forceAdvisory: Bool) {
        if let deadline = manualHoldDeadline {
            let remaining = deadline - monotonicNow()
            if remaining <= 0 {
                clearManualHold(restoringIntent: true)
            } else {
                manualHoldRemaining = remaining
            }
        }
        if storedLidHoldIsOver {
            storedLidHoldIsOver = false
            lidHoldDeadlineChanged()
        }
        readSleep()
        showLidHoldLeft()
        dropLinesThatAreNoLongerTrue()
        reading = reader.read()
        let moment = Moment(date: now(), awake: awakeNow())
        let conditions = HoldConditions(
            awake: moment.awake, powerSource: reading.source,
            secondsSinceInput: floorSleep?.input.secondsSinceInput(),
            interruptsReported: interruptsReported, limits: policy)
        sessions = SessionHub.ending(sessions, at: moment, isGone: isGone)
        sessions = SessionHub.expiring(sessions, at: moment, under: conditions)
        holds = SessionHub.holds(sessions, under: conditions)
        requests.expire(at: monotonicNow(), isGone: isGone)
        if controller.standingIntent == .stop { requests.endAll() }

        // Timer ticks and user actions refresh these advisories. The user’s recovery path is
        // to paste the snippet back, and this app runs for days. It re-reads
        // every TOOL's file for the same reason, and because a user who
        // installs Cursor while the app runs must not wait for a relaunch.
        //
        // The selection WIDENS this read and never narrows it (issue #51): a
        // tool the user says they run is read whether or not its file is there,
        // because that user is mid-setup. An unset selection falls back to
        // `assumedAgentTools`, which is what makes a user who has never opened
        // Preferences see exactly what they saw before the key existed.
        if forceAdvisory || !hasAdvisorySnapshot {
            var found = health.statuses(advising: selectedAgentTools ?? Self.assumedAgentTools)
            // Whoever set up another agent, and never chose, need not have Claude Code.
            if selectedAgentTools == nil,
               found.contains(where: { !Self.assumedAgentTools.contains($0.key) && $0.value == .wired }) {
                found = health.statuses(advising: [])
            }
            hookHealths = found
            // A file that cannot be read keeps the last answer. Another program
            // may be half way through writing it.
            if let reported = health.reportsInterrupts() {
                interruptsReported = reported ? [.claudeCode] : []
            }
        // Re-read with the health snapshot, for the reason above and one
        // of its own: the user's recovery path here is to paste the install
        // command the advisory carries, and a state frozen at launch would keep
        // reporting an old root binary after it had been replaced. Issue #81's
        // whole point is that the app tells the user something they can act on,
        // so the advisory has to clear without a relaunch.
            helperState = helper.state()
        // Asked on the same tick as the line above, deliberately. The two answer
        // one question between them — is the root binary this Mac runs the one
        // this build ships — and a pair sampled at different moments can be read
        // together as a state the machine was never in.
        //
        // Issue #71c is what put it here. It is a launchd query, off the render
        // path, which is where `PreferencesView` will not put it.
        //
        // Measured (#71e), it also used to be a read of this process's own
        // signature — 4.97 ms of the 5.84 ms this line held the main actor for,
        // and this used to run on every hook event. Issue #71h left the launchd query
        // where it is and remembers the signature for the life of the process,
        // because a process cannot change its own signature and the registration
        // is exactly what CAN change — which is what #71c needed fresh.
            registeredHelperIsActive = registration.registeredHelperIsActive()
            hasAdvisorySnapshot = true
        }
        // ASKED, not remembered. The bind is asynchronous, so a `start()` that
        // returned cleanly is not proof the socket is serving, and `stop()`
        // takes it away again.
        ingestListening = listener.isReady
        keepListening()
        // `isServing` still holds the previous reconcile's ACTUAL result here,
        // because it is only reassigned below — and that is exactly the fact the
        // controller needs. It decides what should happen; IOKit decided what
        // did. A `.serve` whose `acquire()` was refused must never be reported
        // as a released hold.
        let state = controller.evaluate(powerSource: reading.source,
                                        batteryPercent: reading.percent,
                                        holds: holds,
                                        leases: requests.leases.count,
                                        batteryFloorPercent: batteryFloorPercentStorage,
                                        holdDisplayAwake: holdDisplayAwakeStorage,
                                        assertionIsHeld: isServing)
        if state.suppression != nil { clearManualHold(restoringIntent: false) }
        // Over, and not only suspended. Unknown power ends none of them: it can
        // last for one reading.
        if case .batteryFloor = state.suppression { requests.endAll() }
        attention = AttentionList.rows(from: sessions)
        sessionRows = SessionRow.rows(of: sessions, holds: holds)
        desired = state
        // `controller.floorInForce`, never `batteryFloorPercentStorage`. The
        // stored setting is UNBOUNDED, so passing it here printed "at or below
        // 1000%" beside a decision made on 100, and dropped the reason entirely
        // for a stored 0 — leaving a refused On click to snap back to Auto in
        // silence. The controller reports the floor the broker was actually
        // given.
        suppression = Self.reason(controller.lastSuppression, stillTrueOf: reading,
                                  underFloor: controller.floorInForce)
        // Gated on the FILTERED value above, not on the controller alone, so the
        // claim dies with the sentence that explains it. A recovery above the
        // floor drops both together —
        // `theRefusalSentenceGoesWhenTheBatteryRecovers` measures that.
        //
        // This gate HIDES a stale claim; it does not end one, and audit finding
        // 2 is the difference. The controller kept a cancel that no suppression
        // followed, this line hid it while the battery was above the floor, and
        // the next drain handed the same record back — so the record's own
        // lifetime had to be fixed in `HoldController.evaluate`. The gate stays:
        // it is what keeps the claim and the sentence from ever appearing apart,
        // and two independent mechanisms are what
        // `aRefusalFromAnEarlierDrainNeverReturnsAtALaterOne` asserts on
        // separately, one on the state and one on the wording.
        cancelledServe = suppression == nil ? nil : controller.cancelledServe

        // The DECISION reaches IOKit, never the setting. `state` has already
        // been weighed against the off switch and the battery floor, so this
        // line cannot pin the screen awake behind the decision's back — which
        // is the blind spot every §6.1 guard rests on.
        reconcileSafety()
        if state.idleSleepAssertion {
            isServing = holder.acquire(displaySleep: state.displaySleepAssertion)
        } else {
            // At the floor too, while the helper is still answering. Its hold and
            // this one are separate, and this one is ours to drop now.
            holder.release()
            isServing = false
        }
        drawSessions(at: moment.date)

        // Process demotion, AFTER the assertion is reconciled. The two are
        // independent — the trigger below weighs neither `intent` nor the
        // battery floor — and the assertion is the one the user is watching, so
        // it is not made to wait behind a walk over every running application.
        //
        // The demotable set is re-read on EVERY pass, unlike the three settings
        // seeded in `init`. Those three are bound to panel controls, and
        // re-reading would move a control under the user; this one has no
        // control at all — `docs/` gives the `defaults write` command — so a
        // read taken once in `init` would mean the user's edit did nothing until
        // they relaunched the app.
        //
        // `working` and `sessions` are the arrays `evaluate` was handed above,
        // never a second source. The count is the trigger's second condition;
        // the pids are a deny rule, for the agents whose hook names its process
        // and for the work that a request names.
        let agents = Set(sessions.compactMap(\.process?.pid) + requests.leases.compactMap(\.process?.pid))
        // Somebody who asks works, also where no hook reports it.
        let atWork = working.count + requests.leases.count
        governance?.reconcile(
            onBattery: reading.source == .battery,
            workingAgentCount: atWork,
            protectedAgentPIDs: agents,
            listed: Set(settings.listedApplications()),
            demotableNames: settings.demotableProcessNames(),
            quietEverythingElse: quietEverythingElseStorage)
        room?.tick(isNeeded: atWork > 0, pressure: machine.pressure(), agents: agents)

        // The clock that counts sleep, and not `moment.awake`: what the battery
        // loses while the Mac sleeps belongs to nobody's work.
        if forceAdvisory { readSetUps() }
        tokens?.tick(sessions: sessions, working: Set(working.map(\.id)),
                     source: reading.source, at: monotonicNow())
    }

    /// The battery floor, in two halves that must not be confused.
    ///
    /// RELEASING what coffee-bar holds happens at once, whoever is at the Mac:
    /// the floor is absolute. SLEEPING the Mac reaches every other program, so
    /// `FloorSleepGate` decides it. Unknown power releases and never sleeps.
    private func reconcileSafety() {
        guard floorSleep != nil else { return }
        if lidHoldEnded != nil, let ended = lidHoldEndedAt, monotonicNow() - ended > 86_400 {
            lidHoldEnded = nil
            lidHoldDeadline = nil
        }
        let floor = reading.source == .battery && reading.percent.map { $0 <= controller.floorInForce } == true
        let condition: SafetyCondition = floor ? .floor : (reading.isKnown ? .normal : .unknown)
        if condition != safetyCondition {
            safetyCondition = condition
            safetyAttempt = nil
            safetyRevertWaiting = false
            lastSafetyAttempt = nil
            holdsReleased = false
        }
        if condition != .floor {
            floorGate.end()
            hideFloorWarning()
            sleepError = nil
        }
        noticeEndOfLidHold()
        guard condition != .normal else {
            releaseError = nil
            sleepIsOffWithoutHelper = false
            return
        }
        releaseLidHold()
        considerFloorSleep()
    }

    /// Asks the helper to end its hold, with a bounded wait and bounded retries:
    /// after 60 s when it refused or did not answer, after 300 s when it agreed.
    private func releaseLidHold() {
        guard !safetyRevertWaiting else { return }
        let time = monotonicNow()
        let isFirst = lastSafetyAttempt == nil
        if let lastSafetyAttempt, time - lastSafetyAttempt < (holdsReleased ? 300 : 60) { return }
        lastSafetyAttempt = time
        let attempt = UUID()
        safetyAttempt = attempt
        safetyRevertsInFlight += 1
        if safetyRevertsInFlight > 2 {
            finishSafetyRevert(.refused("The lid hold did not respond."), attempt: attempt)
            return
        }
        // No helper, so nothing to ask and nothing that failed. That is every
        // unsigned build. But sleep can still be off: a hold armed with the
        // command, which has its own watchdog, or one whose helper was switched
        // off under Login Items, which has nobody.
        guard registration.registeredHelperIsActive() else {
            finishSafetyRevert(.reverted(wasArmed: false), attempt: attempt)
            Task { [weak self, sleepHold] in
                let isOff = (try? await sleepHold.sleepIsDisabled()) == true
                guard let self else { return }
                sleepIsOffWithoutHelper = isOff && safetyCondition != .normal
            }
            return
        }
        sleepIsOffWithoutHelper = false
        let ended = "coffee-bar ended lid-closed mode" + (safetyCondition == .floor
            ? " at \(reading.percent ?? 0)%." : ", because it cannot read the battery.")
        // Only the first answer is worth waiting for. A retry falls due as the
        // countdown ends, and must not hold it at its last second.
        safetyRevertWaiting = safetyCondition == .floor && isFirst
        Task { [weak self, removal] in
            let outcome = await removal.revert()
            // Whatever became of this attempt meanwhile: the hold is gone. The helper
            // has a floor of its own and looks more often, so it is mostly the one that
            // ended it, and has nothing left to end when it is asked.
            // Unless its time was up and sleep stayed off, which the panel says already.
            let isExpected = self?.lidHoldDeadline != nil && self?.lidHoldEnded == nil
            if case .reverted(let wasArmed) = outcome, wasArmed || isExpected {
                self?.announce(wasArmed ? ended : Self.lidHoldIsOver)
            }
            self?.finishSafetyRevert(outcome, attempt: attempt)
            // A refresh, so what follows the answer uses the power there is now
            // and not the power there was when the question was asked.
            self?.refresh(forceAdvisory: false)
        }
        Task { [weak self, safetyTimeout, safetyTimeoutWait] in
            if let safetyTimeoutWait {
                await safetyTimeoutWait()
            } else {
                try? await Task.sleep(for: .seconds(safetyTimeout))
            }
            self?.safetyRevertTimedOut(attempt: attempt)
            self?.refresh(forceAdvisory: false)
        }
    }

    private func announce(_ ended: String, whileSleepIsOff: Bool? = nil) {
        lidHoldEnded = ended
        newsSleepIsOff = whileSleepIsOff
        lidHoldEndedAt = monotonicNow()
        lidHoldDeadline = nil
        helperLine = nil
    }

    private func finishSafetyRevert(_ outcome: HelperRevertOutcome, attempt: UUID, timedOut: Bool = false) {
        defer { onSafetyCompletion?() }
        if !timedOut { safetyRevertsInFlight -= 1 }
        guard safetyAttempt == attempt else { return }
        safetyAttempt = nil
        safetyRevertWaiting = false
        lastSafetyAttempt = monotonicNow()
        switch outcome {
        case .refused(let reason), .unanswered(let reason):
            releaseError = reason
            holdsReleased = false
        case .reverted:
            releaseError = nil
            holdsReleased = true
        }
    }

    private func safetyRevertTimedOut(attempt: UUID) {
        guard safetyAttempt == attempt, safetyRevertsInFlight > 0 else { return }
        finishSafetyRevert(.refused("The lid hold did not respond."), attempt: attempt, timedOut: true)
    }

    /// The other half: waits for the lid hold, then does what the gate says.
    /// Only `reconcileSafety` calls it, straight after a power reading.
    private func considerFloorSleep() {
        guard let floorSleep, safetyCondition == .floor, !safetyRevertWaiting else { return }
        // Off leaves the Mac alone. But an On that the floor ENDED can land on Off,
        // and nobody chose that for a Mac kept awake until now. One that the floor
        // refused kept nothing awake.
        var wasServing = false
        if case .released = controller.cancelledServe { wasServing = true }
        guard sleepsAtFloorStorage, controller.intent != .stop || wasServing else {
            floorGate.end()
            hideFloorWarning()
            sleepError = nil
            return
        }
        // The countdown is there to be stopped by a charger, and this reading would
        // not show one. The next real one goes on with it.
        guard !reading.isRemembered else { return }
        switch floorGate.evaluate(now: monotonicNow(), inputAge: floorSleep.input.secondsSinceInput()) {
        case .wait:
            hideFloorWarning()
        case .warn(let remaining):
            showFloorWarning(remaining: remaining)
        case .cancelled(let closesIn):
            showFloorWarning(remaining: closesIn, isCancelled: true)
        case .sleep:
            hideFloorWarning()
            do {
                try floorSleep.sleep.requestSleep()
                sleepError = nil
                // Accepted is not asleep. If the Mac is still up, the next
                // request is five minutes and a whole warning away.
                floorGate.didWake(at: monotonicNow())
            } catch {
                sleepError = error.localizedDescription
            }
        }
    }

    private func showFloorWarning(remaining: TimeInterval, isCancelled: Bool = false) {
        guard let percent = reading.percent else { return }
        floorSleep?.warning.show(
            FloorSleepWarning(percent: percent, secondsRemaining: Int(remaining.rounded(.up)),
                              isCancelled: isCancelled)
        ) { [weak self] in self?.postponeFloorSleep() }
        guard floorTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.floorTick() }
        }
        floorTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func hideFloorWarning() {
        guard let floorTimer else { return }
        floorTimer.invalidate()
        self.floorTimer = nil
        floorSleep?.warning.hide()
    }

    /// Once a second while the window is up. A whole refresh and not only the
    /// gate, because a charger connected now has to close the window now.
    func floorTick() {
        refresh(forceAdvisory: false)
    }

    /// The window's button. It buys no awake time: the floor stays absolute and
    /// macOS may still sleep by itself.
    public func postponeFloorSleep() {
        floorGate.postpone(at: monotonicNow())
        hideFloorWarning()
    }

    /// The Mac is awake again, so whoever woke it gets the whole idle time and a
    /// whole warning before the floor may sleep it (audit R2).
    public func systemDidWake() {
        floorGate.didWake(at: monotonicNow())
        refresh()
    }

    /// Applies one hook event and reconciles immediately.
    ///
    /// Immediately, not on the next tick: 30 seconds between an agent starting
    /// work and the machine staying awake is a 30-second window in which it can
    /// fall asleep under that agent.
    ///
    /// `SessionHub.apply` decides everything about the session list. This hands
    /// the array in and takes the answer back, so an event Claude Code adds
    /// later cannot mint a phantom session here.
    func ingest(from tool: AgentTool, _ event: HookEvent) {
        if event.startsASession {
            // It may have started right after the command, before the next look at the
            // files, and then it must not be forgotten with what was before.
            readSetUps()
            needNewSession.remove(tool)
        }
        if !needNewSession.contains(tool), !heard.contains(tool) { heard.insert(tool) }
        tokens?.hear(event, from: tool)
        // What a request cost says nothing about who works, and it comes many
        // times in a turn.
        if event.isRequest { return }
        let moment = Moment(date: now(), awake: awakeNow())
        // A conversation may go on in another process because the first one was
        // killed. Its open call would then hold the Mac under the new process.
        if event.kind == .sessionStart {
            sessions = SessionHub.ending(sessions, at: moment, isGone: isGone)
        }
        sessions = SessionHub.apply(from: tool, event, to: sessions, at: moment)
        refresh(forceAdvisory: false)
    }

    /// Starts the repeating refresh, so a battery crossing the floor is noticed
    /// without the user opening the panel.
    ///
    /// The ticker belongs to the model rather than to `PanelView` because
    /// `MenuBarExtra` with `.menuBarExtraStyle(.window)` builds its content only
    /// while the panel is open. A floor that is enforced only while the panel is
    /// open does not enforce the floor.
    ///
    /// 30s is frequent enough to matter and cheap enough to ignore —
    /// `SystemPowerReader.read()` is a non-blocking IOKit call. `.common` mode,
    /// not `.default`, so menu tracking does not stall the refresh. `[weak self]`
    /// so the run loop's reference to the timer cannot keep the model alive.
    ///
    /// `main.swift` calls this from `App.init()`. There are two ways a second
    /// `Timer` could end up on `RunLoop.main`, and both are closed:
    ///
    ///   - a repeat call on the SAME instance — `timer?.invalidate()` below;
    ///   - a second `App` build. That second `ServingModel` installs its own
    ///     timer, and SwiftUI keeps one `@State` box, so the orphan model
    ///     deallocates — the block below then invalidates its own timer.
    ///
    /// `[weak self]` does not cover the second case on its own. It stops the
    /// orphan's block from doing anything, but the run loop still holds the
    /// timer, so a main-thread wake-up every 30s survives for the life of the
    /// process. Only `invalidate()` takes it off the run loop.
    ///
    /// This was an `isolated deinit` until CI disproved it. That feature is
    /// EXPERIMENTAL before Swift 6.3: it compiles on a 6.3 developer machine and
    /// fails on the 6.1.2 GitHub runner with "requires frontend flag
    /// -enable-experimental-feature IsolatedDeinit". Verifying a language
    /// feature against a single toolchain is not verifying it.
    ///
    /// So the block invalidates the timer it is HANDED, rather than a `deinit`
    /// reaching for a stored property. No experimental feature, no weakened
    /// isolation, and the orphan survives at most one further tick.
    /// `nonisolated(unsafe)` and `@unchecked Sendable` stay rejected.
    ///
    /// Nobody has observed a second `App.init()`; it is inferred, not measured.
    /// This ships anyway because it is correct either way and costs nothing.
    /// The two alternatives stay rejected: moving the call to the view
    /// reintroduces the ticker-dies-with-the-panel defect this design exists to
    /// close, and a process-wide static guard adds hidden global state.
    ///
    /// It also starts ingest, and the ORDER is load-bearing. The timer goes on
    /// the run loop FIRST, because the socket is the likeliest thing here to
    /// fail — a second instance already owns it — and an app that then enforces
    /// no battery floor at all is a worse failure than an app with no ingest.
    /// `main.swift` catches the error and launches anyway.
    public func startMonitoring(
        interval: TimeInterval = 30,
        version: String = AppVersion.display(from: Bundle.main.infoDictionary)
    ) throws {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] tick in
            // `tick` stays OUT of the `assumeIsolated` closure: it is
            // task-isolated, and capturing it in a main-actor closure is a
            // sending violation under strict concurrency. Calling
            // `invalidate()` here is safe because this block runs on the run
            // loop the timer was added to, which is `RunLoop.main`.
            guard let model = self else {
                tick.invalidate()
                return
            }
            MainActor.assumeIsolated { model.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        // The read route, wired BEFORE the bind, so there is no window in which
        // the socket answers and this model does not (issue #9).
        //
        // `assumeIsolated` is sound for the reason the event callback's is, and
        // it is the same queue: `UnixSocketIngestListener` runs every connection
        // on `DispatchQueue.main`, so this closure is called there.
        //
        // `[weak self]` for the reason the timer block uses it. An orphaned
        // model must not be kept alive by the listener that outlives it, and
        // `nil` here is answered with a 503 rather than with a payload
        // describing a model nothing is driving.
        //
        // `version` is captured, not read here: the bundle is read at the
        // DEFAULT ARGUMENT above — this method's one composition point, called
        // from `App.init` — which keeps the model itself pure and lets a test
        // hand in a stamp of its own.
        listener.serveStatus { [weak self] in
            MainActor.assumeIsolated { self?.ingestStatus(version: version) }
        }
        listener.serveControl { [weak self] request in
            MainActor.assumeIsolated { self?.answer(request) }
        }

        // Before the line below can throw: the two sockets are independent.
        readSetUps()

        guard !listenerStarted else { return }
        try startListening()
    }

    /// Starts a socket again that served and stopped by itself: its listener failed,
    /// or somebody deleted the node. Without it no hook reaches the app, and Auto lets
    /// the Mac sleep under an agent that works.
    ///
    /// One that never served is left alone, for the reason `App.init` gives.
    private func keepListening() {
        guard !ingestListening else {
            listenerHasServed = true
            listenerDeadline = 0
            return
        }
        guard listenerHasServed else { return }
        guard !listenerStarted else {
            guard monotonicNow() >= listenerDeadline else { return }
            // Its lock is let go in a moment, so the next pass starts the new one.
            listener.stop()
            listenerStarted = false
            return
        }
        try? startListening()
    }

    private func startListening() throws {
        // `assumeIsolated` is sound here ONLY because the listener delivers on
        // the main thread. `UnixSocketIngestListener` starts every connection
        // on `DispatchQueue.main` for this reason, and
        // `deliveryHappensOnTheMainThread` holds that line. Delivery from any
        // other queue makes this TRAP at runtime.
        //
        // `[weak self]` for the same reason the timer block uses it: the
        // listener outlives an orphaned model, and the callback must not be
        // what keeps that model alive.
        do {
            try listener.start { [weak self] tool, event in
                MainActor.assumeIsolated { self?.ingest(from: tool, event) }
            }
        } catch {
            // Recorded on the way past, then rethrown unchanged. `main.swift`
            // still catches it and launches anyway — an app with no ingest is
            // far better than no app — but the reason now reaches the panel
            // instead of stopping at NSLog.
            listenerRefusal = Self.describe(error)
            throw error
        }
        // Cleared only on success. A retry that works must not leave the panel
        // explaining a refusal that has stopped happening.
        listenerRefusal = nil
        listenerStarted = true
        listenerDeadline = monotonicNow() + 10
    }

    /// The panel explains a condition that is still true, or it says nothing.
    ///
    /// `HoldController.lastSuppression` latches: it is cleared only when the
    /// user picks Serve again, so it would otherwise keep the line on screen
    /// through a return to AC power and through a full recharge. That latch is
    /// deliberate and is left alone — under `.serve`, recovery must never
    /// re-arm the hold — so the filtering happens here, on the way to the
    /// panel.
    ///
    /// This filter is what makes the narrow `.serve`-only intent latch safe to
    /// rely on. Under `.auto` the hold DOES come back once the reading
    /// recovers, and this drops the stale line at the same moment, so the panel
    /// never explains a refusal that has stopped happening. Were the intent
    /// latch still unconditional, this filter would be actively harmful: it
    /// would hide the reason a permanently disabled app gave for disabling
    /// itself.
    ///
    /// **It reads the newest READING and never asks whether anything currently
    /// wants a hold**, so with no sessions at all the panel still names the
    /// battery. That is measured, and it stays. With the control back on its
    /// standing position the floor is the binding constraint on whatever happens
    /// next, so the sentence predicts the next working agent exactly, and
    /// lifting the floor is enough to make the hold arrive —
    /// `theBatteryLineLeftOnScreenIsTrueOfWhatHappensNext` puts the line to that
    /// test. The case where it misled was a refused `.serve` landing on `.stop`:
    /// the battery was then not the operative reason at all, and no recharge
    /// could change the outcome. `HoldController` no longer lands there.
    ///
    /// Narrowing this to the CURRENT decision's suppression stays rejected. It
    /// would drop the line the moment the last session went idle, which is the
    /// stale-percent defect `theSuppressionLineNamesTheMeasuredPercent` and
    /// `theSuppressionLineSurvivesARecoveryToExactlyTheFloor` exist to catch,
    /// and it would leave a user who clicked On with no session running looking
    /// at a refusal and no reason for it.
    /// **The floor comes from the SETTING, not from the record, and issue #11
    /// is why.** Until the floor was settable the two were always the same
    /// number, so reading it off the record was free. A floor the user can move
    /// makes them different, and the record is the stale one:
    ///
    ///   - lowered, the recorded floor still suppresses the current reading
    ///     while the real one does not, so the panel explains a refusal while
    ///     the machine is held. Measured, not reasoned:
    ///     `loweringTheFloorDropsTheSentenceThatNamedTheOldOne` catches
    ///     `isServing` true and the sentence on screen together.
    ///   - raised with nothing running, no fresh suppression is produced, so
    ///     the record keeps the old number and the change the user just made
    ///     looks lost.
    ///
    /// So the returned reason carries the floor IN FORCE. The percent is left
    /// alone and stays the reading the DECISION was made on, which is the older
    /// deliberate half — the battery keeps draining after a release, and the
    /// panel's battery line carries the current value.
    ///
    /// Gating on the setting rather than dropping every reason when the floor
    /// moves is deliberate. Dropping would take the line away from a user who
    /// has just RAISED the floor on a quiet machine, which is the moment they
    /// most need it. `raisingTheFloorRestatesTheSentenceWithTheNewNumber` and
    /// `theLeftoverSentenceQuotesTheFloorInForceNotTheOneItWasRecordedUnder`
    /// hold that from both sides.
    ///
    /// **`floor` is the BOUNDED floor the decision used, from
    /// `HoldController.floorInForce`. Never the stored setting.** An earlier
    /// version of this comment claimed the raw setting was correct here,
    /// "because this asks what the user set". That was wrong, and it shipped
    /// two defects:
    ///
    ///   - a stored 1000 printed "at or below 1000%" — a percentage that cannot
    ///     exist — beside a decision made on 100;
    ///   - a stored 0 dropped the reason altogether, because `3 <= 0` is false
    ///     while the decision refused on the bounded 5. `cancelledServe` is
    ///     gated on this value, so a refused On click snapped back to Auto and
    ///     said nothing.
    ///
    /// The panel reports what the decision DID. It does not re-derive the
    /// decision's inputs in parallel — a second derivation agrees until it does
    /// not, and the disagreement is invisible.
    /// `aFloorHandWrittenAboveTheMaximumIsQuotedAsTheOneEnforced` and
    /// `aFloorHandWrittenBelowTheMinimumStillExplainsTheRefusal` hold both.
    private static func reason(_ suppression: HoldSuppression?,
                               stillTrueOf reading: PowerReading,
                               underFloor floor: Int) -> HoldSuppression? {
        if suppression == .unknownPower { return reading.isKnown ? nil : .unknownPower }
        guard case .batteryFloor(let measured, _) = suppression,
              reading.source == .battery,
              let percent = reading.percent,
              percent <= floor
        else { return nil }

        return .batteryFloor(percent: measured, floor: floor)
    }
}

extension ServingModel {
    /// What the panel draws beside `servingSummary`.
    ///
    /// `static` and `nonisolated` on purpose. A swift-testing `@Test` function
    /// is nonisolated, and `ServingModel` is main-actor isolated, so an
    /// instance method here could not be called from a test without annotating
    /// the test `@MainActor` — which would hide the property rather than test
    /// it. This takes a Bool and returns a value; it holds no actor state.
    nonisolated public static func indicator(isServing: Bool) -> IndicatorSpec {
        isServing
            ? IndicatorSpec(symbolName: "cup.and.saucer.fill", role: .state)
            : IndicatorSpec(symbolName: "cup.and.saucer", role: .rest)
    }
}
