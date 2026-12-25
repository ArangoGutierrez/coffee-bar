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

/// The real one, over `NSWorkspace`.
///
/// It reaches apps only. A program that no app started, such as a build in a
/// terminal, is nowhere in it and cannot be listed. `docs/ACCEPTED-RISKS.md`
/// records the bound.
public struct WorkspaceApplications: RunningApplicationsProviding {

    public init() {}

    public func runningApplications() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.map {
            RunningApp(id: $0.bundleIdentifier ?? "", name: $0.localizedName ?? "", pid: $0.processIdentifier,
                       isInDock: $0.activationPolicy == .regular)
        }
    }

    public func frontmostApplicationPID() -> pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    /// The app that a notice of the workspace is about.
    public static func pid(in notice: Notification) -> pid_t? {
        (notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
    }
}
