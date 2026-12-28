// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import CoffeeBarCore

/// Every preference key, spelled once.
///
/// A key is a STORED FORMAT: it is written on one launch and read on the next.
/// Two spellings of the same setting is not a tidiness problem — it is a
/// setting that works until the app restarts and then quietly reverts, with
/// nothing to report and no error to read. `theDisplayHoldKeyStringNeverChanges`
/// holds the string itself.
public enum SettingsKey {

    /// Whether the user asked coffee-bar to hold the display awake as well as
    /// the system (issue #12).
    ///
    /// Absent by default, and the default is `false`: coffee-bar lets the
    /// screen sleep unless the user says otherwise. That is the product's
    /// difference from the blunt tools — a default now, rather than a promise.
    public static let holdDisplayAwake = "holdDisplayAwake"

    /// The charge at or below which coffee-bar stops holding the machine awake
    /// (issue #11).
    ///
    /// Absent by default, and the default is `BatteryFloor.default`. Absent is
    /// NOT zero here, and this is the key the `Int?` on `integer(forKey:)`
    /// exists for: a missing key read as 0 is a floor that fires only once the
    /// machine is already dead. `theBatteryFloorKeyStringNeverChanges` holds the
    /// string itself.
    public static let batteryFloorPercent = "batteryFloorPercent"

    /// Whether the battery floor also puts an idle Mac to sleep.
    ///
    /// Absent by default, and the default is `true`: a laptop that was left alone
    /// is the one that drains.
    public static let sleepsAtFloor = "sleepsAtFloor"

    /// The process names the user opted in to E-core demotion (issue #14).
    ///
    /// Absent by default, and the default is EMPTY. Absent is not "everything"
    /// here, and that difference is the whole setting: handoff §2.3 makes the
    /// demotable set opt-in only, because an app that silently E-core-demotes a
    /// compile job or a video call will be uninstalled the same day.
    /// `anUnsetDemotableSetIsEmptyAndNotEverything` holds it.
    ///
    /// A name is matched EXACTLY against the name the kernel reports, never as a
    /// prefix or a substring. This list decides what MAY be demoted, so a loose
    /// match widens the blast radius rather than narrowing it.
    ///
    /// Since v0.4.0 the user lists apps in Preferences, under
    /// `listedApplications`. These names still count.
    public static let demotableProcessNames = "demotableProcessNames"

    /// The bundle identifiers of the apps that the user does not need while an
    /// agent works. coffee-bar may offer to quit them when memory is low, and
    /// slows them down on battery. Empty until the user adds one.
    public static let listedApplications = "listedApplications"

    /// Whether the user asked coffee-bar to put the demotable set into darwin
    /// background state while an agent works (issue #14).
    ///
    /// Absent by default, and the default is `false`. This is the SECOND opt-in
    /// and both are required: `demotableProcessNames` says WHICH processes may
    /// be touched, and this says whether to touch any of them. Handoff §2.3
    /// makes the set opt-in; Carlos added this switch on 2026-08-05 so a user who
    /// has named a process can stop the behaviour without emptying their list.
    ///
    /// It is the whole profile. There is no `Aggressive` tier in this package
    /// and none is planned — handoff §2.2 ships "Quiet everything else" as one
    /// switch. `theQuietOthersKeyStringNeverChanges` holds the string itself.
    public static let quietEverythingElse = "quietEverythingElse"

