// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Security
import ServiceManagement
import CoffeeBarCore
import CoffeeBarPower

/// Whether THIS copy of coffee-bar can register a privileged helper.
///
/// Decided from the bundle's own signature rather than assumed, and the reason
/// is that two different builds of this app ship with two different answers.
/// `scripts/build-app.sh` signs only when `SIGN_IDENTITY` is set — deliberately
/// (#71a): auto-detection made `brew install` sign with the installing user's
/// private key, and falsified `SECURITY.md`'s promise about what a Homebrew
/// bundle carries. That bundle names no team, so it can register nothing, and
/// it must not be offered a button that cannot work.
public enum HelperAvailability: Equatable, Sendable {
    /// Developer ID, this team. The button is real.
    case registrable

    /// Ad-hoc, unsigned, or signed by somebody else. The `sudo` route is the
    /// only one this build has, and it still works.
    case unavailable

    /// What the bundle's team identifier means for the button.
    ///
    /// **A foreign team is `unavailable` too, and that is about the PIN rather
    /// than about registration.** A fork signed by somebody else registers its
    /// helper perfectly well — and then
    /// `PrivilegedHelperIdentity.helperPeerRequirement` demands team
    /// 85FN4Z37V8, which that helper cannot present. The connection is refused
    /// and the failure lands at the last step instead of the first, after a
    /// root daemon has already been installed. Refusing early is the honest
    /// answer for a build that cannot complete the round trip.
    ///
    /// `"not set"` is checked because that is the literal `codesign -dv` prints
    /// for an unsigned bundle, and `scripts/build-app.sh` already parses that
    /// exact spelling.
    public static func decide(teamIdentifier: String?) -> HelperAvailability {
        guard let teamIdentifier,
              !teamIdentifier.isEmpty,
              teamIdentifier != "not set",
              teamIdentifier == PrivilegedHelperIdentity.teamIdentifier else {
            return .unavailable
        }
        return .registrable
    }

    /// What the control is called.
    ///
    /// The two cases differ, deliberately. A button that cannot work must not
    /// look like one that can: on an unsigned build the click has no outcome
    /// but an error, so the title says what the build can actually do rather
    /// than inviting a press.
    public var buttonTitle: String {
        switch self {
        case .registrable:
            return "Arm lid-closed mode"
        case .unavailable:
            return "Copy the command instead"
        }
    }

    /// What a press on the control actually does.
    ///
    /// **A VALUE and not a branch inside the button's closure**, for the reason
    /// `buttonTitle` and `explanation` are composed here: M1 design §5.4 forbids
    /// asserting on rendered AppKit text, so a `switch` written in a `View` is a
    /// decision no check reads. This is the decision issue #142 found wrong, and
    /// `theButtonThatOffersToCopyTheCommandCopiesTheCommand` reads it here.
    ///
    /// **The unavailable case is a COPY and not a refusal, which is #142.** That
    /// build's title has always read "Copy the command instead", and the view
    /// disabled the control on the same term, so it named an action and refused
    /// it. The Homebrew bundle is ad-hoc signed and always takes this branch,
    /// where the greyed button was the only route the product offered to
    /// lid-closed mode: the command was recoverable only by selecting the
    /// sentence beside it by hand.
    ///
    /// **The safety property is unchanged.** A press on an unavailable build
    /// reaches the pasteboard and nothing else. `arm(seconds:)` opens with
    /// `register()`, which re-reads `availability()`, so the OS-facing path
    /// stays closed to a build that cannot register even if a view ever routed
    /// a press into it by mistake.
    ///
    /// The command carries the chosen time. Without it the helper takes its own 8 hours,
    /// whatever the window says.
    public func buttonAction(holdingFor seconds: Int) -> HelperButtonAction {
        switch self {
        case .registrable:
            return .arm
        case .unavailable:
            return .copyCommand(ServingModel.lidClosedCommand(holdingFor: seconds))
        }
    }

    /// The sentence the window shows beside the button.
    ///
    /// Composed here rather than in the view, for the reason every other
    /// sentence in this layer is: M1 design §5.4 forbids asserting on rendered
    /// AppKit text, so a paragraph written in a `View` is a paragraph no check
    /// reads.
    ///
    /// The unavailable case NAMES THE COMMAND. A gate that only says "no"
    /// leaves the user with nothing, and lid-closed mode is genuinely available
    /// to them — by the route it has always been available by.
    ///
    /// The registrable case PROMISES NO PROMPT, and that is the correction #71
    /// exists for. macOS shows none for a daemon registration; approval is a
    /// switch the user flips in System Settings, so a sentence saying macOS
    /// will ask leaves them waiting for a dialog while the click reports EPERM.
    /// It stops at naming the pane rather than repeating `approvalGuidance` —
    /// this one sets an expectation before the click, that one gives directions
    /// after a failed one, and two spellings of one instruction drift apart.
    /// `theRegistrableCasePromisesNoPromptMacOSDoesNotShow` holds the sentence.
    public func explanation(holdingFor seconds: Int) -> String {
        switch self {
        case .registrable:
            return "coffee-bar can install the privileged helper for you. "
                + "macOS will not run it until you approve it in System Settings yourself."
        case .unavailable:
            return "This build is not signed by coffee-bar's developer, so it "
                + "cannot install a privileged helper. Lid-closed mode still "
                + "works the way it always has: run "
                + "\(ServingModel.lidClosedCommand(holdingFor: seconds)) yourself."
        }
    }
}

