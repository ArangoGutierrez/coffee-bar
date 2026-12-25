// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import CoffeeBarCore

/// Which apps are running, and which one is in front.
///
/// **A seam at the app-layer boundary, and it lives HERE rather than in
/// `CoffeeBarPower`**, because the thing abstracted is `NSWorkspace`, which is
/// AppKit.
///
/// `RunningApp.name` is for the user to read and never to compare. The list of
/// the user has identifiers. The older setting `demotableProcessNames` has the
/// names of the KERNEL, for which `"Visual Studio Code"` is `"Code"`, so a match
/// against the display name would fail in silence.
/// `theDemotableSetIsMatchedAgainstTheKernelNameNeverADisplayName` holds that.
public protocol RunningApplicationsProviding: Sendable {
    func runningApplications() -> [RunningApp]

    /// The application the user is looking at, or `nil` when there is none.
    func frontmostApplicationPID() -> pid_t?
}

/// What coffee-bar asks another app, always after a click of the user.
public protocol AppControlling: Sendable {
    /// Asks the app to quit, as its own Quit command does. It may ask the user
    /// whether to save, and it may stay open.
    func quit(_ app: RunningApp)
    /// Opens an app that was quit, behind the others.
    func open(_ app: QuitApp)
    /// The name of an installed app.
    func name(of id: String) -> String?
}

/// The real one, over `NSWorkspace`.
///
/// It reaches apps only. A program that no app started, such as a build in a
/// terminal, is nowhere in it and cannot be listed. `docs/ACCEPTED-RISKS.md`
/// records the bound.
public struct WorkspaceApplications: RunningApplicationsProviding, AppControlling {

    public init() {}

    public func runningApplications() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.map {
            RunningApp(id: $0.bundleIdentifier ?? "", name: $0.localizedName ?? "", pid: $0.processIdentifier,
                       isInDock: $0.activationPolicy == .regular, path: $0.bundleURL?.path ?? "")
        }
    }

    public func frontmostApplicationPID() -> pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    /// Only while the process is still that app: a number can go to another one.
    /// `forceTerminate` is not used anywhere, and a test holds that.
    public func quit(_ app: RunningApp) {
        guard let running = NSRunningApplication(processIdentifier: app.pid), running.bundleIdentifier == app.id
        else { return }
        running.terminate()
    }

    public func open(_ app: QuitApp) {
        guard let url = Self.location(of: app, otherwise: NSWorkspace.shared.urlForApplication(withBundleIdentifier:))
        else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    /// The copy that was quit, while it is still that app.
    ///
    /// - Parameter lookup: the copy that macOS prefers for an identifier.
    static func location(of app: QuitApp, otherwise lookup: (String) -> URL?) -> URL? {
        let url = URL(filePath: app.path)
        // The file is read here because `Bundle` remembers what it once found.
        let info = NSDictionary(contentsOf: url.appending(path: "Contents/Info.plist"))
        return info?["CFBundleIdentifier"] as? String == app.id ? url : lookup(app.id)
    }

    public func name(of id: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            .map { FileManager.default.displayName(atPath: $0.path).replacing(".app", with: "") }
    }

    /// The app that a notice of the workspace is about.
    public static func pid(in notice: Notification) -> pid_t? {
        (notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
    }
}