    /// Which agent tools the user says they run (issue #51).
    ///
    /// **Absent by default, and absent is NEITHER empty NOR everything.** It is
    /// a THIRD state — the question has not been asked — and the whole of issue
    /// #51 rests on keeping it tellable apart from an answer:
    ///
    /// - `nil`, never chosen. The app assumes, exactly as it did before this key
    ///   existed, so a user who has never opened Preferences sees no change.
    /// - `[]`, chose nothing. The user asked for silence and gets it.
    /// - a list, chose those.
    ///
    /// Folding the first two together is the mistake this comment exists to
    /// refuse: a `?? []` on the read turns every existing user into one who has
    /// switched every tool off, and the panel then says nothing to the first-run
    /// user the advisory was written for. Issue #52's wizard has to draw the
    /// same distinction to know whom it is for.
    ///
    /// **Nothing may write this key as a side effect of reading it.** A default
    /// seeded on first read is indistinguishable from a choice a second later,
    /// and the difference is not recoverable afterwards.
    ///
    /// A list of `AgentTool.rawValue`s, because that is what this store holds and
    /// because it is what a user reads in `defaults read`.
    /// `theAgentToolsKeyStringNeverChangesAndCollidesWithNothing` holds the
    /// string itself.
    public static let agentTools = "agentTools"

    /// How long the user wants lid-closed mode to hold the machine (issue #74).
    ///
    /// Absent by default, and the default is `ProbeVerb.defaultTTLSeconds`.
    /// Absent is NOT zero, and this is the second key the `Int?` on
    /// `integer(forKey:)` exists for — more sharply than the first. A missing
    /// key read as 0 becomes `--ttl 0`: a hold that has expired before the
    /// watchdog's first tick, so lid-closed mode would appear to do nothing
    /// whatever for every user who has never opened Preferences, with no error
    /// anywhere and nothing in the window to say why.
    ///
    /// SECONDS, not minutes or hours, because that is the unit `--ttl` takes and
    /// this value is interpolated straight into that flag. A stored unit that
    /// needed converting on the way out is a conversion that can be forgotten at
    /// one of the two call sites.
    ///
    /// It collides with `batteryFloorPercent` most dangerously of the five,
    /// because BOTH are `Int`: every other pair in this enum is caught by the
    /// type mismatch making the read answer `nil`, while these two would read
    /// each other's value cleanly and the window would show a battery floor of
    /// 28 800 percent beside a hold of fifteen seconds.
    /// `theLidClosedHoldKeyStringNeverChangesAndCollidesWithNothing` holds the
    /// string itself and pins it apart from the other four.
    public static let lidClosedHoldSeconds = "lidClosedHoldSeconds"

    /// The lid-closed hold that this app armed last: the boot, the second of that boot
    /// in which it ends, and how long it was. The helper goes on without the app, so
    /// the next launch has to know.
    public static let lidHold = "lidHold"

    /// Whether the user has been shown the quick start (issue #52).
    ///
    /// Absent by default, and absent means NOT YET SHOWN. That direction is the
    /// whole key: it is the only one under which a user who clears their
    /// preferences gets the questions back rather than being stranded with the
    /// three answers reset and nothing left to ask them again.
    ///
    /// **It is the ONLY thing the quick start records that is not a settings
    /// answer, and it is the only thing a dismissal writes.** The three
    /// questions write `holdDisplayAwake`, `batteryFloorPercent` and
    /// `agentTools` — the keys above, the ones the Settings window already
    /// writes — because the wizard binds to the same `ServingModel` properties
    /// that window binds to. There is no second spelling of any answer, which is
    /// what stops the wizard's copy of a setting reverting at the next launch.
    ///
    /// It lives HERE, in the user's preferences, rather than in a marker file
    /// beside the journal. A record that outlives `defaults delete` is one a
    /// user cannot reach: they reset every answer and the page that would ask
    /// them again never appears, with nothing anywhere saying why.
    /// `clearingThePreferencesBringsTheQuickStartBack` holds that.
    ///
    /// A `Bool` and not a version string. "Shown once" is the requirement, and a
    /// version would make this a key that re-fires on upgrade — a different
    /// product decision, and one nobody has asked for.
    /// `theQuickStartCompletionKeyStringNeverChangesAndCollidesWithNothing`
    /// holds the string itself.
    public static let quickStartCompleted = "quickStartCompleted"