/// What a press on the lid-closed control is for, on this build.
///
/// TWO CASES because there are two builds, and issue #142 is what happens when
/// one control has to serve both. A signed bundle registers a helper and asks
/// it; an ad-hoc or unsigned one cannot, and the useful thing it can do is hand
/// the user the command that has always worked.
///
/// The command travels IN THE CASE rather than being looked up by the view. A
/// view that fetched `ServingModel.lidClosedCommand` for itself is a second
/// spelling of one string, and the sentence beside the button already carries
/// the first: the two would drift, and the copied line would stop matching the
/// line the user is reading.
public enum HelperButtonAction: Equatable, Sendable {
    /// Register the helper if needed, then ask it to hold sleep.
    case arm

    /// Put this on the pasteboard. The user runs it in their own shell, which
    /// is how lid-closed mode has always been reached on a build that names no
    /// team, and coffee-bar never elevates its own privilege to do it for them.
    case copyCommand(String)
}

/// What a click on the button did.
public enum HelperArmOutcome: Equatable, Sendable {
    /// The helper armed, for this many seconds — the value IT recorded.
    case armed(seconds: Int)
    /// It did not. The sentence is the helper's own, or this layer's.
    case refused(String)
    /// Nobody that this build trusts answered. The helper may have armed all the same,
    /// so `ServingModel.afterReadingTheMac(_:)` asks the Mac before this is shown.
    case unanswered(String)
    /// The first question found nobody in time, so the helper was not asked to arm.
    case notStarted

    /// The line the window shows after a click.
    ///
    /// **Formatted from the OUTCOME's seconds and never from the slider.** The
    /// two differ exactly when it matters: `JournalRecord` clamps, so a window
    /// that printed `model.holdInForce` would promise a hold the daemon is not
    /// keeping — the same defect `.arm` fixed for the terminal by announcing
    /// what it read back off the disk.
    ///
    /// A refusal is passed through VERBATIM. "Approve the helper in System
    /// Settings" and "this build is not signed" are the two failures a user can
    /// act on, and a house sentence like "could not arm" makes them
    /// indistinguishable from the ones they cannot.
    ///
    /// Composed here rather than in the view, for the reason every other
    /// sentence in this layer is: M1 design §5.4 forbids asserting on rendered
    /// AppKit text.
    ///
    /// **The armed case NAMES THE BLANK SCREEN, and that is issue #143.** The
    /// click puts the display to sleep immediately: `ArmService` is built with
    /// `display: PmsetDisplaySleeper(runner:)`, whose `forceSleep()` runs
    /// `pmset displaysleepnow`, and `docs/coffee-bar-HANDOFF.md` records it as
    /// "Force display off ... Required alongside disablesleep". It is the single
    /// most visible consequence of the press, this sentence is the only thing
    /// the window says afterwards, and the maintainer read the blanking as a
    /// crash on first live use of the shipped button.
    ///
    /// "was put to sleep" and NOT "is asleep", deliberately. `LidClosedSession`
    /// treats a `nil` from `DisplayStateProbe` as not-awake (the measured Apple
    /// Silicon answer), so an `.armed` reply proves `pmset displaysleepnow`
    /// returned nought and not that the panel is dark. This product does not
    /// state what it cannot observe, and the ACTION is what it observed.
    /// `theArmedSentenceSaysTheDisplayWasPutToSleepAndTheLidMayClose` holds it.
    public var statusLine: String {
        switch self {
        case .armed(let seconds):
            return "Lid-closed mode is armed for \(ServingModel.holdLabel(for: seconds)), "
                + "and the display was put to sleep so you can close the lid. "
                + "coffee-bar's helper is supervising it and will put the setting back."
        case .refused(let reason), .unanswered(let reason):
            return reason
        case .notStarted:
            return Self.nobodyInTime
        }
    }

    static let nobodyInTime = "macOS did not start the helper in time, or the helper is busy."
}

/// What a click on the REMOVAL control did.
///
/// A type of its own rather than a third case on `HelperArmOutcome`, because
/// the two answer different questions and the window renders them in different
/// places. Folding them together is how a refusal to remove ends up phrased as
/// a failure to arm.
public enum HelperRemovalOutcome: Equatable, Sendable {
    /// macOS no longer runs this build's daemon.
    case removed
    /// It still does. The sentence says why, and what the user can do next.
    case refused(String)

    /// The line the window shows after a click.
    ///
    /// A refusal is passed through VERBATIM, for the reason `HelperArmOutcome`
    /// gives: "end the lid-closed hold first" and "this machine's power
    /// settings could not be read" need different things from the user, and a
    /// house sentence makes them indistinguishable.
    ///
    /// Composed here rather than in the view, for the reason every other
    /// sentence in this layer is: M1 design §5.4 forbids asserting on rendered
    /// AppKit text.
    public var statusLine: String {
        switch self {
        case .removed:
            return "coffee-bar's helper has been removed. macOS no longer runs it, "
                + "and lid-closed mode is back to the `sudo` route until you arm it again."
        case .refused(let reason):
            return reason
        }
    }
}

/// What asking the helper to end its hold did.
///
/// The step BEFORE a removal, and a type of its own for the reason
/// `HelperRemovalOutcome` is one: it answers a different question, and the model
/// turns a refusal here into a removal refusal with its own sentence around it.
public enum HelperRevertOutcome: Equatable, Sendable {
    /// The helper put the setting back. `wasArmed` is what IT reported, and
    /// `false` is not a failure: it means there was no hold to end, which is
    /// the ordinary state of a Mac whose lid has not been shut.
    case reverted(wasArmed: Bool)
    /// It did not. The sentence is the helper's own, or this layer's.
    case refused(String)
    /// Nobody that this build trusts answered, so nothing is known about a hold.
    /// The helper of the 0.3.x images ends here: it carries another identifier, and it
    /// goes on running after an update of the app.
    case unanswered(String)
}

