// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import CoffeeBarCore

@Test(arguments: [
    "com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver",
    "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.WindowManager", "com.apple.Spotlight",
    "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
    "org.alacritty", "com.github.wez.wezterm", "dev.warp.Warp-Stable", "com.cmuxterm.app",
    "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", "com.apple.dt.Xcode",
    "com.apple.iphonesimulator", "dev.zed.Zed", "com.jetbrains.goland", "com.exafunction.windsurf",
    "com.anthropic.claudefordesktop", "com.openai.codex", "com.openai.chat",
    "com.electron.dockerdesktop", "com.docker.docker", "dev.kdrag0n.MacVirt",
    "com.coffeebar.app", "COM.APPLE.FINDER",
])
func anAppThatAgentsOrTheMacNeedCannotBeListed(id: String) {
    #expect(ListedApps.isProtected(id))
}

@Test(arguments: ["com.apple.Music", "com.google.Chrome", "com.spotify.client", "com.apple.Safari",
                  "com.apple.finders", "com.tinyspeck.slackmacgap", "org.alacrittyx"])
func anOrdinaryAppCanBeListed(id: String) {
    #expect(!ListedApps.isProtected(id))
}

@Test func theListReachesAnAppByItsIdentifierAndNothingElse() {
    func covers(_ id: String, _ listed: Set<String>) -> Bool {
        ListedApps.covers(RunningApp(id: id, name: "Music", pid: 1), listed: listed)
    }
    #expect(covers("com.example.music", ["com.example.music"]))
    #expect(!covers("com.example.music", ["Music", "com.example"]))
    #expect(!covers("com.apple.finder", ["com.apple.finder"]))
    #expect(!covers("", [""]), "a program without an identifier")
}

@Test func theNameOfAnAppIsOneShortLine() {
    // Any program can call itself what it likes, and the panel shows it.
    #expect(RunningApp(id: "a", name: "Mu\u{202E}sic\n and\tmore", pid: 1).name == "Music and more")
    #expect(RunningApp(id: "a", name: String(repeating: "x", count: 500), pid: 1).name.count == 64)
    #expect(RunningApp(id: "com.example.a", name: " \n", pid: 1).name == "com.example.a")
    #expect(RunningApp(id: "", name: "", pid: 1).name == "An app without a name")
}