    /// When coffee-bar last looked for a newer version (issue #29).
    ///
    /// Seconds since the epoch, as an `Int`. A `Date` would need the store to
    /// grow a fourth type for one setting, and the epoch second is what
    /// `defaults read` shows a user who goes looking — a `Date` in a plist
    /// prints in whichever format that tool feels like.
    ///
    /// **It is the only thing that bounds the one outbound request this
    /// application makes**, which makes it different in kind from the six keys
    /// above. Those decide what coffee-bar does on this machine; this one
    /// decides how often it speaks off it. A rename reads as "never checked" at
    /// every launch, so coffee-bar would post a request at every start while the
    /// Preferences window carried on stating that it looks once a day —
    /// silently, with nothing anywhere reporting the difference.
    ///
    /// Absent by default, and absent means NEVER CHECKED rather than "checked
    /// at the epoch". Both readings make the first check due, so the difference
    /// only shows in the window: the wrong one tells a user who has never
    /// checked that coffee-bar last checked in 1970. See `SettingsStoring` for
    /// why the read answers `Int?`.
    ///
    /// It collides most dangerously with `batteryFloorPercent` and
    /// `lidClosedHoldSeconds`, because all three are `Int` and a collision
    /// between two `Int` keys is the one case a type mismatch does not catch.
    /// `theLastUpdateCheckKeyStringNeverChangesAndCollidesWithNothing` holds the
    /// string itself and pins it apart from every other key here.
    public static let lastUpdateCheck = "lastUpdateCheck"

    /// What coffee-bar's last look concluded (issue #147).
    ///
    /// A LIST OF STRINGS: a tag naming the conclusion, then its payload where
    /// the conclusion has one. Never a sentence.
    /// `UpdateCheck.StoredVerdict` owns the shape and says why the words are
    /// rebuilt by the running build rather than restored from here.
    ///
    /// **It is the twin of `lastUpdateCheck` and the two are written together.**
    /// Writing the stamp alone is issue #147: the window restored WHEN
    /// coffee-bar last looked and nothing about what it found, so every relaunch
    /// printed "coffee-bar has not looked for a newer version yet." directly
    /// above "Last checked: 2026-08-19 12:35." Read on a maintainer's machine,
    /// where `defaults read` carried the stamp and no verdict at all.
    ///
    /// Absent means the conclusion is NOT KNOWN, which is neither "never
    /// checked" nor "up to date". Every install made before this key existed is
    /// in that state at its first launch on this build, and the surface says so
    /// in its own sentence rather than picking one of the other two.
    ///
    /// A `[String]` and not an `Int`, which puts it out of reach of the three
    /// `Int` keys above and into the company of `demotableProcessNames` and
    /// `agentTools`: those two are the neighbours a crossed read answers
    /// cleanly rather than as `nil`. A collision either way is survivable here,
    /// and deliberately so. A list of process names matches no tag, so it reads
    /// as unknown and shows the not-recorded sentence rather than a wrong
    /// conclusion, and nothing in this key can be mistaken for a tool name.
    /// `theLastUpdateVerdictKeyStringNeverChangesAndCollidesWithNothing` holds
    /// the string itself and pins it apart from every other key here.
    public static let lastUpdateVerdict = "lastUpdateVerdict"

    /// Whether the user asked coffee-bar to open at login (issue #48).
    ///
    /// Absent by default, and the default is `false`: nothing is installed until
    /// the user asks. Design §6 refuses even to merge a hook snippet into a
    /// settings file the user already owns, and a launch agent that appears
    /// because the app was launched once is that rule broken where it costs
    /// most. `LoginItemInstaller.install()` reads THIS key and refuses on
    /// anything but a stored `true`, so the opt-in is a precondition of the
    /// write rather than a convention its one caller observes.
    ///
    /// **It is the only key here that governs an artifact on disk**, which makes
    /// it different in kind from the eight above. Those decide what coffee-bar
    /// does while it runs; this one decides whether a file exists in
    /// `~/Library/LaunchAgents` that launchd reads at every boot. A rename
    /// therefore does not merely lose a preference: it reads as `nil` on the
    /// next launch, so the window shows the switch off while the plist is still
    /// there and still honoured — and the one control that would remove it now
    /// believes there is nothing to remove.
    ///
    /// It shares a type with `holdDisplayAwake`, `quietEverythingElse` and
    /// `quickStartCompleted`, which is the dangerous kind of neighbour: a
    /// `Bool`/`Bool` collision reads cleanly in both directions rather than
    /// answering `nil`, so turning the display hold on would install a launch
    /// agent with nothing anywhere reporting it.
    /// `theLaunchAtLoginKeyStringNeverChangesAndCollidesWithNothing` holds the
    /// string itself and pins it apart from every other key here.
    public static let launchAtLogin = "launchAtLogin"