/// Where a registration stands, as this file needs to know it.
///
/// A local enum rather than `SMAppService.Status`, and that is a boundary
/// decision rather than a taste one. `theAppLayerNeverReachesForPrivilegeEscalation`
/// holds the set of app-layer files that may name `SMAppService` to exactly
/// this one, so a status type spelled `SMAppService.Status` could not appear in
/// a second file — including the check that drives the seam below.
///
/// `.other` collapses `.notRegistered`, `.notFound` and anything macOS adds
/// later, because this file treats all of them the same way: try to register.
enum HelperRegistrationState: Equatable, Sendable {
    case enabled
    case requiresApproval
    case other
}

/// The two things this file asks of `SMAppService`, behind a protocol.
///
/// The same seam `PinnableConnection` is in the power layer, and for the same
/// reason: registering a daemon needs a code-signed bundle, an approval the
/// user grants in System Settings, and a `launchd` that will accept the job —
/// none of which a check can produce. Approval on the development machine has
/// already been granted, and taking it away again means `sfltool resetbtm`,
/// which is system-wide and destructive. So the branch that tells the user to
/// approve is reachable to a check only through a double.
///
/// `SMAppService` already declares `register()` with this exact signature, so
/// half of the conformance below adds no code and cannot drift.
protocol HelperRegistering {
    var registrationState: HelperRegistrationState { get }
    func register() throws

    /// Issue #71's removal half. `SMAppService` declares
    /// `unregisterAndReturnError:`, which imports under exactly this name and
    /// signature, so the conformance below still adds no code and still cannot
    /// drift.
    ///
    /// It throws `kSMErrorJobNotFound` for a job that is already gone, which is
    /// the ordinary answer to a second click and is a refusal the caller has to
    /// pass on rather than swallow: a removal that reports success for a helper
    /// it did not touch is the same lie in the opposite direction.
    ///
    /// `done` hears when macOS has ended the helper. Apple calls it safe to register
    /// again only then.
    func unregister(completionHandler done: @escaping @Sendable ((any Error)?) -> Void)
}

extension SMAppService: HelperRegistering {
    var registrationState: HelperRegistrationState {
        switch status {
        case .enabled:          return .enabled
        case .requiresApproval: return .requiresApproval
        default:                return .other
        }
    }
}

/// Whether the daemon macOS is running is the one THIS build registers.
///
/// A protocol, and it is the seam issue #71c could not be written without.
/// `theAppLayerNeverReachesForPrivilegeEscalation` holds the set of app-layer
/// files entitled to name `SMAppService` to exactly one, and this is not the
/// file that composes the stale-helper advisory — so `ServingModel` cannot ask
/// macOS the question and the answer has to arrive through a type it may hold.
///
/// **It was the only route a check had to the `true` side, and since issue #71i
/// it is not.** `availability()` reads THIS binary's signature, and under
/// `swift test` the runner is linker-signed ad-hoc and names no team —
/// `theRunningBuildReadsItsOwnSignatureRatherThanAssumingOne` measures exactly
/// that — so the shipping `registeredHelperIsActive()` closed its gate one line
/// in and could report nothing but `false`. `PrivilegedHelperClient`'s `daemon`
/// seam now drives that body directly, which is what
/// `theRegistrationStateIsAskedAfreshOnEveryCallUnlikeTheSignature` needs: the
/// rule that the registration is never remembered has no consequence to observe
/// except the questions macOS was asked.
///
/// What is still out of reach is macOS itself. No check in this package asks
/// `SMAppService` about a real job, because a registered daemon needs a
/// code-signed bundle and an approval only the user can grant, and taking that
/// approval away again means `sfltool resetbtm`. This protocol remains what
/// `ServingModel` holds, and that is a boundary decision rather than a testing
/// one: the file that composes the advisory may not name `SMAppService`.
public protocol RegisteredHelperReporting: Sendable {
    /// `true` only while macOS reports this build's daemon as enabled.
    func registeredHelperIsActive() -> Bool
}

/// The two things a removal does to the helper, behind the same boundary the
/// read is behind (issue #71).
///
/// **A SECOND protocol rather than methods on `RegisteredHelperReporting`, and
/// the split is the point.** That one carries an ANSWER across the boundary;
/// this one carries ACTIONS that reach a root daemon. A conformer written for a
/// preview or a fixture has to opt into the second deliberately, and the
/// composition root reads as two decisions because it is making two.
///
/// **The model holds this; it does not implement it.** `ServingModel` decides
/// WHEN each step is safe and in what order, because that decision needs the
/// machine's sleep setting read back between them, and that does not belong in
/// the file that talks to macOS. The shipping conformer is
/// `PrivilegedHelperClient`, one type over, which knows how and never when.
public protocol HelperRemovalControlling: Sendable {
    /// Asks the helper to put the sleep setting back. Step ONE.
    ///
    /// **The helper and not this process, because only the helper can.** The
    /// setting is `SleepDisabled`, written system-wide by root through `pmset`;
    /// the assertion this app holds is a different mechanism and dropping it
    /// clears nothing. A removal built on the app's own release could never
    /// verify anything while a hold was in force.
    ///
    /// Answers rather than throwing, because a refusal here carries the
    /// HELPER's words about a machine this process cannot inspect, and those go
    /// to the user verbatim.
    func revert() async -> HelperRevertOutcome

