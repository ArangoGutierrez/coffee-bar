// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// An app that the user let coffee-bar quit, kept to open it again.
public struct QuitApp: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let quitAt: Date
    /// Where the app is. A Mac can have two apps with one identifier.
    public let path: String
    /// Its processes that were asked to quit.
    public let pids: [Int32]
    /// What else ran with this identifier then, and was not asked.
    public let others: [Int32]

    public init(id: String, name: String, quitAt: Date, path: String, pids: [Int32], others: [Int32] = []) {
        self.id = id
        self.name = name
        self.quitAt = quitAt
        self.path = path
        self.pids = pids
        self.others = others
    }

    /// Whether this is the same app from the same place.
    func isSameApp(as app: RunningApp) -> Bool { id == app.id && path == app.path }
}

/// Decides which apps to offer to quit when memory is short, and when to offer
/// to open them again. It quits nothing: every step waits for a click.
///
/// `time` is a clock that never goes back. Each look says what is true now, and
/// the memory in here is only about time.
public struct RoomKeeper: Sendable {

    public enum Offer: Equatable, Sendable {
        case quit([RunningApp])
        /// These were asked to quit and still run.
        case waiting([RunningApp])
        case reopen([QuitApp])
    }

    /// How long an app must be out of use. The panel and the documents name each
    /// of these four.
    public static let unused: TimeInterval = 600
    /// How long "Not now" lasts.
    public static let silence: TimeInterval = 3_600
    /// How long an app may take to quit, or to open.
    public static let patience: TimeInterval = 30
    /// How long no agent must have worked before the offer to open the apps.
    public static let idle: TimeInterval = 300

    public private(set) var offer: Offer?
    /// Apps that did not quit and to which the user has not gone since, for
    /// example because they ask whether to save.
    public private(set) var stillOpen: [RunningApp] = []
    /// What to write down. An app is in here from before it is asked to quit
    /// until it runs again.
    public private(set) var quitApps: [QuitApp]

    /// A process that was asked to quit and still runs.
    private struct Request: Sendable {
        let app: RunningApp
        let since: TimeInterval
        /// When the user first went there after that. They answer what the app
        /// asks, or they keep it.
        var visited: TimeInterval?
    }
    private var requests: [Request] = []
    /// What ran at the last look. `nil` before the first one.
    private var seen: [RunningApp]?
    /// An app counts as used when it is first seen: nobody knows what the user
    /// did before.
    private var lastUsed: [Int32: TimeInterval] = [:]
    /// The copies of an app that an agent started. Each process is asked about
    /// once, because an agent can end before its browser does.
    private var ofAgent: [Int32: Bool] = [:]
    private var front: Int32?
    private var lastNeeded: TimeInterval?
    private var silentUntil = -TimeInterval.infinity
    private var openedAt = -TimeInterval.infinity

    public init(quitApps: [QuitApp] = []) {
        self.quitApps = quitApps
    }

    /// Whether there is nothing to offer, to wait for or to say.
    public var isIdle: Bool { offer == nil && stillOpen.isEmpty && quitApps.isEmpty }

    /// - Parameters:
    ///   - isNeeded: whether an agent works or has asked for the Mac.
    ///   - isShort: whether macOS says that memory is short.
    ///   - isOfAgent: whether an agent started an app. Asked only where the user
    ///     can have a copy of it too.
    ///   - isBusy: whether an app must not be quit now. Asked last, and only
    ///     about an app that would be offered.
    public mutating func look(at apps: [RunningApp], front: Int32?, listed: Set<String>, isNeeded: Bool,
                              isShort: Bool, time: TimeInterval, isOfAgent: (RunningApp) -> Bool,
                              isBusy: (RunningApp) -> Bool) {
        let running = Set(apps.map(\.pid))
        lastUsed = lastUsed.filter { running.contains($0.key) }
        for pid in running where lastUsed[pid] == nil || pid == front { lastUsed[pid] = time }
        self.front = front
        if isNeeded || lastNeeded == nil { lastNeeded = time }
        ofAgent = ofAgent.filter { running.contains($0.key) }
        let copies = Dictionary(grouping: apps.filter { app in
            listed.contains(app.id) || quitApps.contains { $0.id == app.id }
        }, by: \.id)
        for app in copies.values.joined() where ofAgent[app.pid] == nil {
            guard copies[app.id, default: []].count > 1 || quitApps.contains(where: { $0.id == app.id })
            else { continue }
            ofAgent[app.pid] = isOfAgent(app)
            // It started because the agent needed it, and not because the user did.
            if ofAgent[app.pid] == true, app.pid != front { lastUsed[app.pid] = -.infinity }
        }

        if seen == nil {
            // coffee-bar stopped while these were asked, and nobody knows when.
            requests += apps.filter { app in quitApps.contains { $0.id == app.id && $0.pids.contains(app.pid) } }
                .map { Request(app: $0, since: -.infinity) }
        }
        seen = apps
        requests.removeAll { !running.contains($0.app.pid) }
        if let front { visit(front, time: time) }
        forgetWhatIsOpen(time: time)

        let recent = requests.filter { time - $0.since < Self.patience + Self.unused }
        stillOpen = recent.filter { $0.visited == nil && time - $0.since >= Self.patience }.map(\.app)

        offer = nil
        let waiting = recent.filter { time - $0.since < Self.patience }.map(\.app)
        if !waiting.isEmpty {
            offer = .waiting(waiting)
        } else if isNeeded {
            guard isShort, time >= silentUntil else { return }
            // The panel shows a name, and two copies of an app have the same.
            let used = Dictionary(apps.map { ($0.id, lastUsed[$0.pid] ?? time) }, uniquingKeysWith: max)
            let idle = apps.filter { app in
                ListedApps.covers(app, listed: listed) && ofAgent[app.pid] != true
                    && time - (used[app.id] ?? time) >= Self.unused
                    && !recent.contains { $0.app.pid == app.pid } && !isBusy(app)
            }
            if !idle.isEmpty { offer = .quit(idle) }
        } else if time - (lastNeeded ?? time) >= Self.idle, time - openedAt >= Self.patience {
            let gone = quitApps.filter { quit in !apps.contains { $0.id == quit.id } }
            if !gone.isEmpty { offer = .reopen(gone) }
        }
    }

