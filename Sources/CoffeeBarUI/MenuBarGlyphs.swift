// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit

/// Loads the vendored template glyphs from the assembled bundle by path.
///
/// `NSImage(named:)` needs an asset catalogue or a registered bundle resource;
/// `scripts/build-app.sh` copies the art in with `cp`, so lookup is by path.
@MainActor
enum MenuBarGlyphs {
    private static var cache: [String: NSImage] = [:]
    private static let glyphSize = NSSize(width: 16, height: 16)

    /// - Parameter hasDot: whether something in the panel waits for a click.
    static func image(named name: String, hasDot: Bool) -> NSImage? {
        guard hasDot else { return image(named: name) }
        if let hit = cache[name + "."] { return hit }
        let image = image(named: name).map(dotted)
        cache[name + "."] = image
        return image
    }

    /// The glyph with a dot in its upper right corner, and a gap around the dot.
    /// Shape and not colour: macOS gives a template one colour.
    static func dotted(_ glyph: NSImage) -> NSImage {
        let image = NSImage(size: glyph.size, flipped: false) { rect in
            glyph.draw(in: rect)
            let dot = NSRect(x: rect.maxX - 5, y: rect.maxY - 5, width: 5, height: 5)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "coffee-bar can make room"
        return image
    }

    private static func image(named name: String) -> NSImage? {
        if let hit = cache[name] { return hit }
        guard let resources = Bundle.main.resourcePath else { return nil }

        for ext in ["pdf", "png"] {
            let path = (resources as NSString).appendingPathComponent("\(name).\(ext)")
            guard let image = NSImage(contentsOfFile: path) else { continue }
            // Load-bearing: AppKit tints and inverts template images for light
            // and dark menu bars. Never tint them by hand.
            image.isTemplate = true
            image.size = glyphSize
            cache[name] = image
            return image
        }
        return nil
    }
}