    /// Where the user left the Serving control, when that was Off or Auto.
    ///
    /// Absent means Auto, which is what the product ships in. On is never stored:
    /// it is a request for now, and a Mac that comes back from a restart already
    /// held awake is holding for nobody.
    ///
    /// A list with one `UserIntent` raw value in it, so that this setting needs no
    /// fourth type in the store.
    public static let standingPosition = "standingPosition"

    /// Whether tokens are counted. Absent means yes: nothing is counted before an
    /// agent is set up to report, and that is the user's own step.
    public static let countsTokens = "countsTokens"

    /// The port Codex sends its token counts to.
    public static let codexPort = "codexPort"

    /// The token those requests carry, as a list with one entry. Counting Codex
    /// is on while there is one, so there is no switch beside it that could say
    /// something else.
    public static let codexSecret = "codexSecret"
}

/// Where Codex sends its token counts, while that is on.
public struct CodexTap: Equatable, Sendable {
    public let port: UInt16
    /// 128 random bits in hexadecimal.
    public let token: String

    public init(port: UInt16, token: String) {
        self.port = port
        self.token = token
    }
}

/// Where a user preference is kept.
///
/// A protocol, so a check never touches the preferences of whoever runs the
/// suite. It is the same shape of seam as `AssertionHolding` and
/// `PowerReadingProviding`: one real implementation, injected at the boundary.
///
/// **Every read answers `Optional`, and that is the whole reason this exists
/// rather than a bare `UserDefaults` call.** `UserDefaults.bool(forKey:)`
/// returns `false` for a key nobody has ever written and `integer(forKey:)`
/// returns 0, so a caller cannot tell a deliberate opt-out from a question
/// never asked. For issue #11's battery floor that difference is the whole
/// setting: an unset key read as 0 is a floor that never suppresses.
///
/// It stays a small KEY-VALUE store rather than a typed record of the app's
/// settings. Issue #11 puts a second, unrelated preference through it, and a
/// typed record would have to be edited for each one.
public protocol SettingsStoring: Sendable {
    /// The stored flag, or `nil` when the key has never been written.
    func bool(forKey key: String) -> Bool?
    func setBool(_ value: Bool, forKey key: String)

    /// The stored number, or `nil` when the key has never been written.
    func integer(forKey key: String) -> Int?
    func setInteger(_ value: Int, forKey key: String)

    /// The stored list, or `nil` when the key has never been written OR holds
    /// something that is not a list of strings.
    ///
    /// The two are folded together on purpose. `UserDefaults` holds whatever
    /// anybody writes, and a preferences file a user or an older build edited by
    /// hand can carry a bare string where a list belongs. Both cases mean the
    /// same thing to every caller — there is no usable list — and the demotable
    /// set reads either as empty, which demotes nothing.
    func stringArray(forKey key: String) -> [String]?
    func setStringArray(_ value: [String], forKey key: String)
}

extension SettingsStoring {

    /// The demotable set the user configured, as a set. Empty when unset.
    ///
    /// **Empty is the default and empty means nothing is demotable.** Handoff
    /// §2.3 makes this opt-in only. Reading an absent key as "no restriction"
    /// turns an allow list into a deny list and makes every same-uid process on
    /// the machine eligible, which is the failure this whole seam exists to
    /// prevent.
    ///
    /// A set rather than the stored array, because that is what
    /// `DemotionPolicy` needs and a user's list may repeat an entry.
    public func demotableProcessNames() -> Set<String> {
        Set(stringArray(forKey: SettingsKey.demotableProcessNames) ?? [])
    }