    /// Asks macOS to stop running this build's daemon. Step THREE.
    ///
    /// Throws rather than answering, because every failure here is one the user
    /// has to be told about VERBATIM: a job macOS says is not registered, a
    /// build that could not have registered one, or a refusal from `launchd`
    /// with its own words for what went wrong.
    ///
    /// Comes back when macOS has ended the helper, so it can be registered again.
    func unregisterHelper() async throws
}

/// Why a removal never reached macOS at all.
///
/// `LocalizedError` rather than a bare `Error`, because the sentence goes
/// straight to the user through `error.localizedDescription`, and the default
/// bridging for a plain Swift enum produces "The operation couldn't be
/// completed" plus a domain nobody can act on.
public enum HelperRemovalRefusal: LocalizedError, Equatable {
    /// This copy of coffee-bar names no team, or names somebody else's.
    case thisBuildCouldNotHaveRegisteredIt
    /// macOS took the request, and still lists the helper.
    case macOSDidNotFinish

    public var errorDescription: String? {
        switch self {
        case .thisBuildCouldNotHaveRegisteredIt:
            return "This build is not signed by coffee-bar's developer, so it "
                + "could not have registered a helper and must not take one off. "
                + "Any helper macOS is running here was registered by a different copy."
        case .macOSDidNotFinish:
            return "It did not say in time that the helper has ended. Try again."
        }
    }
}

/// This process's own team identifier, read once and answered from thereafter.
///
/// **A cache with no invalidation path, and that is a property of the subject
/// rather than an omission.** A running process cannot change its own code
/// signature while it runs: replacing the bundle on disk replaces the FILE, and
/// `SecCodeCopySelf` answers about the code this process is EXECUTING, which is
/// the code it launched with. There is no state for this reading to go stale
/// against, which is the whole reason it is the half worth remembering.
///
/// **It exists because the read was expensive and was on a timer.** Measured on
/// a Developer-ID-signed app bundle at the app's real 30-second cadence
/// (issue #71e): `SecCodeCopySelf` + `SecCodeCopySigningInformation` cost
/// 4.97 ms of the 5.84 ms `ServingModel.refresh()` spent on the `@MainActor`,
/// 85% of it, and `refresh()` has eight call sites — one of them
/// `ingest(from:_:)`, which runs on every hook event and is not user-paced.
/// Back-to-back the same read costs 0.74 ms, so a loop benchmark understates it
/// ~5x: the caches that make a loop cheap go cold across a 30-second gap, and a
/// 30-second gap is what this app actually has.
///
/// **The registration state is deliberately NOT remembered beside it.**
/// `registeredHelperIsActive()` asks `SMAppService` afresh every time, because
/// that answer is precisely the one that changes while the app runs — the user
/// enables the item in System Settings — and issue #71c exists because a stale
/// reading of it tells them to `sudo`-install a legacy binary that is playing no
/// part in the hold.
/// `theRegistrationStateIsAskedAfreshOnEveryCallUnlikeTheSignature` holds that
/// half AT THIS LAYER, which is the only place it can be held: issue #71i exists
/// because `armingThroughTheHelperClearsTheStaleAdvisoryOnTheNextRefresh` drives
/// the `RegisteredHelperReporting` seam ONE LAYER UP, and stays green over a
/// cache added inside `registeredHelperIsActive()` itself.
///
/// A class, and shared, because the fact is a property of the PROCESS and not of
/// any one client: `SettingsView` builds a `PrivilegedHelperClient` on a
/// stored property and `ServingModel` holds another, so a cache scoped to an
/// instance would leave the window paying the cold read — 5.39 ms, ~7x a warm
/// one — every time it opens.
///
/// **One behaviour DID change, and deliberately: an in-place upgrade.** A
/// `brew upgrade` replaces the bundle under a running app, and an uncached
/// `SecCodeCopySelf` can start failing against a file that is no longer the one
/// this process launched from — flipping a signed build's button to "not signed
/// by coffee-bar's developer" mid-session, on a machine where nothing about the
/// running code changed. The remembered reading holds the last good answer
/// instead, which is the truer one: the question is what THIS PROCESS is, and
/// the answer to that did not move. The first `refresh()` after the relaunch
/// reads the new bundle.
final class RunningSignature: @unchecked Sendable {
    /// The one reading the whole process answers from.
    static let shared = RunningSignature(read: { PrivilegedHelperClient.runningTeamIdentifier() })

    private let read: @Sendable () -> String?
    private let lock = NSLock()

    /// `nil` until the read has run; `.some(nil)` once it ran and found no team.
    ///
    /// **Two levels of optional, and the inner one is load-bearing.** `nil` IS
    /// the answer on every unsigned build — every `brew install` copy, because
    /// `scripts/build-app.sh` signs only when `SIGN_IDENTITY` is set, and the
    /// `swift test` runner besides. A `String?` here, re-read whenever it held
    /// `nil`, would be a cache that engages for signed builds and for nobody
    /// else. `aBuildCarryingNoTeamIsAlsoReadOnlyOnce` is the check that fails.
    private var reading: String??

    /// Bookkeeping for `readCount`, and nothing decides anything on it.
    ///
    /// Separate from `reading` rather than derived from it, because "has a value"
    /// and "how many times it was fetched" have to be able to disagree — a cache
    /// that re-read and re-stored would look identical on `reading` alone.
    private var reads = 0

    init(read: @escaping @Sendable () -> String?) {
        self.read = read
    }