    /// Takes off the list what the user opened again, and what they kept: they
    /// went to an app that was asked, and it still runs ten minutes later.
    private mutating func forgetWhatIsOpen(time: TimeInterval) {
        let kept = Set(requests.filter { time - ($0.visited ?? time) >= Self.unused }.map(\.app.pid))
        requests.removeAll { kept.contains($0.app.pid) }
        let asked = Set(requests.map(\.app.pid)), all = quitApps
        quitApps.removeAll { quit in
            if !kept.isDisjoint(with: quit.pids), asked.isDisjoint(with: quit.pids) { return true }
            return seen?.contains { app in
                // From a place that none of them was in, it stands for each of them.
                app.id == quit.id && ofAgent[app.pid] != true && !(quit.pids + quit.others).contains(app.pid)
                    && (quit.isSameApp(as: app) || !all.contains { $0.isSameApp(as: app) })
            } == true
        }
    }

    private mutating func visit(_ pid: Int32, time: TimeInterval) {
        for index in requests.indices where requests[index].app.pid == pid && requests[index].visited == nil {
            requests[index].visited = time
        }
        stillOpen.removeAll { $0.pid == pid }
    }

    /// The user went to another app. The one they left was in use until now.
    public mutating func applicationCameToFront(_ pid: Int32, time: TimeInterval) {
        if let front { lastUsed[front] = time }
        lastUsed[pid] = time
        front = pid
        visit(pid, time: time)
    }

    /// Nobody looks from here on, so what is known about the use of the apps gets old.
    public mutating func forgetUse() {
        lastUsed = [:]
        front = nil
    }

    /// These apps are about to be asked to quit.
    public mutating func asked(_ apps: [RunningApp], at date: Date, time: TimeInterval) {
        let asked = Set(apps.map(\.pid))
        requests.removeAll { asked.contains($0.app.pid) }
        requests += apps.map { Request(app: $0, since: time) }
        stillOpen.removeAll { asked.contains($0.pid) }
        for app in apps {
            let copies = Set((apps + (seen ?? [])).filter { $0.id == app.id }.map(\.pid))
            // One that was asked before and still runs belongs to the same entry.
            let before = quitApps.filter { $0.isSameApp(as: app) }.flatMap(\.pids).filter(copies.contains)
            let pids = Set(before + [app.pid])
            quitApps.removeAll { $0.isSameApp(as: app) }
            quitApps.append(QuitApp(id: app.id, name: app.name, quitAt: date, path: app.path,
                                    pids: pids.sorted(), others: copies.subtracting(pids).sorted()))
        }
        offer = apps.isEmpty ? nil : .waiting(apps)
    }

    /// "Not now".
    public mutating func snooze(time: TimeInterval) {
        silentUntil = time + Self.silence
        offer = nil
    }

    /// The apps are being opened. Each leaves the list when it runs.
    public mutating func opened(time: TimeInterval) {
        openedAt = time
        offer = nil
    }

    /// Forgets the apps that the offer named. One that still asks whether to save
    /// was not among them.
    public mutating func leaveClosed() {
        guard case .reopen(let named) = offer else { return }
        quitApps.removeAll(where: named.contains)
        offer = nil
    }
}
