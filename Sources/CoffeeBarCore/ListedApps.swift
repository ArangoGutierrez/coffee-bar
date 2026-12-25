// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

/// An app that runs now.
public struct RunningApp: Hashable, Sendable {
    /// Its bundle identifier. Empty for a program that has none.
    public let id: String
    /// The name that the user knows.
    public let name: String
    public let pid: Int32
    /// Whether it is in the Dock, and so an app that the user opened.
    public let isInDock: Bool
    /// Where its bundle is. Empty when macOS does not tell.
    public let path: String

    public init(id: String, name: String, pid: Int32, isInDock: Bool = true, path: String = "") {
        self.id = id
        self.name = ListedApps.shownName(name, of: id)
        self.pid = pid
        self.isInDock = isInDock
        self.path = path
    }
}

/// The apps that the user lists as not needed while an agent works.
public enum ListedApps {

    /// One short line. A program can call itself anything, and the panel shows it.
    public static func shownName(_ name: String?, of id: String) -> String {
        [name, id].lazy.compactMap { $0.flatMap { PrintableName.line($0, longest: PrintableName.longest) } }.first
            ?? "An app without a name"
    }

    /// Apps that coffee-bar never slows down and never quits, also when they are
    /// on the list. Each entry covers the identifiers below it as well:
    /// `com.jetbrains` is all of JetBrains.
    private static let protected = [
        "com.coffeebar.app",
        // macOS itself
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver",
        "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.windowmanager", "com.apple.spotlight",
        // terminals
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "dev.warp", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio",
        "dev.commandline.waveterm", "com.cmuxterm.app",
        // editors
        "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.vscodium", "com.todesktop.230313mzl4w4u92",
        "com.exafunction.windsurf", "com.apple.dt", "com.apple.iphonesimulator", "com.jetbrains",
        "com.google.android.studio", "dev.zed", "com.sublimetext", "com.panic.nova", "com.barebones.bbedit",
        "com.macromates.textmate", "org.vim.macvim", "org.gnu.emacs", "com.neovide.neovide",
        // agents
        "com.anthropic", "com.openai",
        // virtual machines and containers
        "com.docker", "com.electron.dockerdesktop", "dev.kdrag0n.macvirt", "io.podmandesktop", "io.podman_desktop",
        "io.rancherdesktop", "com.utmapp.utm", "com.parallels", "com.vmware", "org.virtualbox",
    ]

    public static func isProtected(_ id: String) -> Bool {
        let id = id.lowercased()
        return protected.contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    /// Whether the list of the user reaches this app.
    public static func covers(_ app: RunningApp, listed: Set<String>) -> Bool {
        !app.id.isEmpty && listed.contains(app.id) && !isProtected(app.id)
    }
}