    /// How many times the underlying read has actually run.
    ///
    /// Exposed because `everyClientBuiltTheOrdinaryWayAnswersFromOneProcessWideReading`
    /// is the only check that can watch the SHARED instance work, and a cache
    /// has no observable behaviour but the reads it did not make. The two checks
    /// beside it count through their own source and never read this.
    var readCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return reads
    }

    /// The team identifier of the running code, read at most once.
    ///
    /// The lock is held ACROSS the read rather than around the two halves of it,
    /// which costs a few ms of contention exactly once and buys exactly-once in
    /// return. Releasing it to read would let two threads arriving together both
    /// miss and both call into Security.framework — the cost this exists to
    /// delete, paid on the one tick that matters. Nothing reachable from `read`
    /// comes back here, so there is no re-entrancy to deadlock on.
    func teamIdentifier() -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let reading { return reading }

        let fresh = read()
        reading = .some(fresh)
        reads += 1
        return fresh
    }
}

/// Registers the privileged helper and asks it to arm.
///
/// **The ONE file in the app layer entitled to name `SMAppService`**, and
/// `theAppLayerNeverReachesForPrivilegeEscalation` holds the set to exactly
/// this file. The other nine names on that list — `AuthorizationCreate`,
/// `AuthorizationExecuteWithPrivileges`, `NSAppleScript`, `setuid`, `launchctl`
/// and the rest — remain refused for everybody, and the difference is not one
/// of degree. Those routes take the user's password inside coffee-bar's own
/// process, or run an interpreter as root. `SMAppService.register()` hands the
/// decision to the OPERATING SYSTEM: macOS lists the app under System Settings
/// › General › Login Items & Extensions and runs the job only once the user
/// enables it there. coffee-bar still elevates nothing on its own initiative;
/// what changed is who collects the consent.
///
/// **It holds no connection object.** `PrivilegedHelperChannel` is opaque, so
/// there is nowhere in this file to resume a connection unpinned — which is why
/// the entitlement can be one symbol wide.
public struct PrivilegedHelperClient: Sendable, RegisteredHelperReporting, HelperRemovalControlling {
    /// Where the answer to "what team signed this binary" comes from.
    ///
    /// A seam, the third in this file and there for the same reason as the other
    /// two: the reading itself is unreachable to a check — under `swift test` the
    /// runner is linker-signed ad-hoc and names no team — and a cache has no
    /// behaviour to observe except how many times it read. Substituting the
    /// source is what lets `theSignatureIsReadOnceHoweverOftenAvailabilityIsAsked`
    /// count the reads it did not make.
    let signature: RunningSignature

    /// Where the answer to "is this build's daemon registered" comes from.
    ///
    /// **A closure returning the service, and NOT a stored service, because the
    /// asymmetry with `signature` above is the point.** A stored service would
    /// put a remembered object beside a remembered reading, in a file whose
    /// next reader has just been shown a cache. What this spells instead is:
    /// ask again, every time.
    ///
    /// Whether holding one `SMAppService` would in fact be EQUALLY fresh is a
    /// claim this file used to make and no longer does. Nothing on this branch
    /// establishes it: every check hands in a double, none of them holds a real
    /// service across two reads, and nothing here depends on the answer either
    /// way. The closure sidesteps the question rather than settling it.
    ///
    /// It is also the seam. `registeredHelperIsActive()`'s body was unreachable
    /// to every check in this package before it existed — the `swift test`
    /// runner names no team, so `availability()` closed the gate one line in —
    /// and the rule that the answer is never remembered has no observable
    /// consequence except the questions that were asked.
    ///
    /// **It reaches the READ and deliberately not `register()`**, which spells
    /// `SMAppService.daemon(plistName:)` itself two methods below. The
    /// duplication is the cheaper risk: both spellings name the same
    /// `PrivilegedHelperIdentity.daemonPlistName` constant, so they cannot drift
    /// apart over WHICH job they mean, while an injectable `register()` would
    /// widen the injection surface on the one method that installs a root
    /// daemon — a service of somebody else's choosing, handed to the root
    /// install path.
    ///
    /// It would also buy no check, and the reason is the OPPOSITE of the one
    /// this comment gave until #71j. That draft had it that injecting
    /// `register()` would let the `swift test` runner attempt a real
    /// registration; injection is what would AVOID one. A check driving an
    /// injected `register()` drives a DOUBLE, which is safer than what is here
    /// now, not riskier — the real-registration hazard exists precisely BECAUSE
    /// this method is not injected and spells the real service inline.
    ///
    /// What injection cannot do is prove the WIRING. A double answering
    /// `.enabled` says nothing about whether the real `SMAppService` is the
    /// service `register()` reaches, and the only thing that could say so is a
    /// real registration on the machine running the suite — which is exactly
    /// what must never happen. `outcome(ofRegistering:)` is already the seam
    /// for what a click SAYS, and it takes the service as a plain argument.
    let daemon: @Sendable () -> any HelperRegistering

    /// Shares the process-wide reading, which is the only correct default.
    ///
    /// Every caller in the app layer builds one this way, and several build one
    /// per use — so a fresh cache here would be no cache at all.
    public init() {
        self.init(signature: .shared)
    }

    init(signature: RunningSignature,
         daemon: @escaping @Sendable () -> any HelperRegistering = {
             SMAppService.daemon(plistName: PrivilegedHelperIdentity.daemonPlistName)
         }) {
        self.signature = signature
        self.daemon = daemon
    }