    /// The lid-closed hold that was armed last in this boot. The clock starts again with
    /// every boot, so one from another boot says nothing.
    public func lidHold(inBoot boot: String?) -> (end: TimeInterval, seconds: Int)? {
        guard let stored = stringArray(forKey: SettingsKey.lidHold), stored.count == 3, stored[0] == boot,
              let end = TimeInterval(stored[1]), end.isFinite,
              let seconds = Int(stored[2]), seconds > 0 else { return nil }
        return (end, seconds)
    }

    public func setLidHold(_ hold: (end: TimeInterval, seconds: Int)?, inBoot boot: String?) {
        let stored = hold.flatMap { hold in boot.map { [$0, String(hold.end), String(hold.seconds)] } }
        setStringArray(stored ?? [], forKey: SettingsKey.lidHold)
    }

    /// The identifiers of the apps that the user listed, in their order.
    public func listedApplications() -> [String] {
        stringArray(forKey: SettingsKey.listedApplications) ?? []
    }

    /// The agent tools the user chose, or `nil` when they have never chosen
    /// (issue #51).
    ///
    /// **The `Optional` is the whole accessor**, and it is the one place the
    /// difference is decided. `demotableProcessNames()` above answers a set and
    /// reads an absent key as empty; this one must not, for the reason
    /// `SettingsKey.agentTools` gives — empty is a user asking for silence, and
    /// absent is a user who has not been asked. The two look identical
    /// afterwards and lead to opposite behaviour.
    ///
    /// A name this build does not know is DROPPED and the rest survive. This key
    /// can be written by a newer build that knows a fourth tool, and by a hand
    /// edit; a force-unwrapped `AgentTool(rawValue:)` would trap at launch on a
    /// file this app does not own, and discarding the whole list would silently
    /// put a user who HAD chosen back on the assumed default.
    ///
    /// A value that is not a list of strings reads as `nil` — never chosen —
    /// rather than as an empty choice, for the reason above: nothing about a
    /// malformed value says the user asked for silence.
    ///
    /// A set rather than the stored array, because the callers ask "is this tool
    /// in it" and a hand-edited list may repeat an entry.
    public func selectedAgentTools() -> Set<AgentTool>? {
        guard let stored = stringArray(forKey: SettingsKey.agentTools) else { return nil }
        return Set(stored.compactMap(AgentTool.init(rawValue:)))
    }

    /// Records the tools the user chose. An EMPTY set is a choice and is stored
    /// as one.
    ///
    /// SORTED, because a `Set` has no order and a stored list does. Without it
    /// the same selection is written in a different order each time, and a user
    /// watching their preferences file — or reading one out of a bug report —
    /// sees a change where nothing changed.
    public func setSelectedAgentTools(_ tools: Set<AgentTool>) {
        setStringArray(tools.map(\.rawValue).sorted(), forKey: SettingsKey.agentTools)
    }

    /// The position to start in.
    ///
    /// Only an exact `stop` is Off. Anything this build cannot read gives Auto,
    /// because nothing in it says that the user asked for Off.
    public func standingPosition() -> UserIntent {
        stringArray(forKey: SettingsKey.standingPosition) == [UserIntent.stop.rawValue]
            ? .stop : .auto
    }

    /// Records Off or Auto. On is not a position to come back to.
    public func setStandingPosition(_ position: UserIntent) {
        guard position != .serve else { return }
        setStringArray([position.rawValue], forKey: SettingsKey.standingPosition)
    }

    private static var defaultCodexPort: Int { 8788 }
    /// Below 1024 a port belongs to the system.
    private static var codexPorts: ClosedRange<Int> { 1024...65_535 }

