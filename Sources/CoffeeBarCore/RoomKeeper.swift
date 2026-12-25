// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// An app that the user let coffee-bar quit, kept to open it again.
public struct QuitApp: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let quitAt: Date

    public init(id: String, name: String, quitAt: Date) {
        self.id = id
        self.name = name
        self.quitAt = quitAt
    }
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
    /// Apps that did not quit, for example because they ask whether to save.
    public private(set) var stillOpen: [RunningApp] = []
    /// What to write down. An app is in here from before it is asked to quit
    /// until it runs again.
    public private(set) var quitApps: [QuitApp]

    private struct Request: Sendable {
        let app: RunningApp
        let since: TimeInterval
    }
    private var waiting: [Request] = []
    private var refused: [Int32: TimeInterval] = [:]
    /// An app counts as used when it is first seen: nobody knows what the user
    /// did before.
    private var lastUsed: [Int32: TimeInterval] = [:]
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
    ///   - isBusy: whether an app must not be quit now. Asked last, and only
    ///     about an app that would be offered.
    public mutating func look(at apps: [RunningApp], front: Int32?, listed: Set<String>, isNeeded: Bool,
                              isShort: Bool, time: TimeInterval, isBusy: (RunningApp) -> Bool) {
        let running = Set(apps.map(\.pid))
        lastUsed = lastUsed.filter { running.contains($0.key) }
        for pid in running where lastUsed[pid] == nil || pid == front { lastUsed[pid] = time }
        self.front = front
        if isNeeded || lastNeeded == nil { lastNeeded = time }

        waiting.removeAll { !running.contains($0.app.pid) }
        for request in waiting where time - request.since >= Self.patience {
            stillOpen.append(request.app)
            (refused[request.app.pid], lastUsed[request.app.pid]) = (time, time)
        }
        waiting.removeAll { refused[$0.app.pid] == time }
        // The line about an open app goes when the app does, when the user goes
        // to it, and when it may be asked again.
        stillOpen.removeAll { lastUsed[$0.pid] != refused[$0.pid] || time - (refused[$0.pid] ?? 0) >= Self.unused }
        refused = refused.filter { pid, _ in stillOpen.contains { $0.pid == pid } }
        quitApps.removeAll { quit in
            apps.contains { app in app.id == quit.id && !waiting.contains { $0.app.pid == app.pid } }
        }

        offer = nil
        if !waiting.isEmpty {
            offer = .waiting(waiting.map(\.app))
        } else if isNeeded {
            guard isShort, time >= silentUntil else { return }
            let idle = apps.filter {
                ListedApps.covers($0, listed: listed) && time - (lastUsed[$0.pid] ?? time) >= Self.unused && !isBusy($0)
            }
            if !idle.isEmpty { offer = .quit(idle) }
        } else if !quitApps.isEmpty, time - (lastNeeded ?? time) >= Self.idle, time - openedAt >= Self.patience {
            offer = .reopen(quitApps)
        }
    }

    /// The user went to another app. The one they left was in use until now.
    public mutating func applicationCameToFront(_ pid: Int32, time: TimeInterval) {
        if let front { lastUsed[front] = time }
        lastUsed[pid] = time
        front = pid
        stillOpen.removeAll { $0.pid == pid }
    }

    /// These apps are about to be asked to quit.
    public mutating func asked(_ apps: [RunningApp], at date: Date, time: TimeInterval) {
        waiting = apps.map { Request(app: $0, since: time) }
        let ids = Set(apps.map(\.id))
        quitApps.removeAll { ids.contains($0.id) }
        for app in apps where !quitApps.contains(where: { $0.id == app.id }) {
            quitApps.append(QuitApp(id: app.id, name: app.name, quitAt: date))
        }
        offer = waiting.isEmpty ? nil : .waiting(apps)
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

    public mutating func leaveClosed() {
        quitApps = []
        offer = nil
    }
}
