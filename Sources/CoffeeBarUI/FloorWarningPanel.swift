// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

/// The countdown window at the battery floor.
///
/// A window, because the menu-bar panel exists only while it is open and a
/// notification needs a permission that most people never grant. The Mac must
/// not sleep with nothing on screen saying that it is about to.
@MainActor
public final class FloorWarningPanel: FloorWarningPresenting {
    private let announce: (String) -> Void
    /// Built on first use. `App.init` creates this object before AppKit has
    /// finished launching, and most runs never reach the floor.
    private(set) lazy var window = FloorWarningWindow()

    public convenience init() {
        self.init(announce: { text in
            NSAccessibility.post(
                element: NSApplication.shared,
                notification: .announcementRequested,
                userInfo: [.announcement: text,
                           .priority: NSAccessibilityPriorityLevel.high.rawValue])
        })
    }

    init(announce: @escaping (String) -> Void) {
        self.announce = announce
    }

    public func show(_ warning: FloorSleepWarning, postpone: @escaping @MainActor () -> Void) {
        let isNews = warning.isCancelled && !window.hosting.rootView.warning.isCancelled
        window.hosting.rootView = FloorWarningView(warning: warning, postpone: postpone)
        guard !window.isVisible else {
            if isNews { announce(warning.announcement) }
            return
        }
        // The screen with the menu bar, which is where the app itself lives.
        if let screen = NSScreen.screens.first {
            window.setFrame(Self.frame(for: window.hosting.fittingSize, in: screen.visibleFrame),
                            display: true)
        }
        // Not `makeKeyAndOrderFront`: that takes the keyboard.
        window.orderFrontRegardless()
        announce(warning.announcement)
    }

    public func hide() {
        window.orderOut(nil)
    }

    /// Top right, inside the part of the screen the menu bar and Dock leave.
    nonisolated static func frame(for size: NSSize, in screen: NSRect) -> NSRect {
        let margin: CGFloat = 16
        return NSRect(x: screen.maxX - size.width - margin,
                      y: screen.maxY - size.height - margin,
                      width: size.width, height: size.height)
    }
}

/// A panel that is seen and clicked and never typed into.
final class FloorWarningWindow: NSPanel {
    let hosting = ClickThroughHostingView(
        rootView: FloorWarningView(warning: FloorSleepWarning(percent: 0, secondsRemaining: 0),
                                   postpone: {}))

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        title = "coffee-bar"
        contentView = hosting
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The window is never key, and AppKit gives the first click on a window that
/// is not key to the window. The button would need two clicks without this.
final class ClickThroughHostingView: NSHostingView<FloorWarningView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct FloorWarningView: View {
    let warning: FloorSleepWarning
    let postpone: @MainActor () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // The shape carries the meaning, as on every other advisory.
            Image(systemName: "battery.25percent")
                .font(.title2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(warning.text)
                    .font(.headline)
                    .monospacedDigit()
                // As high as the longer text at all times. The button must not move
                // while the pointer is on its way to it.
                ZStack(alignment: .topLeading) {
                    Text(FloorSleepWarning.explanation).hidden()
                    Text(warning.detail).monospacedDigit()
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Button(FloorSleepWarning.postponeLabel, action: postpone)
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        // Fixed, so the window does not change size as the seconds lose a digit.
        .frame(width: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}