    /// `nil` until the user turns it on.
    public func codexTap() -> CodexTap? {
        guard let stored = stringArray(forKey: SettingsKey.codexSecret), stored.count == 1,
              let token = stored.first, token.count == 32,
              token.allSatisfy({ "0123456789abcdef".contains($0) }) else { return nil }
        let port = integer(forKey: SettingsKey.codexPort).flatMap { Self.codexPorts.contains($0) ? $0 : nil }
        return CodexTap(port: UInt16(port ?? Self.defaultCodexPort), token: token)
    }

    /// Makes a token, unless it is on already.
    @discardableResult
    public func turnCodexTapOn() -> CodexTap {
        if let tap = codexTap() { return tap }
        var random = SystemRandomNumberGenerator()
        let token = (0..<4).map { _ in String(format: "%08x", UInt32.random(in: .min ... .max, using: &random)) }
            .joined()
        setStringArray([token], forKey: SettingsKey.codexSecret)
        return codexTap() ?? CodexTap(port: UInt16(Self.defaultCodexPort), token: token)
    }

    /// Discards the token. The next one is different, so the lines in the user's
    /// Codex settings stop working.
    public func turnCodexTapOff() {
        setStringArray([], forKey: SettingsKey.codexSecret)
    }

    /// `false` when the port cannot be used, and nothing is stored then.
    @discardableResult
    public func setCodexPort(_ port: Int) -> Bool {
        guard Self.codexPorts.contains(port) else { return false }
        setInteger(port, forKey: SettingsKey.codexPort)
        return true
    }
}

/// The real store, over `UserDefaults`.
///
/// `@unchecked Sendable` because `UserDefaults` carries no `Sendable`
/// conformance of its own. The conformance is sound rather than convenient:
/// Apple documents `UserDefaults` as thread-safe, this type adds no mutable
/// state beside it, and every method here is a single call into that class.
///
/// The suite is injected so a check can hand in a throwaway domain. The default
/// is `.standard`, which is the user's own preferences and is what the app
/// builds.
public struct UserDefaultsSettingsStore: SettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// `object(forKey:)` and not `bool(forKey:)`, deliberately.
    ///
    /// `bool(forKey:)` maps a missing key to `false`, which is the one answer
    /// this seam exists to keep apart from a stored `false`. `object(forKey:)`
    /// returns `nil` for a key that was never written.
    ///
    /// `defaults write` without `-bool` stores text, and somebody who wrote `NO`
    /// there has decided. So what is not a Bool is read the way macOS reads it, and
    /// what macOS cannot read either is off.
    public func bool(forKey key: String) -> Bool? {
        guard let stored = defaults.object(forKey: key) else { return nil }
        return stored as? Bool ?? defaults.bool(forKey: key)
    }

    public func setBool(_ value: Bool, forKey key: String) {
        defaults.set(value, forKey: key)
    }

    /// `object(forKey:)` for the reason `bool(forKey:)` uses it: the built-in
    /// `integer(forKey:)` maps a missing key to 0, and 0 is a legitimate value
    /// for a percentage.
    public func integer(forKey key: String) -> Int? {
        defaults.object(forKey: key) as? Int
    }

    public func setInteger(_ value: Int, forKey key: String) {
        defaults.set(value, forKey: key)
    }

    /// `object(forKey:)` and a conditional cast, never `stringArray(forKey:)`.
    ///
    /// The built-in `UserDefaults.stringArray(forKey:)` also answers `nil` for a
    /// wrong type, so the difference here is smaller than for the two above —
    /// but the cast is written out so a preferences file carrying a string, a
    /// number or a list of numbers under this key reads as `nil` rather than
    /// trapping. The app does not own that file and cannot assume its shape.
    public func stringArray(forKey key: String) -> [String]? {
        defaults.object(forKey: key) as? [String]
    }

    public func setStringArray(_ value: [String], forKey key: String) {
        defaults.set(value, forKey: key)
    }
}
