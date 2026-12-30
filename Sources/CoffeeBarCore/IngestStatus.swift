// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Everything coffee-bar will tell a reader about itself, and the whole of it.
///
/// **This is a SEPARATE channel from the hook one, and the difference is who
/// asked.** A hook reply is something an agent tool draws on your behalf and
/// you never see, so it carries no body at all. This is answered only to a
/// caller that chose to ask for it, over the same filesystem socket, and it
/// describes coffee-bar rather than your work.
///
/// **What it deliberately cannot carry.** Design §7 keeps conversation content
/// out of this product: no session identity, no working directory, no transcript
/// path, no message text. That is a property of the TYPE and not of the code that
/// fills it, and `theReadPayloadCarriesASchemaVersionAndNothingUnlisted` pins the
/// key set. The one text in it that comes from an agent is the reason of a
/// request to stay awake, which the agent wrote to be shown.
public struct IngestStatus: Codable, Equatable, Sendable {
    /// Where the listener answers with it.
    public static let endpoint = "/status"

    /// The shape a reader is holding.
    ///
    /// A reader that outlives this build has no other way to know whether a
    /// missing key means "this build does not publish it" or "this build is
    /// older than the key". 2 came with the requests to stay awake.
    public static let currentSchemaVersion = 2

    /// How healthy the hook channel is, as one word. `HookHealthStatus` also
    /// names the events a user has left unwired; this channel does not.
    public enum HookChannel: String, Codable, Sendable {
        case wired
        case missing
        case unreadable

        init(_ health: HookHealthStatus) {
            // Written as a switch rather than a default, so a new case stops the
            // build here instead of quietly reporting one of these.
            switch health {
            case .wired: self = .wired
            case .missing, .strandedPlugin: self = .missing
            case .unreadable: self = .unreadable
            }
        }
    }

    /// Why the Mac is held awake, or why it is not.
    public enum Cause: String, Codable, CaseIterable, Sendable {
        /// The control is at On.
        case on
        /// An agent works, or waits for the user in the middle of its work.
        case sessions
        /// An agent asked.
        case requests
        /// The control is at Off.
        case off
        /// The battery is at or below the floor.
        case floor
        /// Nobody can tell how much charge there is.
        case unknownPower
        /// No agent works and no request is in force.
        case nothingToDo
        /// Something should hold it, and macOS did not take the hold.
        case notHeld
    }

    public struct Power: Codable, Equatable, Sendable {
        public let source: PowerSource
        /// Percent. Left out on a Mac without a battery.
        public let charge: Int?
        /// At or below this percentage coffee-bar lets go.
        public let floor: Int

        public init(source: PowerSource, charge: Int?, floor: Int) {
            self.source = source
            self.charge = charge
            self.floor = floor
        }
    }

    public struct Request: Codable, Equatable, Sendable {
        public let id: String
        public let holder: String
        public let reason: String
        public let secondsLeft: Int

        public init(id: String, holder: String, reason: String, secondsLeft: Int) {
            self.id = id
            self.holder = holder
            self.reason = reason
            self.secondsLeft = secondsLeft
        }
    }

    public let schemaVersion: Int
    /// What `AppVersion.display(from:)` renders, `unknown` included. Whoever
    /// builds this reads the bundle; this type never guesses.
    public let version: String
    /// The control position the user chose, not what the machine is doing.
    public let intent: UserIntent
    /// The position that applies when On ends. With Off here a request to stay
    /// awake is refused.
    public let standing: UserIntent
    /// Whether a power assertion is held RIGHT NOW. What actually happened,
    /// never what was asked for: `intent` above is the asking.
    public let holding: Bool
    public let because: Cause
    /// How many agent sessions are working. A COUNT, never the sessions. One that has been
    /// silent for too long to keep the Mac awake is in no count.
    public let working: Int
    /// How many agent sessions have stopped, whether at a prompt or because their turn is
    /// over. A count, as above, and its meaning is that of 0.3.
    public let attention: Int
    /// How many need the user before they can go on: at a prompt, or after an error. No hook
    /// reports the answer to a prompt, so it counts until its call ends or its agent goes on.
    public let waiting: Int
    /// How many have finished their turn.
    public let done: Int
    public let power: Power
    public let memoryPressure: MemoryPressure
    public let heavyWork: HeavyWork
    /// Whether closing the lid would put this Mac to sleep now, held awake or
    /// not. Left out on a Mac without a lid.
    public let lidCausesSleep: Bool?
    /// Whether sleep is turned off for the whole Mac, as lid-closed mode does. The Mac
    /// stays awake then, whatever `holding` says. Left out when macOS does not say.
    public let sleepDisabled: Bool?
    public let leases: [Request]
    /// Left out unless the user has paused the requests.
    public let requestsPausedFor: Int?
    /// Why a new request would be refused now. Left out when it would not.
    public let refuses: LeaseRefusal?
    /// How many apps the user is offered to quit now, because memory is low. A
    /// number and never their names. Left out without an offer.
    public let appsToQuit: Int?
    public let hookHealth: HookChannel
    /// The same for each tool the user runs, under the name `--tool` takes.
    public let hooks: [String: HookChannel]
    /// Whether this process is answering on the ingest socket. A reader that
    /// got this far knows it is, so the honest use of the field is a second
    /// process asking about the first.
    public let listening: Bool

    /// The schema version is set here and is never a parameter: a caller that
    /// could choose it could publish a shape it does not produce.
    public init(version: String, intent: UserIntent, standing: UserIntent, holding: Bool,
                because: Cause, working: Int, attention: Int, waiting: Int, done: Int, power: Power,
                memoryPressure: MemoryPressure, heavyWork: HeavyWork, lidCausesSleep: Bool?, sleepDisabled: Bool?,
                leases: [Request], requestsPausedFor: Int?, refuses: LeaseRefusal?, appsToQuit: Int?,
                hookHealth: HookHealthStatus, hooks: [AgentTool: HookHealthStatus],
                listening: Bool) {
        self.schemaVersion = Self.currentSchemaVersion
        self.version = version
        self.intent = intent
        self.standing = standing
        self.holding = holding
        self.because = because
        self.working = working
        self.attention = attention
        self.waiting = waiting
        self.done = done
        self.power = power
        self.memoryPressure = memoryPressure
        self.heavyWork = heavyWork
        self.lidCausesSleep = lidCausesSleep
        self.sleepDisabled = sleepDisabled
        self.leases = leases
        self.requestsPausedFor = requestsPausedFor
        self.refuses = refuses
        self.appsToQuit = appsToQuit
        self.hookHealth = HookChannel(hookHealth)
        self.hooks = Dictionary(uniqueKeysWithValues: hooks.map { ($0.key.shimName, HookChannel($0.value)) })
        self.listening = listening
    }
}
