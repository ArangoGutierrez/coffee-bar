// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import CoffeeBarPower
import Foundation
import Observation

/// An app on the list of the user.
struct ListedApp: Identifiable, Equatable {
    let id: String
    let name: String
}

/// Offers to quit the listed apps when memory is short while an agent works, and
/// to open them again afterwards.
///
/// `RoomKeeper` has the rules. This joins it to macOS, and nothing here acts
/// without a click.
@MainActor
@Observable
public final class MakeRoom {

    private(set) var offer: RoomKeeper.Offer?
    /// Apps that were asked to quit and did not.
    private(set) var stillOpen: [RunningApp] = []
    /// Whether the last click did nothing, because the apps could not be written
    /// down first. It goes with the offer that was clicked.
    private(set) var couldNotWrite = false
    private(set) var listed: [ListedApp] = []

    @ObservationIgnored private let applications: any RunningApplicationsProviding
    @ObservationIgnored private let control: any AppControlling
    @ObservationIgnored private let processes: any ProcessInspecting
    @ObservationIgnored private let store: any QuitAppsStoring
    @ObservationIgnored private let settings: any SettingsStoring
    @ObservationIgnored private let wakeful: () -> Set<pid_t>
    @ObservationIgnored private let now: () -> TimeInterval
    @ObservationIgnored private let date: () -> Date
    @ObservationIgnored private let pause: () async -> Void

    @ObservationIgnored private var keeper: RoomKeeper
    @ObservationIgnored private var saved: [QuitApp]
    /// What the last tick said. A click looks again and takes these with it.
    @ObservationIgnored private var need = (isNeeded: false, isShort: false, agents: Set<pid_t>())

    public convenience init() {
        let workspace = WorkspaceApplications()
        self.init(applications: workspace, control: workspace, processes: SystemProcessInspector(),
                  store: QuitAppsStore(), settings: UserDefaultsSettingsStore(), wakeful: WakefulProcesses.now,
                  now: { SystemMonotonicClock.now() }, date: { Date() },
                  pause: { try? await Task.sleep(for: .seconds(1)) })
    }

    init(applications: any RunningApplicationsProviding, control: any AppControlling,
         processes: any ProcessInspecting, store: any QuitAppsStoring, settings: any SettingsStoring,
         wakeful: @escaping () -> Set<pid_t>, now: @escaping () -> TimeInterval, date: @escaping () -> Date,
         pause: @escaping () async -> Void) {
        self.applications = applications
        self.control = control
        self.processes = processes
        self.store = store
        self.settings = settings
        self.wakeful = wakeful
        self.now = now
        self.date = date
        self.pause = pause
        saved = store.load()
        keeper = RoomKeeper(quitApps: saved)
        readList()
    }

    // MARK: - What the model calls

    /// - Parameters:
    ///   - isNeeded: whether an agent works or has asked for the Mac.
    ///   - agents: the processes that the hooks named.
    func tick(isNeeded: Bool, pressure: MemoryPressure, agents: Set<pid_t>) {
        need = (isNeeded, pressure == .warning || pressure == .critical, agents)
        look()
    }

    func applicationCameToFront(_ pid: pid_t) {
        readList()
        guard isWatching else { return keeper.forgetUse() }
        keeper.applicationCameToFront(pid, time: now())
        publish()
    }

    /// How many apps the user is offered to quit now. `nil` without an offer.
    var appsToQuit: Int? {
        if case .quit(let apps) = offer { return apps.count }
        return nil
    }

    /// Whether the panel holds something for the user to click.
    var hasOffer: Bool {
        switch offer {
        case .quit, .reopen: true
        case .waiting, nil: false
        }
    }

    // MARK: - What the user clicks

    /// Asks the offered apps to quit, and looks every second until each has quit
    /// or its time is up. An app that is in use or busy by now is left out.
    @discardableResult
    func quit() -> Task<Void, Never>? {
        guard case .quit(let offered) = offer else { return nil }
        look()
        guard case .quit(let current) = keeper.offer else { return nil }
        let apps = current.filter(offered.contains)
        guard !apps.isEmpty else { return nil }

        var asked = keeper
        asked.asked(apps, at: date(), time: now())
        do {
            try write(asked.quitApps)
            couldNotWrite = false
        } catch {
            // An app that nobody would open again must not be quit.
            couldNotWrite = true
            return nil
        }
        keeper = asked
        apps.forEach(control.quit)
        publish()
        return Task {
            while case .waiting = keeper.offer {
                await pause()
                look()
            }
        }
    }

    func notNow() {
        keeper.snooze(time: now())
        publish()
    }

    func reopen() {
        guard case .reopen(let apps) = offer else { return }
        apps.forEach(control.open)
        keeper.opened(time: now())
        publish()
    }

    func leaveClosed() {
        keeper.leaveClosed()
        publish()
    }

    // MARK: - The list

    /// The apps that can go on the list: those that run in the Dock now.
    func choices() -> [RunningApp] {
        var seen = Set(listed.map(\.id))
        return applications.runningApplications()
            .filter { $0.isInDock && !$0.id.isEmpty && !ListedApps.isProtected($0.id) && seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func add(_ app: RunningApp) {
        guard !listed.contains(where: { $0.id == app.id }) else { return }
        settings.setStringArray(settings.listedApplications() + [app.id], forKey: SettingsKey.listedApplications)
        look()
    }

    func remove(_ id: String) {
        settings.setStringArray(settings.listedApplications().filter { $0 != id }, forKey: SettingsKey.listedApplications)
        look()
    }

    // MARK: -

    private func readList() {
        let ids = settings.listedApplications()
        guard ids != listed.map(\.id) else { return }
        listed = ids.map { ListedApp(id: $0, name: ListedApps.shownName(control.name(of: $0), of: $0)) }
    }

    /// Most people list nothing. Then nothing is looked at, and nothing is remembered
    /// about the apps they use.
    private var isWatching: Bool { !listed.isEmpty || !keeper.isIdle }

    private func look() {
        readList()
        let listed = Set(listed.map(\.id))
        guard isWatching else { return publish() }
        lazy var table = processes.processTable()
        lazy var family = table.family(ofAgents: need.agents)
        lazy var started = table.startedByAgents(need.agents)
        lazy var awake = wakeful()
        keeper.look(at: applications.runningApplications(), front: applications.frontmostApplicationPID(),
                    listed: listed, isNeeded: need.isNeeded, isShort: need.isShort, time: now(),
                    isOfAgent: { started.contains($0.pid) },
                    isBusy: { app in
            family.contains(app.pid) || !awake.isDisjoint(with: table.descendants(of: app.pid).union([app.pid]))
        })
        publish()
    }

    /// Shows what changed, and writes down which apps are still closed.
    private func publish() {
        if offer != keeper.offer { offer = keeper.offer }
        if stillOpen != keeper.stillOpen { stillOpen = keeper.stillOpen }
        if couldNotWrite, appsToQuit == nil { couldNotWrite = false }
        do { try write(keeper.quitApps) } catch {
            NSLog("coffee-bar: could not write down which apps were quit: %@", "\(error)")
        }
    }

    private func write(_ apps: [QuitApp]) throws {
        guard apps != saved else { return }
        try store.save(apps)
        saved = apps
    }
}
