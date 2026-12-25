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
    "com.arangogutierrez.coffee-bar", "COM.APPLE.FINDER", "",
])
func anAppThatAgentsOrTheMacNeedCannotBeListed(id: String) {
    #expect(ListedApps.isProtected(id))
}

@Test(arguments: ["com.apple.Music", "com.google.Chrome", "com.spotify.client", "com.apple.Safari",
                  "com.apple.finders", "com.tinyspeck.slackmacgap", "org.alacrittyx"])
func anOrdinaryAppCanBeListed(id: String) {
    #expect(!ListedApps.isProtected(id))
}
