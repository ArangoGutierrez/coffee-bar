// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import Testing
import CoffeeBarCore
@testable import CoffeeBarUI

private func app(_ name: String, _ pid: pid_t = 1) -> RunningApp { RunningApp(id: "com.example.x", name: name, pid: pid) }

private func gone(_ name: String) -> QuitApp {
    QuitApp(id: "com.example.x", name: name, quitAt: Date(timeIntervalSince1970: 0), path: "", pids: [])
}

@Test func namesReadAsASentenceDoes() {
    #expect(RoomText.names(["Music"]) == "Music")
    #expect(RoomText.names(["Music", "Browser"]) == "Music and Browser")
    #expect(RoomText.names(["Music", "Browser", "Mail"]) == "Music, Browser and Mail")
    #expect(RoomText.names(["Music", "Music", "Mail"]) == "Music and Mail", "two copies of one app")
}

@Test func theOfferSaysWhatAClickDoes() {
    #expect(RoomText.of(.quit([app("Music")])) == RoomText(
        title: "Memory is low",
        words: "Quit Music to make room for the agents? It has not been used for 10 minutes, and coffee-bar offers "
            + "to open it again afterwards.",
        yes: "Quit Music", no: "Not now"))
    #expect(RoomText.of(.quit([app("Music"), app("Browser", 2)])) == RoomText(
        title: "Memory is low",
        words: "Quit Music and Browser to make room for the agents? They have not been used for 10 minutes, and "
            + "coffee-bar offers to open them again afterwards.",
        yes: "Quit 2 apps", no: "Not now"))
    #expect(RoomText.of(.quit([app("Music"), app("Music", 2)])).yes == "Quit Music", "two copies of one app")
}

@Test func theWaitHasNothingToClick() {
    #expect(RoomText.of(.waiting([app("Music")])) == RoomText(
        title: "Making room", words: "Waiting for Music to quit.", yes: nil, no: nil))
}

@Test func theAppsComeBackOnlyWithAClick() {
    #expect(RoomText.of(.reopen([gone("Music")])) == RoomText(
        title: "No agent needs the memory now", words: "Open Music again?", yes: "Open again", no: "Leave closed"))
    #expect(RoomText.of(.reopen([gone("Music"), gone("Browser")])).words == "Open Music and Browser again?")
}

@Test func anAppThatStaysOpenHasAReason() {
    #expect(RoomText.stillOpen([app("Music")]) == "Music is still open. It may be asking you something.")
    #expect(RoomText.stillOpen([app("Music"), app("Mail", 2)])
        == "Music and Mail are still open. They may be asking you something.")
    #expect(RoomText.stillOpen([]) == nil)
}

@MainActor @Test func theIconHasADotWhileAnOfferWaits() throws {
    // A cup that fills the lower left, as the real one does.
    let plain = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
        NSColor.black.setFill()
        rect.fill()
        return true
    }
    plain.isTemplate = true
    let dotted = MenuBarGlyphs.dotted(plain)
    #expect(dotted.isTemplate, "macOS would not turn it white on a dark menu bar")
    #expect(dotted.size == plain.size)
    #expect(dotted.accessibilityDescription == "coffee-bar has an offer")

    func opacity(_ image: NSImage, _ x: Int, _ y: Int) throws -> CGFloat {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16))
        return try #require(bitmap.colorAt(x: x, y: y)).alphaComponent
    }
    // From the top left. The dot, the gap around it, and the cup.
    #expect(try opacity(dotted, 13, 2) == 1)
    #expect(try opacity(dotted, 10, 2) < 0.5, "a dot on the cup needs a gap to be seen")
    #expect(try opacity(dotted, 4, 12) == 1)
    #expect(try opacity(plain, 10, 2) == 1)
}