    /// The team identifier of the running code, read off the signature.
    ///
    /// `SecCodeCopySelf` rather than `Bundle.main` or a compiled constant: the
    /// question is what this binary IS, and only the signature answers that. A
    /// constant here would return `.registrable` on every build, including the
    /// ad-hoc ones the gate exists for.
    ///
    /// Measured under `swift test`: nil. The test runner is linker-signed
    /// ad-hoc and names no team, which is the same state a `brew install`
    /// bundle is in.
    ///
    /// **Callers go through `availability()`, which reads this at most once per
    /// process** (`RunningSignature`). It stays public and uncached itself
    /// because `theRunningBuildReadsItsOwnSignatureRatherThanAssumingOne`
    /// measures the real running build through it, and a check that read a
    /// remembered value could not tell a real read from a constant.
    public static func runningTeamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }

        var information: CFDictionary?
        guard SecCodeCopySigningInformation(
            unsafeBitCast(code, to: SecStaticCode.self),
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &information) == errSecSuccess,
            let fields = information as? [String: Any] else { return nil }

        return fields[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// What this build may be offered, decided over its own signature.
    ///
    /// Through `signature` and never `Self.runningTeamIdentifier()` directly:
    /// this is the chokepoint every caller reaches the read through —
    /// `registeredHelperIsActive()` and `register()` below, `SettingsView` on
    /// a stored property — and calling the reader here is what put 4.97 ms on
    /// the main actor once every 30 seconds and on every hook event besides.
    public func availability() -> HelperAvailability {
        HelperAvailability.decide(teamIdentifier: signature.teamIdentifier())
    }

    /// What the stale-helper advisory asks before it reports an old root binary.
    ///
    /// **Both halves are load-bearing, in this order.** `availability()` first,
    /// because a bundle that cannot register a helper cannot have registered
    /// this one — asking `SMAppService` about a job it could never install would
    /// answer about somebody else's registration, and on an unsigned build the
    /// `sudo` route is genuinely the only one there is. Then the status, because
    /// a build that CAN register is not one that HAS: a signed copy whose owner
    /// has never clicked the button is exactly the Mac the advisory was written
    /// for.
    ///
    /// `.enabled` and nothing looser. `.requiresApproval` is a helper macOS is
    /// NOT running, so whatever holds that machine's lid closed is the binary at
    /// `ServingModel.privilegedProbePath` — the case the advisory is about.
    ///
    /// **It registers nothing.** This is a read, on a timer, and a `register()`
    /// here would put an item in the Login Items & Extensions list of a user
    /// who clicked nothing — the nag `outcome(ofRegistering:)` refuses to
    /// become, arriving through the back door instead.
    ///
    /// **Only the first half is remembered, and the asymmetry is the point.**
    /// `availability()` answers from a reading taken once per process, because a
    /// process cannot change its own signature. The status below is asked EVERY
    /// TIME, because it is exactly what does change while the app runs — the
    /// moment the user enables the item in System Settings — and issue #71c
    /// exists because a stale reading of it tells them to `sudo`-install a
    /// legacy binary that is playing no part in the hold.
    ///
    /// That half is now ENFORCED and not merely written down (issue #71i).
    /// `theRegistrationStateIsAskedAfreshOnEveryCallUnlikeTheSignature` counts
    /// the questions this puts to macOS and
    /// `aHelperEnabledWhileTheAppRunsIsReportedWithoutARelaunch` moves the
    /// registration between two calls, both through `daemon`. A rule the next
    /// reader has to remember is the shape of defect this branch exists to fix.
    public func registeredHelperIsActive() -> Bool {
        guard availability() == .registrable else { return false }
        return daemon().registrationState == .enabled
    }

    /// Asks macOS to install the helper, and answers with what it did.
    ///
    /// **Registration is idempotent from the app's side and NOT idempotent from
    /// the user's.** `register()` throws once the job is already registered,
    /// which is the ordinary case on every launch after the first, so that
    /// error is not a failure. Reporting it as one would show an error sheet to
    /// a user whose helper is working.
    ///
    /// Nothing here retries and nothing here loops. A registration macOS
    /// declined is a decision the user made, and asking again is how a prompt
    /// becomes a nag.
    ///
    /// **DO NOT DRIVE THIS FROM A CHECK.** The `guard` below reads through the
    /// `signature` seam, so a test handing in the real team identifier opens
    /// it — and past it this method spells `SMAppService.daemon(plistName:)`
    /// inline, the REAL service, not the `daemon` seam above. Such a test
    /// registers the helper on whatever machine runs `swift test`: an item
    /// filed into System Settings › General › Login Items & Extensions, and any
    /// registration already granted there burnt, recoverable only by
    /// `sfltool resetbtm` and re-approving by hand. Drive
    /// `outcome(ofRegistering:)` with a `HelperRegistering` double instead —
    /// it takes the service as a plain argument and is the seam for exactly
    /// this. `noTestCanMakeTheSuiteRegisterTheHelperForReal` (issue #71j)
    /// refuses the shape, and `arm(seconds:)` below is the same hazard one call
    /// further out because it opens with `if let refusal = register()`.
    public func register() -> HelperArmOutcome? {
        guard availability() == .registrable else {
            return .refused(HelperAvailability.unavailable.explanation(
                holdingFor: ProbeVerb.defaultTTLSeconds))
        }
        return Self.outcome(ofRegistering:
            SMAppService.daemon(plistName: PrivilegedHelperIdentity.daemonPlistName))
    }

    /// What a user is told, decided over the registration alone.
    ///
    /// Split out from `register()` so a check can drive it. The half above is
    /// the part no check can reach — `availability()` reads THIS binary's
    /// signature, and under `swift test` that answer is `nil` — so the branches
    /// a user actually meets would otherwise be unreachable to everything in
    /// this package.
    static func outcome(ofRegistering service: any HelperRegistering) -> HelperArmOutcome? {
        switch service.registrationState {
        case .enabled:
            return nil                        // already ours; nothing to do
        case .requiresApproval:
            return .refused(approvalGuidance)
        case .other:
            do {
                try service.register()
                return nil
            } catch {
                // THE STATUS IS RE-READ, because macOS answers this question
                // only after the attempt. A daemon gets no modal prompt: the
                // registration is refused with a bare `EPERM` and the job moves
                // to `.requiresApproval` in the same breath, so at the moment
                // the switch above ran the status was still `.notFound` and the
                // branch holding the guidance could not be reached. Every new
                // user's first click lands here.
                //
                // The raw error is still what a failure NOT about approval
                // reports. "Approve it in System Settings" is advice that
                // cannot work for a bad plist name or a bundle macOS will not
                // verify, and advice that cannot work is worse than the POSIX
                // error, because the user spends the afternoon on it.
                if service.registrationState == .requiresApproval {
                    return .refused(approvalGuidance)
                }
                return .refused("macOS refused to install the helper: \(error.localizedDescription)")
            }
        }
    }

    /// What to tell a user whose helper is waiting on them.
    ///
    /// A constant because more than one branch answers with it, and a sentence
    /// that drifts between two of them is a user told two different things
    /// about one state.
    static let approvalGuidance = "Approve coffee-bar's helper in System Settings › "
        + "General › Login Items, then try again."

    /// Asks macOS to stop running this build's daemon.
    ///
    /// **It decides nothing about WHEN.** `ServingModel.removeRegisteredHelper()`
    /// owns the sequence, because the safety property is an order across three
    /// things and two of them are not this file's: the assertion has to be
    /// released and `SleepDisabled` has to be read back CLEAR before anything
    /// gets unregistered. Reversed, the machine is left with sleep disabled and
    /// the daemon that would have put it back removed. This method is the last
    /// step of that sequence and knows only how to take it.
    ///
    /// **The `guard` is the same one `register()` opens with, and it is not
    /// symmetry for its own sake.** A build naming no team, or somebody else's,
    /// could not have registered THIS daemon — so the job macOS would answer
    /// about belongs to whichever copy did, and unregistering it takes off a
    /// helper this build has no business touching. Refusing early is the honest
    /// answer, exactly as it is for arming.
    ///
    /// **Through the `daemon` seam, unlike `register()`, and the asymmetry is
    /// deliberate.** That method spells `SMAppService.daemon(plistName:)`
    /// inline because an injectable `register()` would hand the root INSTALL
    /// path a service of somebody else's choosing. Removal installs nothing, so
    /// that argument does not transfer, and what the seam buys instead is a
    /// production path a check can drive — `anUnsignableBuildNeverAsksMacOSToUnregisterAnything`
    /// hands in a recording service and measures that the closed gate asks it
    /// for nothing at all.
    ///
    /// **DO NOT DRIVE THIS FROM A CHECK WITH A REAL TEAM IDENTIFIER.** Past the
    /// guard, the seam's DEFAULT is the real `SMAppService`, and a test that
    /// opens the gate unregisters the helper on whatever machine runs
    /// `swift test`. What that costs is not a red test: it is the maintainer's
    /// approval in System Settings › General › Login Items & Extensions, and
    /// granting it again is a manual cycle there.
    /// `noTestCanMakeTheSuiteRegisterTheHelperForReal` refuses the shape, with
    /// `.unregisterHelper()` on its list of registration-reaching calls.
    public func unregisterHelper() async throws {
        guard availability() == .registrable else {
            throw HelperRemovalRefusal.thisBuildCouldNotHaveRegisteredIt
        }
        try await Self.takeOff(daemon(), within: Self.answerLimit)
    }

    static func takeOff(_ service: any HelperRegistering, within limit: Duration) async throws {
        let end: Result<Void, any Error>? = await withCheckedContinuation { continuation in
            let answer = OneShot(continuation)
            service.unregister { error in answer.finish(error.map { .failure($0) } ?? .success(())) }
            Task {
                try? await Task.sleep(for: limit)
                answer.finish(nil)
            }
        }
        if let end { return try end.get() }
        if service.registrationState == .enabled { throw HelperRemovalRefusal.macOSDidNotFinish }
    }

    /// Registers if needed, then asks the helper to hold sleep for `seconds`.
    ///
    /// The channel is opened per request and invalidated after, rather than
    /// held open for the life of the app. A long-lived connection to a root
    /// daemon is a long-lived thing to attack, and this one carries two calls a
    /// day at most.
    public func arm(seconds: Int) async -> HelperArmOutcome {
        if let refusal = register() { return refusal }
        return await Self.arm(over: PrivilegedHelperChannel(), seconds: seconds)
    }

    static func arm(over channel: PrivilegedHelperChannel, seconds: Int,
                    within limit: Duration = answerLimit) async -> HelperArmOutcome {
        defer { channel.invalidate() }
        return await arm(seconds: seconds, within: limit) { channel.control(onFailure: $0) }
    }

    /// Two questions, because a helper does what it is asked before macOS looks at who
    /// answers. The first changes nothing, so a helper that this build does not trust never
    /// gets the second. One of 0.3.x that holds sleep already would arm again, and then
    /// "restore" the setting it found: sleep turned off.
    static func arm(seconds: Int, within limit: Duration = answerLimit, over open: Opening) async -> HelperArmOutcome {
        let silence: Silence? = await ask(open, within: limit, unanswered: { $0 }) { control, answer in
            control.hello { answer.finish(nil) }
        }
        switch silence {
        case .nobodyInTime: return .notStarted
        case .failed(let reason): return .unanswered(reason)
        case nil: break
        }
        return await ask(open, within: limit, unanswered: { .unanswered($0.reason) }) { control, answer in
            control.arm(ttlSeconds: seconds) { granted, message in
                answer.finish(message.map { .refused($0) } ?? .armed(seconds: granted))
            }
        }
    }

    /// The control of an open channel, or `nil`. It takes what to do when there is no answer.
    typealias Opening = (@escaping @Sendable (any Error) -> Void) -> (any LidClosedControl)?

    /// How long one question may take. launchd starts a helper that failed again after ten
    /// seconds, so it is a little more than that.
    static let answerLimit: Duration = .seconds(15)

    /// Why a question has no answer.
    private enum Silence {
        case failed(String)
        case nobodyInTime

        var reason: String {
            switch self {
            case .failed(let reason): return reason
            case .nobodyInTime: return HelperArmOutcome.nobodyInTime
            }
        }
    }

    /// Puts one question and waits for the answer.
    ///
    /// The pin lands in the failure handler. A peer that fails `helperPeerRequirement` never
    /// answers here, so this is also what a user reads when the helper on disk is not the one
    /// this app was built to trust.
    private static func ask<Answer: Sendable>(
        _ open: Opening, within limit: Duration, unanswered: @escaping @Sendable (Silence) -> Answer,
        _ question: (any LidClosedControl, OneShot<Answer>) -> Void
    ) async -> Answer {
        await withCheckedContinuation { continuation in
            let answer = OneShot(continuation)
            guard let control = open({ error in
                answer.finish(unanswered(.failed("The helper did not answer, or is not the one this build trusts: "
                                                 + error.localizedDescription)))
            }) else {
                return answer.finish(unanswered(.failed("The helper is not reachable.")))
            }
            question(control, answer)
            // A helper that macOS lists and cannot start gives neither an answer nor a
            // failure. After an answer this finds nothing left to finish.
            Task {
                try? await Task.sleep(for: limit)
                answer.finish(unanswered(.nobodyInTime))
            }
        }
    }

    /// Asks the helper to put the sleep setting back.
    ///
    /// Step ONE of `ServingModel.removeRegisteredHelper()`, and the reason it
    /// has to be the helper is that `SleepDisabled` is written by root. The
    /// privileged side of this call already existed for the CLI's `revert`
    /// verb — `PrivilegedHelperService.revert(reply:)` over the same
    /// `LidClosedControl` interface — so nothing new is exposed across the XPC
    /// boundary by this method. What was missing was a caller in the app.
    ///
    /// **It does NOT register first, unlike `arm(seconds:)`.** That method
    /// opens with `register()` because arming a machine that has never been
    /// armed has to install the daemon to do it. Reverting has the opposite
    /// precondition: there is nothing to end unless a helper is already
    /// running, and registering one in order to ask it to stop would install a
    /// root daemon on the way to removing one.
    ///
    /// **The `guard` is the same one `register()` and `unregisterHelper()` open
    /// with, and here it is the one that matters most.** Past it this method
    /// opens a channel to a ROOT DAEMON and asks it to change a system power
    /// setting. A build naming no team is not the peer
    /// `PrivilegedHelperIdentity.helperPeerRequirement` trusts, so the call
    /// could only fail at the pin — but it would fail there having already
    /// reached out, and `swift test` must not be one deleted line from touching
    /// a live machine. `noTestCanMakeTheSuiteRegisterTheHelperForReal` lists
    /// `.revert()` in `privilegedPathReachingCall` for exactly this.
    ///
    /// The channel is opened per request and invalidated after, for the reason
    /// `arm(seconds:)` gives: a long-lived connection to a root daemon is a
    /// long-lived thing to attack.
    public func revert() async -> HelperRevertOutcome {
        guard availability() == .registrable else {
            return .refused(HelperAvailability.unavailable.explanation(
                holdingFor: ProbeVerb.defaultTTLSeconds))
        }
        return await Self.revert(over: PrivilegedHelperChannel())
    }

    static func revert(over channel: PrivilegedHelperChannel,
                       within limit: Duration = answerLimit) async -> HelperRevertOutcome {
        defer { channel.invalidate() }
        return await revert(within: limit) { channel.control(onFailure: $0) }
    }

    static func revert(within limit: Duration = answerLimit, over open: Opening) async -> HelperRevertOutcome {
        await ask(open, within: limit, unanswered: { .unanswered($0.reason) }) { control, answer in
            control.revert { wasArmed, message in
                answer.finish(message.map { .refused($0) } ?? .reverted(wasArmed: wasArmed))
            }
        }
    }
}

/// Resumes a continuation exactly once.
///
/// Both the error handler and the reply block can fire — a connection that
/// fails after the invocation is dispatched is the ordinary shape of a peer
/// that failed the pin — and resuming a `CheckedContinuation` twice is a crash,
/// not a warning. The button would take the app down on precisely the failure
/// the pin exists to produce.
///
/// GENERIC over the outcome since issue #71 added a second caller, rather than
/// copied for it. Two channel calls with two hand-written one-shots is two
/// places for the double-resume crash to come back, and the second copy is the
/// one nobody re-reads.
private final class OneShot<Outcome: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Outcome, Never>?

    init(_ continuation: CheckedContinuation<Outcome, Never>) {
        self.continuation = continuation
    }

    func finish(_ outcome: Outcome) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: outcome)
    }
}
