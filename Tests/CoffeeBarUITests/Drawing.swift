// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

/// A view in a window that nobody sees, to measure what it needs.
///
/// Set `COFFEE_BAR_DRAWINGS` to a folder and each one is saved there as a picture.
@MainActor
final class Drawing {
    let window: NSWindow
    private let host: NSView

    init(_ view: some View, width: CGFloat, height: CGFloat? = nil) async throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        self.host = host
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height ?? 100),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(150))
        if height == nil {
            window.setContentSize(NSSize(width: width, height: host.fittingSize.height))
            try await Task.sleep(for: .milliseconds(50))
        }
        host.layoutSubtreeIfNeeded()
    }

    var height: CGFloat { host.frame.height }

    func first<View: NSView>(_ type: View.Type) -> View? {
        func find(_ view: NSView) -> View? { (view as? View) ?? view.subviews.lazy.compactMap(find).first }
        return find(host)
    }

    /// How much there is to scroll in, and how much of it is in sight.
    var scroll: (content: CGFloat, visible: CGFloat)? {
        guard let scroll = first(NSScrollView.self), let document = scroll.documentView else { return nil }
        let insets = scroll.contentInsets
        return (document.frame.height, scroll.contentView.bounds.height - insets.top - insets.bottom)
    }

    func close(savingAs name: String) throws {
        defer { window.close() }
        guard let folder = ProcessInfo.processInfo.environment["COFFEE_BAR_DRAWINGS"],
              let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
    }
}
